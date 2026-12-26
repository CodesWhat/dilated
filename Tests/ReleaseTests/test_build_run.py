import os
import pathlib
import plistlib
import sys
import shutil
import subprocess
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[2]


class BuildRunTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix='dilated-build-run-')
        self.addCleanup(self.temp.cleanup)
        self.root = pathlib.Path(self.temp.name).resolve()
        (self.root / 'scripts').mkdir()
        shutil.copy(ROOT / 'scripts/build-app.sh', self.root / 'scripts/build-app.sh')
        shutil.copy(ROOT / 'scripts/build-lib.sh', self.root / 'scripts/build-lib.sh')
        self.bin = self.root / 'bin'
        self.bin.mkdir()
        self.calls = self.root / 'calls'
        self.env = dict(os.environ, PATH=f'{self.bin}:{os.environ["PATH"]}', CALLS=str(self.calls))
        self.env.pop('DILATED_STATE_DIR', None)
        self.stub('swift', 'echo swift >> "$CALLS"; exit 71')

    def stub(self, name, body):
        path = self.bin / name
        path.write_text('#!/bin/bash\n' + body + '\n')
        path.chmod(0o755)

    def run_script(self, *args, **env):
        return subprocess.run(['bash', str(self.root / 'scripts/build-app.sh'), *args],
                              env=dict(self.env, **env), capture_output=True, text=True, timeout=10)

    def test_each_shortcut_phrase_file_gets_its_own_processor_run(self):
        # The processor reads only the last --source-file, so a shared run would skip the rest.
        self.stub('xcrun', 'if [[ "$1" == xcstringstool ]]; then\n'
                  '  mkdir -p "$5/de.lproj" "$5/en.lproj"\n'
                  '  touch "$5/de.lproj/AppShortcuts.strings" "$5/en.lproj/AppShortcuts.strings"\n'
                  '  exit 0\n'
                  'fi\n'
                  'echo "$*" >> "$CALLS"\n'
                  '[[ "$3" != *"${BROKEN:-none}"* ]]')

        def add(**env):
            self.calls.unlink(missing_ok=True)
            script = 'set -euo pipefail; source scripts/build-lib.sh; dilated_add_shortcut_phrases app'
            return subprocess.run(['bash', '-c', script], cwd=self.root, env=dict(self.env, **env),
                                  capture_output=True, text=True, timeout=10)

        self.assertEqual(add().returncode, 0)
        calls = self.calls.read_text().splitlines()
        self.assertEqual([call.split()[2] for call in calls],
                         ['packaging/AppShortcuts.xcstrings', 'app/Contents/Resources/de.lproj/AppShortcuts.strings',
                          'app/Contents/Resources/en.lproj/AppShortcuts.strings'])
        self.assertTrue(all(call.count('--source-file') == 1 for call in calls), calls)
        for broken in ('xcstrings', 'de.lproj', 'en.lproj'):
            with self.subTest(broken=broken):
                self.assertNotEqual(add(BROKEN=broken).returncode, 0)

    def test_unknown_options_fail_before_building(self):
        result = self.run_script('debug', '--unknown')
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('Unknown option', result.stderr)
        self.assertFalse(self.calls.exists())

    def test_logs_requires_verify(self):
        result = self.run_script('debug', '--logs')
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('--logs requires --verify', result.stderr)
        self.assertFalse(self.calls.exists())

    def test_verify_refuses_custom_output_before_building(self):
        result = self.run_script('debug', '--verify', DILATED_BUILD_DIR='/Applications')
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('build/Dilated.app', result.stderr)
        self.assertFalse(self.calls.exists())

    def test_verify_prepares_only_the_running_dev_app_before_building(self):
        app = self.root / 'build/Dilated.app/Contents/MacOS'
        app.mkdir(parents=True)
        cli = app / 'dilated'
        cli.write_text('#!/bin/bash\necho prepare:$* >> "$CALLS"\n')
        cli.chmod(0o755)
        self.stub('ps', f'if [ ! -f "$CALLS" ]; then echo "123 {app}/DilatedApp"; fi')
        result = self.run_script('debug', '--verify')
        self.assertEqual(result.returncode, 71)
        self.assertEqual(self.calls.read_text().splitlines(), ['prepare:prepare-update', 'swift'])

    def test_failed_preparation_stops_before_building(self):
        app = self.root / 'build/Dilated.app/Contents/MacOS'
        app.mkdir(parents=True)
        cli = app / 'dilated'
        cli.write_text('#!/bin/bash\nexit 72\n')
        cli.chmod(0o755)
        self.stub('ps', f'echo "123 {app}/DilatedApp"')
        result = self.run_script('debug', '--verify')
        self.assertEqual(result.returncode, 72)
        self.assertFalse(self.calls.exists())

    def test_installed_app_blocks_verify_without_being_prepared(self):
        self.stub('ps', 'echo "123 /Applications/Dilated.app/Contents/MacOS/DilatedApp"')
        result = self.run_script('debug', '--verify')
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('another Dilated app', result.stderr)
        self.assertFalse(self.calls.exists())

    def successful_build_fixture(self):
        app = self.root / 'build/Dilated.app'
        (app / 'Contents').mkdir(parents=True)
        (app / 'Contents/Info.plist').write_bytes(plistlib.dumps({}))
        control = app / 'Contents/PlugIns/DilatedControls.appex/Contents'
        control.mkdir(parents=True)
        (control / 'Info.plist').write_bytes(plistlib.dumps({}))
        packaging = self.root / 'packaging'
        packaging.mkdir()
        shutil.copy(ROOT / 'packaging/Version.plist', packaging / 'Version.plist')
        (self.root / 'products/Dilated_DilatedUI.bundle').mkdir(parents=True)
        for name in ['cp', 'ditto', 'rm', 'codesign', 'plutil', 'xcrun']:
            self.stub(name, 'exit 0')
        self.stub('python3', f'if [[ "$1" == "-" || "$1" == "-c" ]]; then exec "{sys.executable}" "$@"; fi')
        self.stub('git', 'echo 1234567890')
        self.stub('pgrep', 'exit 1')
        self.stub('swift', f'if [[ "$*" == *--show-bin-path* ]]; then echo "{self.root}/products"; fi')
        self.stub('open', 'echo "open:$*" >> "$CALLS"; touch "$CALLS.running"')
        self.stub('ps', f'if [[ -f "$CALLS.running" ]]; then echo "456 {app}/Contents/MacOS/DilatedApp"; fi')
        self.stub('log', 'echo "log:$*" >> "$CALLS"')

    def test_verify_launches_the_built_app_and_reports_its_pid(self):
        self.successful_build_fixture()
        result = self.run_script('debug', '--verify')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('Running Dilated PID: 456', result.stdout)
        self.assertIn(f'open:-n {self.root}/build/Dilated.app', self.calls.read_text())
        self.assertNotIn('log:', self.calls.read_text())

    def test_verify_passes_the_isolated_state_directory_to_the_launched_app(self):
        self.successful_build_fixture()
        state = self.root / 'private state'
        self.stub('open', 'printf "%s\\n" "$@" > "$CALLS.args"; touch "$CALLS.running"')
        result = self.run_script('debug', '--verify', DILATED_STATE_DIR=str(state))
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(pathlib.Path(str(self.calls) + '.args').read_text().splitlines(),
                         ['-n', '--env', f'DILATED_STATE_DIR={state}',
                          str(self.root / 'build/Dilated.app')])

    def test_verify_resolves_relative_state_from_the_invoking_directory(self):
        self.successful_build_fixture()
        relative = 'private state/../shared state'
        self.stub('open', 'printf "%s\\n" "$@" > "$CALLS.args"; touch "$CALLS.running"')
        result = self.run_script('debug', '--verify', DILATED_STATE_DIR=relative)
        self.assertEqual(result.returncode, 0, result.stderr)
        expected = str((pathlib.Path.cwd() / relative).resolve())
        self.assertEqual(pathlib.Path(str(self.calls) + '.args').read_text().splitlines(),
                         ['-n', '--env', f'DILATED_STATE_DIR={expected}',
                          str(self.root / 'build/Dilated.app')])

    def test_running_app_preparation_uses_the_same_absolute_state(self):
        app = self.root / 'build/Dilated.app/Contents/MacOS'
        app.mkdir(parents=True)
        cli = app / 'dilated'
        cli.write_text('#!/bin/bash\necho "state:$DILATED_STATE_DIR" >> "$CALLS"\n')
        cli.chmod(0o755)
        self.stub('ps', f'if [ ! -f "$CALLS" ]; then echo "123 {app}/DilatedApp"; fi')
        result = self.run_script('debug', '--verify', DILATED_STATE_DIR='private state')
        self.assertEqual(result.returncode, 71, result.stderr)
        self.assertEqual(self.calls.read_text().splitlines(),
                         [f'state:{pathlib.Path.cwd() / "private state"}', 'swift'])

    def test_logs_streams_only_after_verified_launch_with_a_deadline(self):
        self.successful_build_fixture()
        result = self.run_script('debug', '--verify', '--logs')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('log:stream --predicate process == "DilatedApp" --timeout 5m', self.calls.read_text())

    def test_verify_rejects_a_build_folder_symlink_to_another_location(self):
        elsewhere = self.root / 'elsewhere'
        elsewhere.mkdir()
        (self.root / 'build').symlink_to(elsewhere, target_is_directory=True)
        result = self.run_script('debug', '--verify')
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse(self.calls.exists())

    def test_verify_accepts_relative_build_output(self):
        self.successful_build_fixture()
        result = self.run_script('debug', '--verify', DILATED_BUILD_DIR='build')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('Running Dilated PID: 456', result.stdout)
        self.assertIn(f'open:-n {self.root}/build/Dilated.app', self.calls.read_text())

    def test_relative_output_prepares_the_expected_running_dev_app(self):
        app = self.root / 'build/Dilated.app/Contents/MacOS'
        app.mkdir(parents=True)
        cli = app / 'dilated'
        cli.write_text('#!/bin/bash\necho prepare:$* >> "$CALLS"\n')
        cli.chmod(0o755)
        self.stub('ps', f'if [ ! -f "$CALLS" ]; then echo "123 {app}/DilatedApp"; fi')
        result = self.run_script('debug', '--verify', DILATED_BUILD_DIR='build')
        self.assertEqual(result.returncode, 71, result.stderr)
        self.assertEqual(self.calls.read_text().splitlines(), ['prepare:prepare-update', 'swift'])
