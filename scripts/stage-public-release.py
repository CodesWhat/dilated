#!/usr/bin/env python3
"""Stage a checked release, source archive and signed Sparkle feed for the website."""
# Adapted from Mouthtype, Scott Benson, under the Dilated MIT author grant.
import argparse
import hashlib
import importlib.util
import json
import os
from datetime import date
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
import urllib.request
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parent.parent
spec = importlib.util.spec_from_file_location('package_release', ROOT / 'scripts/package-release.py')
release = importlib.util.module_from_spec(spec)
spec.loader.exec_module(release)

DISTRIBUTION_CHECKS = (
    'signatureVerified', 'stapleVerified', 'extractedGatekeeperAccepted',
    'dmgSignatureVerified', 'dmgStapleVerified', 'dmgGatekeeperAccepted', 'updatesEnabled',
)
PRERELEASE_VERSION = re.compile(r'-(?:alpha|beta|rc)\.[1-9]\d*$')
PRERELEASE_REQUIRED_CHECKS = ('appCrashRecovery', 'heartbeatExpiry', 'stopResume')
# A prerelease needs a passed closed-lid check on at least one supported macOS.
PRERELEASE_ONE_OF_CHECKS = (('macOS26ClosedLid', 'macOS27ClosedLid'),)
ACCEPTANCE_STATUSES = ('passed', 'failed', 'notRun')
ACCEPTANCE_CHECKS = (
    'macOS26ClosedLid', 'macOS27ClosedLid', 'sudoRuleRevoked', 'appCrashRecovery',
    'heartbeatExpiry', 'stopResume', 'guardTransitions', 'rebootRecovery', 'adminPromptCancelled',
    'helperMigration', 'sudoRuleIntegrity', 'sparkleUpgrade', 'uninstallNormalSleep', 'nativeUI',
)
# Standing owner decision (2026-11-29): direct releases ship without the hardware acceptance
# runs. Staging builds this record itself when --acceptance is omitted on a GA release.
STANDING_WAIVER_BY = 'Scott Benson'
STANDING_WAIVER_REASON = ('Standing owner waiver (decided 2026-11-29): direct releases ship without '
                          'running the hardware acceptance checks.')
STANDING_WAIVER_EVIDENCE = ('Not run. Standing owner waiver: Dilated releases ship without the '
                            'hardware acceptance runs.')


def validate_archive(directory):
    manifest = json.loads((directory / 'release-manifest.json').read_text())
    version = manifest.get('version', '')
    if not isinstance(version, str) or not re.fullmatch(r'\d+\.\d+\.\d+(?:-(?:alpha|beta|rc)\.[1-9]\d*)?', version):
        raise RuntimeError('Invalid release version')
    if manifest.get('candidate') is not False or manifest.get('tag') != f'v{version}':
        raise RuntimeError('Local candidates cannot be published; an exact release tag is required')
    if manifest.get('architecture') != 'arm64' or manifest.get('minimumMacOS') != '26.0':
        raise RuntimeError('Release platform requirements must match Dilated')
    if manifest['notarizationStatus'] != 'Accepted':
        raise RuntimeError('Accepted notarization is required')
    if not all(manifest.get(key) is True for key in DISTRIBUTION_CHECKS):
        raise RuntimeError('All distribution checks must pass')
    if manifest['archive'] != f"Dilated-{manifest['version']}-macos-arm64.zip":
        raise RuntimeError('Release version and archive filename must agree')
    archive = directory / manifest['archive']
    if hashlib.sha256(archive.read_bytes()).hexdigest() != manifest['archiveSHA256']:
        raise RuntimeError('Archive checksum does not match the checked release')
    if archive.stat().st_size != manifest['archiveBytes']:
        raise RuntimeError('Archive length does not match the checked release')
    validate_disk_image(directory, manifest)
    return manifest


