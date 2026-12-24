import ctypes
import hashlib
import importlib.util
import pathlib
import plistlib
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
import zipfile

SCRIPT = pathlib.Path(__file__).resolve().parents[2] / 'scripts/package-release.py'
spec = importlib.util.spec_from_file_location('package_release', SCRIPT)
release = importlib.util.module_from_spec(spec)
spec.loader.exec_module(release)


def socket_directories_for(state):
    """Candidate control-socket directories under the per-user Darwin temp dir (mirrors SocketEndpoint)."""
    buffer = ctypes.create_string_buffer(1024)
    ctypes.CDLL(None).confstr(65537, buffer, len(buffer))  # _CS_DARWIN_USER_TEMP_DIR
    base = pathlib.Path(buffer.value.decode())
    digest = hashlib.sha256(str(state).encode()).hexdigest()
    return [base / f"com.codeswhat.dilated-{digest[:16]}", base / f"dilated-{digest[:12]}", base / f"d-{digest[:8]}"]


class ReleaseGuardsTests(unittest.TestCase):
    def test_login_recovery_is_a_one_shot_bundled_cli_job(self):
        root = SCRIPT.parents[1]
        name = 'com.codeswhat.dilated.login-recovery.plist'
        job = plistlib.loads((root / 'packaging' / name).read_bytes())
        self.assertEqual(job, {
            'Label': name.removesuffix('.plist'),
            'BundleProgram': 'Contents/MacOS/dilated',
            'ProgramArguments': ['dilated', '_recover-at-login'],
            'RunAtLoad': True,
        })
        self.assertIn(f'packaging/{name}', (root / 'scripts/build-app.sh').read_text())
        self.assertNotIn(name, (root / 'scripts/build-mas.sh').read_text())

    @unittest.skipUnless(sys.platform == "darwin", "Archive integration requires macOS ditto")
    def test_update_zip_places_only_the_app_at_the_archive_root(self):
        app = self.root / 'Dilated.app'
        (app / 'Contents').mkdir(parents=True)
        (app / 'Contents/Info.plist').write_bytes(b'fixture app metadata')
        archive = self.root / 'update.zip'
        release.create_update_archive(app, archive)
        with zipfile.ZipFile(archive) as zipped:
            paths = [name for name in zipped.namelist() if not name.startswith('__MACOSX/')]
            self.assertTrue(paths)
            self.assertTrue(all(name.startswith('Dilated.app/') for name in paths), paths)
            self.assertEqual(zipped.read('Dilated.app/Contents/Info.plist'), b'fixture app metadata')

    def test_a_failed_app_build_surfaces_the_log_tail(self):
        (self.root / 'scripts').mkdir()
        (self.root / 'scripts/build-app.sh').write_text(
            'for i in $(seq 1 100); do echo "line $i"; done\necho "boom: signing failed" >&2\nexit 3\n')
        with self.assertRaises(RuntimeError) as caught:
            release.build_app(self.root, self.root / 'out', '-')
        message = str(caught.exception)
        self.assertIn('exit 3', message)
        self.assertIn('boom: signing failed', message)
        self.assertIn('line 100', message)
        self.assertNotIn('line 30\n', message)

    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix='dilated-release-test-')
        self.addCleanup(self.temp.cleanup)
        self.root = pathlib.Path(self.temp.name)
        self.git('init', '-q')
        self.git('config', 'user.name', 'Release Test')
        self.git('config', 'user.email', 'release@example.invalid')
        self.git('config', 'commit.gpgsign', 'false')
        (self.root / '.gitignore').write_text('.planning/\n.claude/\n')
        self.git('add', '.gitignore')
        (self.root / 'source.txt').write_text('reviewed source\n')
        self.git('add', 'source.txt')
        self.git('commit', '-qm', 'initial fixture')
        self.git('tag', 'v0.1.0-alpha.1')

    def git(self, *args):
        return subprocess.check_output(['git', *args], cwd=self.root, text=True).strip()

    def test_exact_clean_tag_is_accepted(self):
        self.assertEqual(release.verify_source(self.root, '0.1.0-alpha.1'), self.git('rev-parse', 'HEAD'))

    def test_local_candidate_uses_clean_source_without_a_release_tag(self):
        self.assertEqual(release.verify_source(self.root, '1.0.0-beta.1', candidate=True), self.git('rev-parse', 'HEAD'))
        (self.root / 'unreviewed.txt').write_text('unfinished change')
        with self.assertRaisesRegex(RuntimeError, 'clean'):
            release.verify_source(self.root, '1.0.0-beta.1', candidate=True)

    @unittest.skipUnless(sys.platform == "darwin", "Signed bundle integration requires macOS")
    def test_packager_builds_into_its_own_output_with_canonical_metadata_and_retired_helper_plist(self):
        output = self.root / 'bundle output'
        self.addCleanup(release.unregister_app, output / 'Dilated.app')
        release.build_app(SCRIPT.parents[1], output, '-', enable_updates=True)
        app = output / 'Dilated.app'
        with (app / 'Contents/Info.plist').open('rb') as file:
            info = plistlib.load(file)
        metadata = release.release_metadata(SCRIPT.parents[1])
        self.assertEqual(info['DilatedDisplayVersion'], metadata['DilatedDisplayVersion'])
        self.assertEqual(info['CFBundleVersion'], metadata['CFBundleVersion'])
        self.assertEqual(info['CFBundleIdentifier'], 'com.codeswhat.dilated')
        self.assertIn('Wi-Fi', info['NSLocationUsageDescription'])
        self.assertIn('paired devices', info['NSBluetoothAlwaysUsageDescription'])
        self.assertIn('event times', info['NSCalendarsFullAccessUsageDescription'])
        signed = subprocess.run(['codesign', '-d', '--entitlements', ':-', str(app)],
                                capture_output=True, check=True)
        entitlements = plistlib.loads(signed.stdout)
        self.assertTrue(entitlements['com.apple.security.personal-information.location'])
        self.assertTrue(entitlements['com.apple.security.personal-information.calendars'])
        self.assertNotIn('com.apple.wifi.events', entitlements)
        self.assertEqual(entitlements['com.apple.security.application-groups'],
                         ['3524374A2S.com.codeswhat.dilated.controls'])
        control = app / 'Contents/PlugIns/DilatedControls.appex'
        self.assertTrue((control / 'Contents/MacOS/DilatedControls').is_file())
        control_info = plistlib.loads((control / 'Contents/Info.plist').read_bytes())
        self.assertEqual(control_info['CFBundleIdentifier'], 'com.codeswhat.dilated.controls')
        self.assertEqual(control_info['CFBundleVersion'], metadata['CFBundleVersion'])
        for binary in ['dilated']:
            signed_child = subprocess.run(
                ['codesign', '-d', '--entitlements', ':-', str(app / 'Contents/MacOS' / binary)],
                capture_output=True, check=True)
            self.assertNotIn(b'com.apple.wifi.events', signed_child.stdout)
            self.assertNotIn(b'com.apple.security.personal-information.location', signed_child.stdout)
            self.assertNotIn(b'com.apple.security.personal-information.calendars', signed_child.stdout)
        self.assertEqual(len(info['DilatedSourceRevision']), 40)
        framework = app / 'Contents/Frameworks/Sparkle.framework'
        self.assertTrue((framework / 'Versions/B/Sparkle').is_file())
        self.assertTrue((app / 'Contents/Resources/Sparkle-LICENSE').is_file())
        self.assertEqual(info['SUPublicEDKey'], 'ehOxBirzN5y9MqUzYKsrYwgn4MAle82Z3rQIvYpZlhY=')
        self.assertEqual(info['SUFeedURL'], 'https://dilated.app/updates/appcast.xml')
        self.assertTrue(info['SURequireSignedFeed'])
        self.assertEqual(info['SUSignedFeedFailureExpirationInterval'], 0)
        self.assertTrue(info['SUVerifyUpdateBeforeExtraction'])
        self.assertIs(info['SURequireFeedBundleIdentifier'], True)
        self.assertIs(info['SUAllowsPackageUpdates'], False)
        self.assertIs(info['SUAllowsKeyRotationBeforeExtraction'], False)
        self.assertTrue(info['DilatedUpdatesEnabled'])
        self.assertNotIn('SUEnableAutomaticChecks', info)
        self.assertIs(info['SUAllowsAutomaticUpdates'], False)
        release.validate_automation_bundle(app)
        import json
        actions = json.loads((app / 'Contents/Resources/Metadata.appintents/extract.actionsdata').read_bytes())['actions']
        display = next(item for item in actions['StartAwakeIntent']['parameters'] if item['name'] == 'allowDisplaySleep')
        self.assertFalse(display['isOptional'])
        self.assertEqual(display['typeSpecificMetadata'], [
            'LNValueTypeSpecificMetadataKeyDefaultValue', {'int': {'wrapper': 1}}])
        focus = actions['SetAwakeFocusFilterIntent']
        self.assertEqual(focus['systemProtocols'], ['com.apple.link.systemProtocol.FocusConfiguration'])
        self.assertTrue(focus['isDiscoverable'])
        self.assertTrue(focus['parameters'][0]['isOptional'])
        metadata_path = app / 'Contents/Resources/Metadata.appintents/extract.actionsdata'
        original = metadata_path.read_bytes()
        for action, field, value in [
            ('SetAwakeFocusFilterIntent', 'systemProtocols', []),
            ('SetAwakeFocusFilterIntent', 'parameters', []),
            ('SetAwakeFocusFilterIntent', 'isDiscoverable', False),
            ('ExtendAwakeIntent', 'parameters', []),
            ('SetClosedLidIntent', 'parameters', []),
            ('SetClosedLidIntent', 'authenticationPolicy', 0),
        ]:
            with self.subTest(invalid_action=action, field=field):
                invalid = json.loads(original)
                invalid['actions'][action][field] = value
                metadata_path.write_text(json.dumps(invalid))
                try:
                    with self.assertRaisesRegex(RuntimeError, 'automation'):
                        release.validate_automation_bundle(app)
                finally:
                    metadata_path.write_bytes(original)
        linked = subprocess.check_output(['otool', '-L', str(app / 'Contents/MacOS/DilatedApp')], text=True)
        self.assertIn('@rpath/Sparkle.framework', linked)
        for binary in ['dilated']:
            linked = subprocess.check_output(['otool', '-L', str(app / 'Contents/MacOS' / binary)], text=True)
            self.assertNotIn('Sparkle', linked)
        with (app / 'Contents/Library/LaunchDaemons/com.codeswhat.dilated.helper.plist').open('rb') as file:
            helper = plistlib.load(file)
        self.assertEqual(helper['BundleProgram'], 'Contents/MacOS/dilated-helper')
        self.assertFalse((app / helper['BundleProgram']).exists())
        release.validate_retired_helper_bundle(app)
        subprocess.run(['codesign', '--verify', '--deep', '--strict', str(app)], check=True)
        import os
        state = self.root / 'launch-state'
        state.mkdir()
        (state / 'settings.json').write_text('{"onboardingComplete":true}')
        environment = dict(os.environ, DILATED_STATE_DIR=str(state))
        process = subprocess.Popen([str(app / 'Contents/MacOS/DilatedApp')], env=environment,
                                   stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, text=True)
        try:
            deadline = time.monotonic() + 8
            while time.monotonic() < deadline and process.poll() is None:
                result = subprocess.run([str(app / 'Contents/MacOS/dilated'), 'status', '--json'],
                                        env=environment, capture_output=True, text=True, timeout=4)
                if result.returncode == 0:
                    self.assertTrue(json.loads(result.stdout)['ok'])
                    break
                time.sleep(0.1)
            else:
                error = process.stderr.read() if process.poll() is not None else 'App did not start its control connection'
                self.fail(error or f'App exited with status {process.poll()} before starting control')
        finally:
            if process.poll() is None:
                process.terminate()
            process.communicate(timeout=5)
            for socket_directory in socket_directories_for(state):
                shutil.rmtree(socket_directory, ignore_errors=True)
        release.verify_requirement(app, 'identifier "com.codeswhat.dilated"')
        with self.assertRaises(RuntimeError):
            release.verify_requirement(app, 'identifier "com.codeswhat.other"')

    def test_missing_automation_metadata_cannot_ship(self):
        app = self.root / 'Dilated.app'
        folder = app / 'Contents'
        folder.mkdir(parents=True)
        with (folder / 'Info.plist').open('wb') as file:
            plistlib.dump({'NSAppleScriptEnabled': True, 'OSAScriptingDefinition': 'Dilated.sdef'}, file)
        with self.assertRaisesRegex(RuntimeError, 'automation'):
            release.validate_automation_bundle(app)

    def test_a_mispackaged_helper_plist_cannot_reach_notarization(self):
        app = self.root / 'Dilated.app'
        folder = app / 'Contents/Library/LaunchDaemons'
        folder.mkdir(parents=True)
        correct = {'Label': 'com.codeswhat.dilated.helper',
                   'BundleProgram': 'Contents/MacOS/dilated-helper',
                   'MachServices': {'com.codeswhat.dilated.helper': True},
                   'UserName': 'root', 'RunAtLoad': True, 'KeepAlive': True}
        for key, value in [('Label', 'other'), ('BundleProgram', '/tmp/other'),
                           ('RunAtLoad', False), ('KeepAlive', False), ('UserName', 'nobody')]:
            with self.subTest(key=key):
                with (folder / 'com.codeswhat.dilated.helper.plist').open('wb') as file:
                    plistlib.dump({**correct, key: value}, file)
                with self.assertRaisesRegex(RuntimeError, 'helper'):
                    release.validate_retired_helper_bundle(app)

    def test_the_retired_helper_plist_ships_but_its_executable_cannot(self):
        app = self.root / 'Dilated.app'
        folder = app / 'Contents/Library/LaunchDaemons'
        folder.mkdir(parents=True)
        with self.assertRaisesRegex(RuntimeError, 'migration plist'):
            release.validate_retired_helper_bundle(app)
        correct = {'Label': 'com.codeswhat.dilated.helper',
                   'BundleProgram': 'Contents/MacOS/dilated-helper',
                   'MachServices': {'com.codeswhat.dilated.helper': True},
                   'UserName': 'root', 'RunAtLoad': True, 'KeepAlive': True}
        with (folder / 'com.codeswhat.dilated.helper.plist').open('wb') as file:
            plistlib.dump(correct, file)
        release.validate_retired_helper_bundle(app)
        executable = app / 'Contents/MacOS/dilated-helper'
        executable.parent.mkdir(parents=True)
        executable.write_text('fixture')
        executable.chmod(0o755)
        with self.assertRaisesRegex(RuntimeError, 'must not be bundled'):
            release.validate_retired_helper_bundle(app)

    def test_only_the_packaged_privacy_manifest_can_ship(self):
        app = self.root / 'Dilated.app'
        manifest = app / 'Contents/Resources/PrivacyInfo.xcprivacy'
        manifest.parent.mkdir(parents=True)
        source = (SCRIPT.parents[1] / 'packaging/PrivacyInfo.xcprivacy').read_bytes()
        with self.assertRaisesRegex(RuntimeError, 'missing or unreadable'):
            release.validate_privacy_manifest(app)
        tracking = plistlib.dumps(dict(plistlib.loads(source), NSPrivacyTracking=True))
        for data, message in [(b'not a plist', 'missing or unreadable'),
                              (b'<?xml version="1.0"?><plist><dict><key>', 'missing or unreadable'),
                              (tracking, 'no tracking'),
                              (source + b'\n', 'differs from')]:
            with self.subTest(data=data[:40]):
                manifest.write_bytes(data)
                with self.assertRaisesRegex(RuntimeError, message):
                    release.validate_privacy_manifest(app)
        manifest.write_bytes(source)
        release.validate_privacy_manifest(app)

    def test_dirty_tracked_or_untracked_source_cannot_ship(self):
        for name in ['source.txt', 'unreviewed.txt']:
            with self.subTest(name=name):
                path = self.root / name
                path.write_text('unreviewed change\n')
                with self.assertRaisesRegex(RuntimeError, 'clean'):
                    release.verify_source(self.root, '0.1.0-alpha.1')
                if name == 'source.txt':
                    self.git('restore', name)
                else:
                    path.unlink()

    def test_a_commit_after_the_tag_cannot_ship_under_that_version(self):
        (self.root / 'source.txt').write_text('later source\n')
        self.git('commit', '-qam', 'later fixture')
        with self.assertRaisesRegex(RuntimeError, 'tag'):
            release.verify_source(self.root, '0.1.0-alpha.1')

    def test_stable_version_without_prerelease_suffix_is_accepted(self):
        (self.root / 'packaging').mkdir()
        metadata = {'DilatedDisplayVersion': '0.1.0', 'CFBundleShortVersionString': '0.1.0', 'CFBundleVersion': '15'}
        with (self.root / 'packaging/Version.plist').open('wb') as file:
            plistlib.dump(metadata, file)
        self.assertEqual(release.release_metadata(self.root)['DilatedDisplayVersion'], '0.1.0')

    def test_invalid_or_inconsistent_bundle_metadata_is_rejected(self):
        (self.root / 'packaging').mkdir()
        metadata = {'DilatedDisplayVersion': '0.1.0-alpha.1', 'CFBundleShortVersionString': '0.1.0', 'CFBundleVersion': '1'}
        path = self.root / 'packaging/Version.plist'
        for key, value in [('CFBundleShortVersionString', '0.2.0'), ('CFBundleVersion', '0'), ('MASBundleVersion', '0'), ('MASBundleVersion', 18), ('DilatedDisplayVersion', '0.1.0-alpha.0')]:
            with self.subTest(key=key, value=value):
                with path.open('wb') as file:
                    plistlib.dump({**metadata, key: value}, file)
                with self.assertRaises(RuntimeError):
                    release.release_metadata(self.root)

    def test_the_existing_release_directory_is_never_reused(self):
        output = self.root / 'output'
        existing = output / '0.1.0-alpha.1'
        existing.mkdir(parents=True)
        marker = existing / 'keep.txt'
        marker.write_text('preserve this artifact')
        with self.assertRaises(FileExistsError):
            release.create_output(output, '0.1.0-alpha.1')
        self.assertEqual(marker.read_text(), 'preserve this artifact')


