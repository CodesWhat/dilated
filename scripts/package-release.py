#!/usr/bin/env python3
"""Build and notarize a ZIP and a DMG installer from a clean, exact release tag without launching the app."""
# Adapted from Mouthtype, Scott Benson, under the Dilated MIT author grant.
import argparse
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ET
from xml.parsers.expat import ExpatError

# Developer ID Application certificate for team 3524374A2S, expires 2028-01-13; selected by SHA-1 because two certificates share the name.
DEVELOPER_ID = 'F94F47D1E6B11FEC23F1DDFCE8542CD84D895128'
PRIVACY_SOURCE = Path(__file__).resolve().parent.parent / 'packaging/PrivacyInfo.xcprivacy'
_spec = importlib.util.spec_from_file_location('unregister_app', Path(__file__).with_name('unregister-app.py'))
_launch_services = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(_launch_services)
unregister_app = _launch_services.unregister_app
_spec = importlib.util.spec_from_file_location('bundle_metadata', Path(__file__).with_name('bundle-metadata.py'))
_bundle_metadata = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(_bundle_metadata)
string_tables = _bundle_metadata.string_tables


def run(args, *, cwd=None, timeout=60, log=None):
    if log:
        with Path(log).open('w') as output:
            subprocess.run(args, cwd=cwd, stdout=output, stderr=subprocess.STDOUT, check=True, timeout=timeout)
        return ''
    result = subprocess.run(args, cwd=cwd, capture_output=True, text=True, timeout=timeout)
    if result.returncode:
        raise RuntimeError(f'{args[0]} failed ({result.returncode}): {result.stdout}{result.stderr}')
    return result.stdout


def release_metadata(root):
    with (root / 'packaging/Version.plist').open('rb') as file:
        metadata = plistlib.load(file)
    version = metadata.get('DilatedDisplayVersion', '')
    number = r'(?:0|[1-9][0-9]*)'
    if not re.fullmatch(rf'{number}\.{number}\.{number}(?:-(?:alpha|beta|rc)\.[1-9][0-9]*)?', version):
        raise RuntimeError('Invalid release display version')
    if metadata.get('CFBundleShortVersionString') != version.split('-')[0]:
        raise RuntimeError('Marketing version must match the release version')
    if not re.fullmatch(r'[1-9][0-9]*', metadata.get('CFBundleVersion', '')):
        raise RuntimeError('Build number must be a positive integer')
    return metadata


def verify_source(root, version, candidate=False):
    if run(['git', 'status', '--porcelain'], cwd=root).strip():
        raise RuntimeError('Release source must be clean, including untracked files')
    head = run(['git', 'rev-parse', 'HEAD'], cwd=root).strip()
    if candidate:
        return head
    tagged = run(['git', 'rev-parse', f'refs/tags/v{version}^{{commit}}'], cwd=root).strip()
    if head != tagged:
        raise RuntimeError('HEAD must match the exact release tag')
    return head


def create_output(base, version):
    output = base / version
    output.mkdir(parents=True, exist_ok=False)
    return output


def validate_retired_helper_bundle(app):
    """The privileged helper is gone. Its LaunchDaemon plist ships for one release so macOS can
    unregister the job older installs still have; the executable must not."""
    name = 'com.codeswhat.dilated.helper'
    try:
        with (app / f'Contents/Library/LaunchDaemons/{name}.plist').open('rb') as file:
            daemon = plistlib.load(file)
    except (OSError, plistlib.InvalidFileException) as error:
        raise RuntimeError(f'The bundled helper migration plist is missing or unreadable: {error}') from error
    expected = {'Label': name, 'BundleProgram': 'Contents/MacOS/dilated-helper',
                'MachServices': {name: True}, 'UserName': 'root', 'RunAtLoad': True, 'KeepAlive': True}
    if any(daemon.get(key) != value for key, value in expected.items()):
        raise RuntimeError('The bundled helper migration plist has an invalid LaunchDaemon configuration')
    if (app / expected['BundleProgram']).exists():
        raise RuntimeError('The retired helper executable must not be bundled')