def validate_owner_waiver(waiver, checks):
    """A GA may ship with unrun checks only when the owner names each one, with a reason."""
    if not isinstance(waiver, dict):
        raise RuntimeError('The owner waiver must be an object')
    for field in ('by', 'date', 'reason'):
        if not isinstance(waiver.get(field), str) or not waiver[field].strip():
            raise RuntimeError(f'The owner waiver needs a non-empty {field}')
    if not re.fullmatch(r'\d{4}-\d{2}-\d{2}', waiver['date']):
        raise RuntimeError('The owner waiver date must be YYYY-MM-DD')
    listed = waiver.get('checks')
    if not isinstance(listed, list) or not listed or not all(isinstance(key, str) for key in listed):
        raise RuntimeError('The owner waiver must list the waived checks')
    if len(set(listed)) != len(listed):
        raise RuntimeError('The owner waiver lists a check twice')
    unknown = [key for key in listed if key not in ACCEPTANCE_CHECKS]
    if unknown:
        raise RuntimeError(f'The owner waiver names an unknown check: {", ".join(unknown)}')
    for key in ACCEPTANCE_CHECKS:
        check = checks.get(key)
        if not isinstance(check, dict) or 'status' not in check:
            raise RuntimeError(f'Every check needs an acceptance record, waived or not: {key}')
        status = check['status']
        if status not in ACCEPTANCE_STATUSES:
            raise RuntimeError(f'Acceptance must record a passed, failed or notRun status: {key}')
        if status == 'passed' and key in listed:
            raise RuntimeError(f'The owner waiver lists a check that passed: {key}')
        if status != 'passed' and key not in listed:
            raise RuntimeError(f'Required acceptance check has not passed and is not waived: {key}')
    return {'by': waiver['by'].strip(), 'date': waiver['date'], 'reason': waiver['reason'].strip(),
            'checks': [key for key in ACCEPTANCE_CHECKS if key in listed]}


def fresh_install_verified(record):
    """Only a recorded, passed fresh-install check counts; nothing is assumed."""
    check = record.get('freshInstall')
    return (isinstance(check, dict) and check.get('status') == 'passed' and
            all(isinstance(check.get(f), str) and check[f].strip() for f in ('machine', 'macOS', 'evidence')))


def standing_waiver_record(manifest, today=None):
    """The acceptance record for a GA release that carries the standing owner waiver."""
    return {
        **{key: manifest.get(key)
           for key in ('version', 'build', 'sourceRevision', 'archiveSHA256', 'dmgSHA256')},
        'checks': {key: {'status': 'notRun', 'machine': 'none', 'macOS': 'none',
                         'evidence': STANDING_WAIVER_EVIDENCE}
                   for key in ACCEPTANCE_CHECKS},
        'ownerWaiver': {'by': STANDING_WAIVER_BY, 'date': (today or date.today()).isoformat(),
                        'reason': STANDING_WAIVER_REASON, 'checks': list(ACCEPTANCE_CHECKS)},
    }


def is_standing_waiver_file(path):
    """True only for a record this script wrote, untouched: exact shape of the standing waiver.

    Artifact fields and the waiver date may differ between runs. Anything else, including an
    added key or a filled-in check, means someone recorded real evidence.
    """
    try:
        record = json.loads(path.read_text())
        if not isinstance(record, dict) or not isinstance(record.get('ownerWaiver'), dict):
            return False
        expected = standing_waiver_record(record)
        expected['ownerWaiver']['date'] = record['ownerWaiver'].get('date')
        return record == expected
    except (OSError, ValueError, TypeError):
        return False


def load_acceptance(path, directory, manifest, today=None):
    """An explicit record wins. Without one, a GA gets the standing waiver, saved with the artifacts."""
    if path is not None:
        return json.loads(path.read_text())
    if PRERELEASE_VERSION.search(manifest['version']):
        raise RuntimeError('A prerelease needs --acceptance: the standing owner waiver covers GA releases only')
    target = directory / 'acceptance.json'
    if target.exists() and not is_standing_waiver_file(target):
        raise RuntimeError(f'{target} already holds an acceptance record; pass it with --acceptance or remove it')
    record = standing_waiver_record(manifest, today)
    target.write_text(json.dumps(record, indent=2) + '\n')
    return record