class NotaryAuthTests(unittest.TestCase):
    def setUp(self):
        self._temp = tempfile.TemporaryDirectory()
        self.addCleanup(self._temp.cleanup)
        self.directory = pathlib.Path(self._temp.name)

    def store(self, config, key_id=None):
        (self.directory / 'config.env').write_text(config)
        if key_id:
            (self.directory / 'private_keys').mkdir(exist_ok=True)
            (self.directory / 'private_keys' / f'AuthKey_{key_id}.p8').write_text('fake key')

    def test_api_key_is_the_default_when_the_key_file_exists(self):
        self.store('# comment\nexport ASC_KEY_ID=FAKEKEY123\nexport ASC_ISSUER_ID="fake-issuer-id"\n', 'FAKEKEY123')
        self.assertEqual(release.notary_auth(None, self.directory), [
            '--key', str(self.directory / 'private_keys/AuthKey_FAKEKEY123.p8'),
            '--key-id', 'FAKEKEY123', '--issuer', 'fake-issuer-id'])

    def test_keychain_profile_overrides_the_api_key(self):
        self.store('ASC_KEY_ID=FAKEKEY123\nASC_ISSUER_ID=fake-issuer-id\n', 'FAKEKEY123')
        self.assertEqual(release.notary_auth('some-profile', self.directory), ['--keychain-profile', 'some-profile'])

    def test_missing_key_file_or_config_is_rejected_without_a_profile(self):
        self.store('ASC_KEY_ID=FAKEKEY123\nASC_ISSUER_ID=fake-issuer-id\n')
        with self.assertRaises(RuntimeError):
            release.notary_auth(None, self.directory)
        with self.assertRaises(RuntimeError):
            release.notary_auth(None, self.directory / 'absent')

    def test_incomplete_config_is_rejected(self):
        self.store('ASC_KEY_ID=FAKEKEY123\n', 'FAKEKEY123')
        with self.assertRaises(RuntimeError):
            release.notary_auth(None, self.directory)


if __name__ == '__main__':
    unittest.main()