def validate_automation_bundle(app):
    try:
        with (app / 'Contents/Info.plist').open('rb') as file:
            info = plistlib.load(file)
        resources = app / 'Contents/Resources'
        metadata = json.loads((resources / 'Metadata.appintents/extract.actionsdata').read_bytes())
        dictionary = ET.parse(resources / 'Dilated.sdef')
        expected = {'StartAwakeIntent', 'StopAwakeIntent', 'AwakeStatusIntent', 'ExtendAwakeIntent',
                    'SetClosedLidIntent'}
        actions = metadata['actions']
        # controls-bundle.py checks these two: they run in the foreground and aren't discoverable.
        foreground = {'SetAwakeControlIntent', 'SetAwakeWidgetIntent'}
        focus = actions.get('SetAwakeFocusFilterIntent', {})
        parameters = focus.get('parameters', [])
        extend = {item['name']: item for item in actions.get('ExtendAwakeIntent', {}).get('parameters', [])}
        closed_lid = actions.get('SetClosedLidIntent', {})
        lid_parameters = {item['name']: item for item in closed_lid.get('parameters', [])}
        hold_type = {'entity': {'wrapper': {'typeName': 'AwakeHoldEntity'}}}
        if (not info.get('NSAppleScriptEnabled') or info.get('OSAScriptingDefinition') != 'Dilated.sdef'
                or set(actions) != expected | {'SetAwakeFocusFilterIntent'} | foreground
                or not metadata.get('autoShortcutProviderMangledName')
                or {item['actionIdentifier'] for item in metadata['autoShortcuts']} != expected
                or focus.get('systemProtocols') != ['com.apple.link.systemProtocol.FocusConfiguration']
                or len(parameters) != 1 or parameters[0].get('name') != 'rule'
                or parameters[0].get('isOptional') is not True
                or parameters[0].get('valueType') != {'entity': {'wrapper': {'typeName': 'FocusTriggerEntity'}}}
                or 'FocusTriggerEntity' not in metadata.get('entities', {})
                or 'AwakeHoldEntity' not in metadata.get('entities', {})
                or extend.get('hold', {}).get('valueType') != hold_type
                or extend.get('hold', {}).get('isOptional') is not False
                or lid_parameters.get('hold', {}).get('valueType') != hold_type
                or lid_parameters.get('holdID', {}).get('isOptional') is not True
                or closed_lid.get('isAuthPolExplicit') is not True
                or closed_lid.get('authenticationPolicy') not in (1, 2)
                or any(action.get('supportedModes') != 1 or not action.get('isDiscoverable')
                       for name, action in actions.items() if name not in foreground)):
            raise ValueError('Invalid intent or scripting configuration')
        codes = {'DilA' + code for code in ['cAct', 'cmOn', 'cOff', 'STRm', 'DSOK', 'AWDS', 'PTDS',
                                          'CDMK', 'ECDM', 'DCDM', 'SisT', 'TrEn', 'EnTr', 'DsTr']}
        commands = dictionary.findall('./suite/command')
        if (len(commands) != len(codes) or {item.get('code') for item in commands} != codes
                or any(item.find('cocoa') is None
                       or item.find('cocoa').get('class') != 'DilatedScriptCommand' for item in commands)):
            raise ValueError('Invalid scripting dictionary')
    except (OSError, ValueError, KeyError, TypeError, ET.ParseError) as error:
        raise RuntimeError(f'The app has missing or invalid automation metadata: {error}') from error