def validate_acceptance(record, manifest):
    for key in ('version', 'build', 'sourceRevision', 'archiveSHA256', 'dmgSHA256'):
        if record.get(key) != manifest.get(key):
            raise RuntimeError(f'Hardware acceptance must match this release: {key}')
    checks = record.get('checks', {})
    prerelease = bool(PRERELEASE_VERSION.search(manifest['version']))
    if not prerelease:
        waived = validate_owner_waiver(record.get('ownerWaiver'), checks) if 'ownerWaiver' in record else None
        for key in ACCEPTANCE_CHECKS:
            check = checks.get(key, {})
            if waived is not None and key in waived['checks']:
                if not (isinstance(check.get('evidence'), str) and check['evidence'].strip()):
                    raise RuntimeError(f'A waived acceptance check still needs evidence saying why: {key}')
                continue
            if check.get('status') != 'passed' or not all(
                isinstance(check.get(field), str) and check[field].strip()
                for field in ('machine', 'macOS', 'evidence')
            ):
                raise RuntimeError(f'Required acceptance check has not passed: {key}')
        for major in ('26', '27'):
            lid = checks.get(f'macOS{major}ClosedLid', {})
            if lid.get('status') == 'passed' and not lid['macOS'].startswith(major + '.'):
                raise RuntimeError(f'The lid check must run on macOS {major}')
        if waived is None:
            return {'prerelease': False, 'passed': list(ACCEPTANCE_CHECKS), 'failed': [], 'notRun': []}
        return {'prerelease': False, 'ownerWaiver': waived, **{
            status: [key for key in ACCEPTANCE_CHECKS
                     if (checks.get(key) or {}).get('status', 'notRun') == status and
                     (status == 'passed' or key in waived['checks'])]
            for status in ACCEPTANCE_STATUSES
        }}

    def text(check, field):
        return isinstance(check.get(field), str) and bool(check[field].strip())

    for key in ACCEPTANCE_CHECKS:
        check = checks.get(key)
        if not isinstance(check, dict) or check.get('status') not in ACCEPTANCE_STATUSES:
            raise RuntimeError(f'Prerelease acceptance must record a passed, failed or notRun status: {key}')
        if not text(check, 'evidence'):
            raise RuntimeError(f'Prerelease acceptance must record evidence for every check: {key}')
        if check['status'] == 'passed' and not (text(check, 'machine') and text(check, 'macOS')):
            raise RuntimeError(f'A passed acceptance check needs a machine and macOS: {key}')
    for key in PRERELEASE_REQUIRED_CHECKS:
        if checks[key]['status'] != 'passed':
            raise RuntimeError(f'Required acceptance check has not passed: {key}')
    for group in PRERELEASE_ONE_OF_CHECKS:
        if not any(checks[key]['status'] == 'passed' for key in group):
            raise RuntimeError(f'Required acceptance check has not passed: one of {", ".join(group)}')
    lid26 = checks['macOS26ClosedLid']
    if lid26['status'] == 'passed' and not lid26['macOS'].startswith('26.'):
        raise RuntimeError('The lid check must run on macOS 26')
    lid27 = checks['macOS27ClosedLid']
    if lid27['status'] == 'passed' and not lid27['macOS'].startswith('27.'):
        raise RuntimeError('The lid check must run on macOS 27')
    return {'prerelease': True, **{
        status: [key for key in ACCEPTANCE_CHECKS if checks[key]['status'] == status]
        for status in ACCEPTANCE_STATUSES
    }}


def acceptance_verified(summary):
    return not (summary['failed'] or summary['notRun'])


def latest_metadata(manifest, acceptance):
    return {
        'released': True, 'version': manifest['version'], 'build': manifest['build'],
        'downloadURL': f"./releases/{manifest['version']}/{manifest['dmg']}",
        'sha256': manifest['dmgSHA256'], 'minimumMacOS': manifest['minimumMacOS'],
        'architecture': manifest['architecture'],
        'prerelease': acceptance['prerelease'],
        'unverified': acceptance['failed'] + acceptance['notRun'],
    }


def validate_disk_image(directory, manifest):
    """The DMG is the public download, so it needs its own notarization and checksum evidence."""
    if manifest.get('dmg') != f"Dilated-{manifest['version']}-macos-arm64.dmg":
        raise RuntimeError('Release version and DMG filename must agree')
    if manifest.get('dmgNotarizationStatus') != 'Accepted':
        raise RuntimeError('Accepted DMG notarization is required')
    if not all(manifest.get(key) is True for key in (
        'dmgSignatureVerified', 'dmgStapleVerified', 'dmgGatekeeperAccepted'
    )):
        raise RuntimeError('All DMG distribution checks must pass')
    image = directory / manifest['dmg']
    if hashlib.sha256(image.read_bytes()).hexdigest() != manifest['dmgSHA256']:
        raise RuntimeError('DMG checksum does not match the checked release')
    if image.stat().st_size != manifest['dmgBytes']:
        raise RuntimeError('DMG length does not match the checked release')


LIVE_SITE = 'https://dilated.app'


def default_public_dir():
    """The retained directory in the main checkout, whichever worktree this runs from."""
    common = subprocess.run(['git', 'rev-parse', '--path-format=absolute', '--git-common-dir'],
                            cwd=ROOT, check=True, capture_output=True, text=True).stdout.strip()
    return Path(common).parent / 'build/public-release-assets'


def fetch_live(path, timeout=10):
    with urllib.request.urlopen(f'{LIVE_SITE}{path}', timeout=timeout) as response:
        return response.read().decode()


def live_releases(fetch=fetch_live):
    """Return (latest version, every version the live latest.json and appcast reference)."""
    latest = json.loads(fetch('/releases/latest.json')).get('version')
    versions = {latest} if latest else set()
    for enclosure in ET.fromstring(fetch('/updates/appcast.xml')).iter('enclosure'):
        found = re.search(r'/releases/([^/]+)/', enclosure.get('url', ''))
        if found:
            versions.add(found.group(1))
    return latest, versions


def release_directories(public_dir):
    """Versions of releases/<version>/ directories whose release-manifest.json parses and names that version."""
    releases = Path(public_dir) / 'releases'
    if not releases.is_dir():
        return set()
    found = set()
    for path in releases.iterdir():
        try:
            manifest = json.loads((path / 'release-manifest.json').read_text())
        except (OSError, ValueError):
            continue
        if isinstance(manifest, dict) and manifest.get('version') == path.name:
            found.add(path.name)
    return found


def warn_if_history_missing(public_dir, fetch=fetch_live):
    """Warn (never fail) when a staging directory has no history but the live site has releases."""
    if release_directories(public_dir):
        return
    try:
        latest, _ = live_releases(fetch)
    except Exception:
        return
    if latest:
        print(f'WARNING: {public_dir} has no releases/ history but {LIVE_SITE} reports {latest}. '
              'Publishing from it would drop every earlier release. Use the retained '
              'build/public-release-assets in the main checkout.', file=sys.stderr)