def validate_string_catalog(app):
    """The compiled catalog has to be in the main bundle, where Text and String(localized:) look, for every
    language the app declares. So does an InfoPlist table with each permission prompt the Info.plist declares."""
    try:
        with (app / 'Contents/Info.plist').open('rb') as file:
            info = plistlib.load(file)
        string_tables(app)
        prompts = sorted(key for key in info if key.endswith('UsageDescription'))
        if prompts:
            for language, strings in string_tables(app, 'InfoPlist').items():
                missing = [key for key in prompts if key not in strings]
                if missing:
                    raise ValueError(f'the {language} InfoPlist table has no {", ".join(missing)}')
    except (OSError, plistlib.InvalidFileException, ValueError) as error:
        raise RuntimeError(f'The app is missing its compiled string catalog: {error}') from error
    if 'en' not in info.get('CFBundleLocalizations', []):
        raise RuntimeError('The app needs a non-empty string catalog and en in CFBundleLocalizations')


def summary_keys(value):
    """The key of every parameter summary in App Intents metadata, however deeply it's nested."""
    if isinstance(value, dict):
        if 'summaryString' in value:
            yield value['summaryString']['formatString']
        for child in value.values():
            yield from summary_keys(child)
    elif isinstance(value, list):
        for child in value:
            yield from summary_keys(child)


def resource_keys(value):
    """The key of every localized string resource in App Intents metadata: titles, descriptions, parameters and
    short titles. Shortcut phrases are plain keys in `phraseTemplates` and belong to the AppShortcuts table."""
    if isinstance(value, dict):
        if isinstance(value.get('key'), str) and 'alternatives' in value:
            yield value['key']
        for name, child in value.items():
            if name != 'phraseTemplates':
                yield from resource_keys(child)
    elif isinstance(value, list):
        for child in value:
            yield from resource_keys(child)


def validate_intent_strings(app):
    """The compiler extracts neither parameter summaries nor shortcut phrases, so the catalogs get them from the
    source. The bundle's own metadata says which keys the system looks up."""
    missing = []
    try:
        metadata = json.loads((app / 'Contents/Resources/Metadata.appintents/extract.actionsdata').read_bytes())
        wanted = {'Localizable': set(summary_keys(metadata['actions']))
                  | set(resource_keys([metadata['actions'], metadata.get('entities', {}),
                                       metadata.get('autoShortcuts', [])])),
                  'AppShortcuts': {phrase['key'] for shortcut in metadata.get('autoShortcuts', [])
                                   for phrase in shortcut['phraseTemplates']}}
        for table, keys in wanted.items():
            if not keys:
                continue
            for language, strings in string_tables(app, table).items():
                # xcstringstool numbers the values of a string set.
                missing += [f'{key!r} is not in the {language} {table} table' for key in sorted(keys)
                            if key not in strings and f'#!SET#!_{key}[0]' not in strings]
    except (OSError, KeyError, TypeError, ValueError, plistlib.InvalidFileException) as error:
        raise RuntimeError(f'The app intents text could not be checked: {error}') from error
    if missing:
        raise RuntimeError('App Intents text without a catalog entry: ' + '; '.join(missing))


def validate_privacy_manifest(app):
    """The bundle has to carry packaging/PrivacyInfo.xcprivacy unchanged, and it never claims tracking."""
    try:
        packaged = (app / 'Contents/Resources/PrivacyInfo.xcprivacy').read_bytes()
        manifest = plistlib.loads(packaged)
    except (OSError, ValueError, ExpatError, plistlib.InvalidFileException) as error:
        raise RuntimeError(f'The privacy manifest is missing or unreadable: {error}') from error
    if (not isinstance(manifest, dict) or manifest.get('NSPrivacyTracking') is not False
            or manifest.get('NSPrivacyTrackingDomains') != []):
        raise RuntimeError('The privacy manifest must declare no tracking and no tracking domains')
    if packaged != PRIVACY_SOURCE.read_bytes():
        raise RuntimeError('The privacy manifest differs from packaging/PrivacyInfo.xcprivacy')


def verify_requirement(executable, requirement):
    run(['codesign', '--verify', '--strict', '-R', '=' + requirement, str(executable)])