def retain_public_assets(staged, retained):
    feed = (staged / 'updates/appcast.xml').read_bytes()
    latest = (staged / 'releases/latest.json').read_bytes()
    files = [path for path in (staged / 'releases').rglob('*') if path.is_file() and path != staged / 'releases/latest.json']
    for path in files:
        destination = retained / path.relative_to(staged)
        if destination.exists() and destination.read_bytes() != path.read_bytes():
            raise RuntimeError(f'Published release files are immutable: {destination.name}')
    for path in files:
        destination = retained / path.relative_to(staged)
        destination.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(path, destination)
    (retained / 'updates').mkdir(parents=True, exist_ok=True)
    temporary = retained / 'updates/appcast.xml.new'
    temporary.write_bytes(feed)
    os.replace(temporary, retained / 'updates/appcast.xml')
    temporary = retained / 'releases/latest.json.new'
    temporary.write_bytes(latest)
    os.replace(temporary, retained / 'releases/latest.json')


def validate_feed_build(feed, build):
    namespace = '{http://www.andymatuschak.org/xml-namespaces/sparkle}'
    versions = [int(item.text) for item in ET.parse(feed).iter(namespace + 'version')]
    if not versions or int(build) != max(versions):
        raise RuntimeError('The advertised download must be the newest build in the signed feed')


def validate_update_policy(info, public_key):
    if (info.get('SUPublicEDKey') != public_key or info.get('SURequireSignedFeed') is not True
            or info.get('SUVerifyUpdateBeforeExtraction') is not True
            or info.get('SURequireFeedBundleIdentifier') is not True
            or info.get('SUAllowsPackageUpdates') is not False
            or info.get('SUAllowsKeyRotationBeforeExtraction') is not False
            or info.get('DilatedUpdatesEnabled') is not True
            or info.get('SUSignedFeedFailureExpirationInterval') != 0
            or info.get('SUFeedURL') != 'https://dilated.app/updates/appcast.xml'):
        raise RuntimeError('The app must require the feed signing key used for publication')


def validate_feed_bundle_identifier(feed, bundle_id):
    namespace = '{http://www.andymatuschak.org/xml-namespaces/sparkle}'
    channel = ET.parse(feed).getroot().find('channel')
    elements = [] if channel is None else channel.findall(namespace + 'bundleIdentifier')
    if not elements or any((item.text or '').strip() != bundle_id for item in elements):
        raise RuntimeError('The signed feed must name the app bundle identifier')


def _check_build_above(version, build, other_version, other_build):
    try:
        published = int(other_build)
    except (TypeError, ValueError):
        return
    if other_version == version:
        if published != int(build):
            raise RuntimeError(f'Release {version} was published with build {published}; it cannot be restaged as {build}')
    elif int(build) <= published:
        raise RuntimeError(f'Release build number must be greater than every published build ({other_version} has {other_build})')


def validate_build_monotonic(public_dir, version, build, fetch=fetch_live):
    """Fail when the build is not above every published build, so Sparkle never sees a non-upgrade."""
    releases = Path(public_dir) / 'releases'
    if releases.is_dir():
        for path in sorted(releases.glob('*/release-manifest.json')):
            try:
                published = json.loads(path.read_text())
                other_version, other_build = published['version'], published['build']
            except (OSError, ValueError, KeyError, TypeError):
                continue
            _check_build_above(version, build, other_version, other_build)
    try:
        live = json.loads(fetch('/releases/latest.json'))
        other_version, other_build = live['version'], live['build']
    except Exception:
        return
    _check_build_above(version, build, other_version, other_build)


def cask_text(manifest):
    version = manifest.get('version')
    digest = manifest.get('dmgSHA256')
    if not isinstance(version, str) or not re.fullmatch(r'\d+\.\d+\.\d+(?:-(?:alpha|beta|rc)\.[1-9]\d*)?', version):
        raise ValueError('Invalid cask version')
    if not isinstance(digest, str) or not re.fullmatch(r'[0-9a-f]{64}', digest):
        raise ValueError('Invalid cask DMG checksum')
    livecheck = ''
    if PRERELEASE_VERSION.search(version):
        # The tap lists dilated in audit_exceptions/github_prerelease_allowlist.json.
        # At the first stable release, drop this skip (or replace it with a
        # github_releases livecheck) and tell the tap to remove the allowlist entry.
        livecheck = ('\n  livecheck do\n'
                     '    skip "Public beta; versions are tracked by scripts/check-cask-drift.sh."\n'
                     '  end\n\n')
    else:
        # Without this Homebrew reads git tags and reports the MAS tag
        # (mas/v1.0.0-build18) as the newest version.
        livecheck = ('\n  livecheck do\n'
                     '    url :url\n'
                     '    strategy :github_latest\n'
                     '  end\n\n')
    return f'''cask "dilated" do
  version "{version}"
  sha256 "{digest}"

  url "https://github.com/CodesWhat/dilated/releases/download/v#{{version}}/Dilated-#{{version}}-macos-arm64.dmg"
  name "Dilated"
  desc "Keep your Mac awake, with reasons"
  homepage "https://dilated.app/"
{livecheck}  auto_updates true
  depends_on arch: :arm64
  depends_on macos: :tahoe

  app "Dilated.app"
  binary "#{{appdir}}/Dilated.app/Contents/MacOS/dilated"

  uninstall_preflight_steps do
    run "Dilated.app/Contents/MacOS/dilated", base: :appdir, args: ["package-check"]
  end

  zap delete: "/private/etc/sudoers.d/dilated"

  caveats <<~EOS
    Before upgrading, turn off closed-lid mode and run dilated prepare-update.
    Within ten minutes of preparation, run brew upgrade --cask dilated.
    Reopen Dilated after the upgrade to restore unexpired timers with their original deadlines.

    Before removing Dilated, turn off closed-lid mode and run dilated prepare-uninstall.
    Within ten minutes of preparation, run brew uninstall --cask dilated.
    Normal uninstall preserves preferences and the closed-lid sudo rule.
    To remove the rule too, run dilated prepare-uninstall --remove-lid-permission,
    or uninstall with brew uninstall --zap --cask dilated.
  EOS
end
'''


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('release_directory', type=Path)
    parser.add_argument('--sparkle-account', default='com.codeswhat.dilated')
    parser.add_argument('--public-dir', type=Path,
                        help='Retained public artifact directory; keep it across releases '
                             '(default: build/public-release-assets in the main checkout)')
    parser.add_argument('--acceptance', type=Path,
                        help='Hardware/install evidence tied to these exact release artifacts. '
                             'Optional for GA: omitted, the standing owner waiver is applied and '
                             'saved as acceptance.json in the release directory')
    args = parser.parse_args()
    args.public_dir = args.public_dir or default_public_dir()
    warn_if_history_missing(args.public_dir.resolve())
    directory = args.release_directory.resolve()
    manifest = validate_archive(directory)
    record = load_acceptance(args.acceptance, directory, manifest)
    summary = validate_acceptance(record, manifest)
    version = manifest['version']
    metadata = release.release_metadata(ROOT)
    source = release.verify_source(ROOT, version)
    if metadata['DilatedDisplayVersion'] != version or source != manifest['sourceRevision']:
        raise RuntimeError('Release archive and checked source must agree')
    if metadata['CFBundleVersion'] != manifest['build']:
        raise RuntimeError('Release build numbers must agree')
    validate_build_monotonic(args.public_dir.resolve(), version, manifest['build'])
    tools = ROOT / '.build/artifacts/sparkle/Sparkle/bin'
    if not (tools / 'generate_appcast').is_file():
        raise RuntimeError('Resolve the pinned Sparkle package before staging')
    public_key = release.run([str(tools / 'generate_keys'), '--account', args.sparkle_account, '-p']).strip()
    with (directory / 'Dilated.app/Contents/Info.plist').open('rb') as file:
        info = plistlib.load(file)
    validate_update_policy(info, public_key)
    release.verify_disk_image(directory / manifest['dmg'], directory, 'public-dmg')
    with tempfile.TemporaryDirectory(prefix='dilated-public-check-') as temporary:
        extracted = Path(temporary)
        try:
            release.run(['ditto', '-x', '-k', str(directory / manifest['archive']), str(extracted)], timeout=180)
            release.verify_app(extracted / 'Dilated.app', directory, 'public-extracted')
            with (extracted / 'Dilated.app/Contents/Info.plist').open('rb') as file:
                extracted_info = plistlib.load(file)
            if extracted_info != info or info.get('DilatedSourceRevision') != source:
                raise RuntimeError('Extracted app metadata must match the checked source')
        finally:
            release.unregister_app(extracted / 'Dilated.app')
    output = directory / 'public'
    output.mkdir(exist_ok=False)
    releases = output / 'releases' / version
    updates = output / 'updates'
    releases.mkdir(parents=True)
    updates.mkdir()
    archive = directory / manifest['archive']
    shutil.copy2(archive, releases / archive.name)
    shutil.copy2(directory / f'{archive.name}.sha256', releases / f'{archive.name}.sha256')
    for name in (manifest['dmg'], f"{manifest['dmg']}.sha256"):
        shutil.copy2(directory / name, releases / name)
    source_archive = releases / f'Dilated-{version}-source.tar.gz'
    release.run(['git', 'archive', '--format=tar.gz', f'--prefix=Dilated-{version}-source/',
                 f'--output={source_archive}', source], cwd=ROOT, timeout=180)
    source_digest = hashlib.sha256(source_archive.read_bytes()).hexdigest()
    (releases / f'{source_archive.name}.sha256').write_text(f'{source_digest}  {source_archive.name}\n')
    public_manifest = {**manifest, 'sourceArchive': source_archive.name, 'sourceSHA256': source_digest,
                       'freshInstallVerified': fresh_install_verified(record),
                       'prerelease': summary['prerelease'], 'acceptance': summary,
                       'acceptanceVerified': acceptance_verified(summary)}
    if 'ownerWaiver' in summary:
        public_manifest['ownerWaiver'] = summary['ownerWaiver']
    cask = cask_text(manifest).encode()
    (releases / 'dilated.rb').write_bytes(cask)
    public_manifest.update(cask='dilated.rb', caskSHA256=hashlib.sha256(cask).hexdigest())
    (releases / 'release-manifest.json').write_text(json.dumps(public_manifest, indent=2) + '\n')
    (output / 'releases/latest.json').write_text(json.dumps(latest_metadata(manifest, summary), indent=2) + '\n')
    with tempfile.TemporaryDirectory(prefix='dilated-appcast-') as temporary:
        feed_directory = Path(temporary)
        shutil.copy2(archive, feed_directory / archive.name)
        shutil.copy2(ROOT / 'packaging/ReleaseNotes.txt', feed_directory / f'{archive.stem}.txt')
        release.run([str(tools / 'generate_appcast'), '--account', args.sparkle_account,
                     '--download-url-prefix', f'https://dilated.app/releases/{version}/',
                     '--link', 'https://dilated.app/', '--embed-release-notes',
                     '--maximum-deltas', '0', str(feed_directory)], timeout=180,
                    log=directory / 'appcast-generation.log')
        feed = feed_directory / 'appcast.xml'
        release.run([str(tools / 'sign_update'), '--account', args.sparkle_account, '--verify', str(feed)])
        validate_feed_build(feed, manifest['build'])
        validate_feed_bundle_identifier(feed, info['CFBundleIdentifier'])
        shutil.copy2(feed, updates / 'appcast.xml')
    retain_public_assets(output, args.public_dir.resolve())
    print(json.dumps({'publicDirectory': str(args.public_dir.resolve()), 'version': version,
                      'archiveSHA256': manifest['archiveSHA256'], 'dmgSHA256': manifest['dmgSHA256'],
                      'signedFeedVerified': True,
                      'sourceSHA256': source_digest}, indent=2))


if __name__ == '__main__':
    main()