def verify_app(app, output, label):
    validate_retired_helper_bundle(app)
    validate_automation_bundle(app)
    validate_string_catalog(app)
    validate_intent_strings(app)
    validate_privacy_manifest(app)
    run([sys.executable, str(Path(__file__).with_name('controls-bundle.py')), str(app), '--signed'])
    run(['codesign', '--verify', '--deep', '--strict', str(app)])
    requirement = 'identifier "com.codeswhat.dilated" and anchor apple generic and certificate leaf[subject.OU] = "3524374A2S"'
    verify_requirement(app, requirement)
    run(['xcrun', 'stapler', 'validate', str(app)], log=output / f'{label}-staple.log')
    run(['spctl', '--assess', '--type', 'execute', '--verbose=2', str(app)], log=output / f'{label}-gatekeeper.log')


def create_update_archive(app, archive):
    run(['ditto', '-c', '-k', '--sequesterRsrc', '--keepParent', str(app), str(archive)], timeout=180)


ASC_DIRECTORY = Path.home() / '.appstoreconnect'


def read_asc_config(config):
    """Parse KEY=VALUE lines (optionally prefixed with export) without evaluating the file."""
    values = {}
    for line in Path(config).read_text().splitlines():
        line = line.strip()
        if not line or line.startswith('#'):
            continue
        if line.startswith('export '):
            line = line[len('export '):].strip()
        name, separator, value = line.partition('=')
        if separator:
            values[name.strip()] = value.strip().strip('"\'')
    return values


def api_key_auth(directory=ASC_DIRECTORY):
    """Return notarytool API-key arguments, or None when no key file is stored. Values are never printed."""
    directory = Path(directory)
    config = directory / 'config.env'
    if not config.is_file():
        return None
    values = read_asc_config(config)
    key_id, issuer = values.get('ASC_KEY_ID'), values.get('ASC_ISSUER_ID')
    if not key_id or not issuer:
        return None
    key = directory / 'private_keys' / f'AuthKey_{key_id}.p8'
    if not key.is_file():
        return None
    return ['--key', str(key), '--key-id', key_id, '--issuer', issuer]


def notary_auth(profile=None, directory=ASC_DIRECTORY):
    """An explicit Keychain profile overrides; otherwise the App Store Connect API key is the default."""
    if profile:
        return ['--keychain-profile', profile]
    auth = api_key_auth(directory)
    if auth is None:
        raise RuntimeError(f'No notarization credentials: add ASC_KEY_ID, ASC_ISSUER_ID and the matching '
                           f'AuthKey_<id>.p8 under {directory}, or pass --notary-profile')
    return auth


def notarize(path, auth, output, prefix=''):
    """Submit, wait (ten-minute limit), and require Accepted. Returns (submission id, result)."""
    submitted = run(['xcrun', 'notarytool', 'submit', str(path), *auth,
                     '--output-format', 'json'], timeout=300)
    (output / f'{prefix}notarization-submit-output.json').write_text(submitted)
    submission = json.loads(submitted)
    (output / f'{prefix}notarization-submission.json').write_text(json.dumps(submission, indent=2) + '\n')
    submission_id = submission['id']
    print(f'Apple submission {submission_id}; waiting up to ten minutes', flush=True)
    try:
        status = json.loads(run(['xcrun', 'notarytool', 'wait', submission_id, *auth,
                                 '--output-format', 'json', '--timeout', '10m'], timeout=630))
    except Exception:
        run(['xcrun', 'notarytool', 'info', submission_id, *auth,
             '--output-format', 'json'], log=output / f'{prefix}notarization-last-status.json')
        raise
    (output / f'{prefix}notarization-result.json').write_text(json.dumps(status, indent=2) + '\n')
    if status.get('status') != 'Accepted':
        run(['xcrun', 'notarytool', 'log', submission_id, *auth],
            log=output / f'{prefix}notarization-rejection.json')
        raise RuntimeError(f'Apple did not accept this file: {status.get("status")}')
    return submission_id, status


def verify_disk_image(image, output, label):
    """Signature, ticket and Gatekeeper checks on the DMG, then on the app inside it."""
    run(['codesign', '--verify', '--strict', str(image)])
    run(['xcrun', 'stapler', 'validate', str(image)], log=output / f'{label}-staple.log')
    run(['spctl', '--assess', '--type', 'open', '--context', 'context:primary-signature',
         '--verbose=2', str(image)], log=output / f'{label}-gatekeeper.log')
    with tempfile.TemporaryDirectory(prefix='dilated-dmg-mount-') as mount:
        run(['hdiutil', 'attach', '-readonly', '-nobrowse', '-noautoopen', '-mountpoint', mount, str(image)],
            timeout=180)
        try:
            volume = Path(mount)
            if not (volume / 'Applications').is_symlink() or os.readlink(volume / 'Applications') != '/Applications':
                raise RuntimeError('The DMG must carry an Applications alias')
            verify_app(volume / 'Dilated.app', output, f'{label}-app')
        finally:
            unregister_app(Path(mount) / 'Dilated.app')
            run(['hdiutil', 'detach', mount], timeout=120)


def create_disk_image(app, image, identity):
    root = Path(__file__).resolve().parent.parent
    run([sys.executable, str(root / 'scripts/build-dmg.py'), '--app', str(app), '--output', str(image),
         '--identity', identity], cwd=root, timeout=900)
    return image


def build_app(root, output, identity, enable_updates=False):
    output.mkdir(parents=True, exist_ok=True)
    environment = os.environ.copy()
    environment['DILATED_BUILD_DIR'] = str(output)
    environment['DILATED_SIGN_IDENTITY'] = identity
    environment['DILATED_ENABLE_UPDATES'] = '1' if enable_updates else '0'
    log_path = output / 'build.log'
    try:
        with log_path.open('w') as log:
            subprocess.run(['bash', 'scripts/build-app.sh', 'release'], cwd=root, env=environment,
                           stdout=log, stderr=subprocess.STDOUT, check=True, timeout=1200)
    except (subprocess.CalledProcessError, subprocess.TimeoutExpired) as error:
        tail = '\n'.join(log_path.read_text(errors='replace').splitlines()[-60:])
        status = (f'exit {error.returncode}' if isinstance(error, subprocess.CalledProcessError)
                  else 'timed out')
        raise RuntimeError(f'build-app.sh release failed ({status}); last lines:\n{tail}') from error


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--notary-profile', help='Keychain profile; overrides the default App Store Connect API key')
    parser.add_argument('--output-dir', type=Path)
    parser.add_argument('--check-automation', type=Path, help='Validate local app automation payload only')
    parser.add_argument('--identity', default=DEVELOPER_ID)
    parser.add_argument('--candidate', action='store_true', help='Build a clean local test candidate without a release tag; it cannot be published')
    args = parser.parse_args()
    if args.check_automation:
        validate_automation_bundle(args.check_automation)
        validate_string_catalog(args.check_automation)
        validate_intent_strings(args.check_automation)
        return
    if args.output_dir is None:
        parser.error('--output-dir is required when building a release')
    auth = notary_auth(args.notary_profile)
    root = Path(__file__).resolve().parent.parent
    metadata = release_metadata(root)
    version = metadata['DilatedDisplayVersion']
    source = verify_source(root, version, candidate=args.candidate)
    if run(['uname', '-m']).strip() != 'arm64':
        raise RuntimeError('Build this release on an Apple Silicon Mac')
    output = create_output(args.output_dir.resolve(), f'{version}-{source[:12]}' if args.candidate else version)
    app = output / 'Dilated.app'
    print(f'Building {version} from {source}', flush=True)
    try:
        build_app(root, output, args.identity, enable_updates=not args.candidate)
        validate_retired_helper_bundle(app)
        validate_privacy_manifest(app)
        with (app / 'Contents/Info.plist').open('rb') as file:
            info = plistlib.load(file)
        for key in ('DilatedDisplayVersion', 'CFBundleShortVersionString', 'CFBundleVersion'):
            if info.get(key) != metadata[key]:
                raise RuntimeError(f'Built app has the wrong {key}')
        if info.get('DilatedSourceRevision') != source:
            raise RuntimeError('Built app does not identify the release source')
        identity = subprocess.run(['codesign', '-dvv', str(app)], capture_output=True, text=True, check=True).stderr
        if 'Authority=Developer ID Application:' not in identity or 'TeamIdentifier=3524374A2S' not in identity:
            raise RuntimeError('A CodesWhat Developer ID signature is required')
        run(['codesign', '--verify', '--deep', '--strict', str(app)])
        upload = output / 'notarization-upload.zip'
        run(['ditto', '-c', '-k', '--sequesterRsrc', '--keepParent', str(app), str(upload)], timeout=180)
        print('Submitting the signed app to Apple', flush=True)
        submission_id, status = notarize(upload, auth, output)
        run(['xcrun', 'stapler', 'staple', str(app)], log=output / 'stapling.log')
        verify_app(app, output, 'original')
        print('Apple accepted the app; building and checking the final ZIP', flush=True)
        filename = f'Dilated-{version}-macos-arm64.zip'
        archive = output / filename
        create_update_archive(app, archive)
        with tempfile.TemporaryDirectory(prefix='dilated-package-') as temporary:
            extracted = Path(temporary) / 'extracted'
            try:
                run(['ditto', '-x', '-k', str(archive), str(extracted)], timeout=180)
                verify_app(extracted / 'Dilated.app', output, 'extracted')
            finally:
                unregister_app(extracted / 'Dilated.app')
        digest = hashlib.sha256(archive.read_bytes()).hexdigest()
        print('Building the DMG installer from the stapled app', flush=True)
        image_name = f'Dilated-{version}-macos-arm64.dmg'
        # Sign the DMG with the same SHA-1 as the app; the certificate name is ambiguous.
        image = create_disk_image(app, output / image_name, args.identity)
        print('Submitting the signed DMG to Apple', flush=True)
        image_submission_id, image_status = notarize(image, auth, output, 'dmg-')
        run(['xcrun', 'stapler', 'staple', str(image)], log=output / 'dmg-stapling.log')
        verify_disk_image(image, output, 'dmg')
        image_digest = hashlib.sha256(image.read_bytes()).hexdigest()
        (output / f'{image_name}.sha256').write_text(f'{image_digest}  {image_name}\n')
        (output / f'{filename}.sha256').write_text(f'{digest}  {filename}\n')
        manifest = {'version': version, 'build': metadata['CFBundleVersion'],
                    'candidate': args.candidate, 'tag': None if args.candidate else f'v{version}',
                    'updatesEnabled': info.get('DilatedUpdatesEnabled') is True,
                    'sourceRevision': source, 'architecture': 'arm64', 'minimumMacOS': '26.0',
                    'archive': filename, 'archiveSHA256': digest, 'archiveBytes': archive.stat().st_size,
                    'notarizationID': submission_id, 'notarizationStatus': status['status'],
                    'signatureVerified': True, 'stapleVerified': True, 'extractedGatekeeperAccepted': True,
                    'dmg': image_name, 'dmgSHA256': image_digest, 'dmgBytes': image.stat().st_size,
                    'dmgNotarizationID': image_submission_id, 'dmgNotarizationStatus': image_status['status'],
                    'dmgSignatureVerified': True, 'dmgStapleVerified': True, 'dmgGatekeeperAccepted': True,
                    'freshInstallVerified': False}
        (output / 'release-manifest.json').write_text(json.dumps(manifest, indent=2) + '\n')
        upload.unlink()
        print(json.dumps(manifest, indent=2), flush=True)
    finally:
        unregister_app(app)


if __name__ == '__main__':
    main()
