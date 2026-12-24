"""Release scripts unregister the app copies they made. lsregister itself is never run here."""
import contextlib
import importlib.util
import io
import json
import os
import pathlib
import plistlib
import subprocess
import tempfile
import unittest
from unittest import mock

SCRIPTS = pathlib.Path(__file__).resolve().parents[2] / 'scripts'


def load(name, filename):
    spec = importlib.util.spec_from_file_location(name, SCRIPTS / filename)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


helper = load('unregister_app_helper', 'unregister-app.py')
release = load('package_release_unregister', 'package-release.py')
setup = load('package_setup_unregister', 'package-setup.py')
stage = load('stage_release_unregister', 'stage-public-release.py')
dmg = load('build_dmg_unregister', 'build-dmg.py')


class Temporary(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory(prefix='dilated-unregister-test-')
        self.addCleanup(temp.cleanup)
        self.root = pathlib.Path(temp.name).resolve()

    def make_app(self, path):
        (path / 'Contents').mkdir(parents=True, exist_ok=True)
        (path / 'Contents/Info.plist').write_bytes(plistlib.dumps({}))
        return path


class HelperTests(Temporary):
    def unregister(self, app, **runner):
        runner.setdefault('return_value', mock.Mock(returncode=0))
        errors = io.StringIO()
        with mock.patch.object(helper.subprocess, 'run', **runner) as run, contextlib.redirect_stderr(errors):
            helper.unregister_app(app)
        return run, errors.getvalue()

    def test_only_the_exact_path_is_unregistered_with_a_short_timeout(self):
        app = self.make_app(self.root / 'Dilated.app')
        run, errors = self.unregister(app)
        run.assert_called_once_with([helper.LSREGISTER, '-u', str(app)], capture_output=True, timeout=10)
        self.assertEqual(errors, '')
        self.assertTrue(app.is_dir())

    def test_a_relative_path_is_made_absolute(self):
        app = self.make_app(self.root / 'Dilated.app')
        run, _ = self.unregister(os.path.relpath(app))
        self.assertEqual(run.call_args.args[0][2], str(app))

    def test_a_failing_missing_or_hung_tool_only_warns(self):
        app = self.make_app(self.root / 'Dilated.app')
        for runner in [{'return_value': mock.Mock(returncode=1)},
                       {'side_effect': FileNotFoundError('no lsregister')},
                       {'side_effect': subprocess.TimeoutExpired('lsregister', 10)}]:
            with self.subTest(runner=runner):
                _, errors = self.unregister(app, **runner)
                self.assertEqual(len(errors.splitlines()), 1)
                self.assertTrue(errors.startswith('warning: '))

    def test_missing_linked_non_app_and_applications_paths_are_left_alone(self):
        app = self.make_app(self.root / 'Dilated.app')
        link = self.root / 'Linked.app'
        link.symlink_to(app)
        (self.root / 'plain').mkdir()
        for path in [self.root / 'Missing.app', link, self.root / 'plain']:
            with self.subTest(path=path):
                run, _ = self.unregister(path)
                run.assert_not_called()
        with mock.patch.object(helper.os.path, 'isdir', return_value=True):
            run, _ = self.unregister('/Applications/Dilated.app')
        run.assert_not_called()


class DiskImageTests(Temporary):
    def verify(self, failure=None):
        events, mounts = [], []

        def run(args, **_):
            if args[:2] == ['hdiutil', 'attach']:
                mounts.append(pathlib.Path(args[-2]))
                self.make_app(mounts[0] / 'Dilated.app')
                (mounts[0] / 'Applications').symlink_to('/Applications')
            if args[:2] == ['hdiutil', 'detach']:
                events.append(('detach', pathlib.Path(args[2])))
            return ''

        with mock.patch.object(release, 'run', side_effect=run), \
                mock.patch.object(release, 'verify_app', side_effect=failure), \
                mock.patch.object(release, 'unregister_app', side_effect=lambda app: events.append(('unregister', app))):
            try:
                release.verify_disk_image(self.root / 'Dilated.dmg', self.root, 'dmg')
            finally:
                self.assertEqual(events, [('unregister', mounts[0] / 'Dilated.app'), ('detach', mounts[0])])

    def test_the_mounted_app_is_unregistered_before_detach(self):
        self.verify()

    def test_the_mounted_app_is_unregistered_after_a_failing_check(self):
        with self.assertRaisesRegex(RuntimeError, 'bad signature'):
            self.verify(RuntimeError('bad signature'))

    def test_dmg_build_unregisters_the_copy_on_its_own_image(self):
        app, mounted = self.root / 'Dilated.app', self.root / 'image'
        builder = mock.Mock()
        builder.build_dmg.side_effect = lambda *args, settings: settings['create_hook'](str(mounted), {})
        with mock.patch.object(dmg, 'ensure_dmgbuild', return_value=builder), \
                mock.patch.object(dmg.background, 'main'), \
                mock.patch.object(dmg, 'render_volume_icon', return_value='icon'), \
                mock.patch.object(dmg.package_release, 'unregister_app') as unregister:
            dmg.build_dmg(app, self.root / 'out.dmg')
        unregister.assert_called_once_with(mounted / 'Dilated.app')


class PackageReleaseTests(Temporary):
    METADATA = {'DilatedDisplayVersion': '1.2.3', 'CFBundleShortVersionString': '1.2.3', 'CFBundleVersion': '4'}

    def package(self, failing_label=None, failing_build=False):
        output = self.root / '1.2.3'
        extracted = []

        def build(root, directory, identity, **_):
            app = self.make_app(directory / 'Dilated.app')
            (app / 'Contents/Info.plist').write_bytes(
                plistlib.dumps({**self.METADATA, 'DilatedSourceRevision': 'a' * 40}))
            if failing_build:
                raise RuntimeError('build failed')

        def run(args, **_):
            if args[:3] == ['ditto', '-x', '-k']:
                extracted.append(pathlib.Path(args[-1]) / 'Dilated.app')
            return 'arm64\n'

        def verify(app, directory, label):
            if label == failing_label:
                raise RuntimeError('check failed')

        def disk_image(app, image, identity):
            image.write_bytes(b'image')
            return image

        signed = mock.Mock(stderr='Authority=Developer ID Application: x\nTeamIdentifier=3524374A2S\n')
        with mock.patch.multiple(
                release, notary_auth=mock.Mock(return_value=[]),
                release_metadata=mock.Mock(return_value=self.METADATA),
                verify_source=mock.Mock(return_value='a' * 40), build_app=build, run=run, verify_app=verify,
                validate_retired_helper_bundle=mock.DEFAULT, validate_privacy_manifest=mock.DEFAULT,
                notarize=mock.Mock(return_value=('id', {'status': 'Accepted'})),
                create_update_archive=lambda app, archive: archive.write_bytes(b'zip'),
                create_disk_image=disk_image, verify_disk_image=mock.DEFAULT, unregister_app=mock.DEFAULT) as mocks, \
                mock.patch.object(release.subprocess, 'run', return_value=signed), \
                mock.patch.object(release.sys, 'argv', ['script', '--output-dir', str(self.root)]), \
                contextlib.redirect_stdout(io.StringIO()):
            # The upload ZIP is normally written by ditto.
            original = pathlib.Path.unlink
            with mock.patch.object(release.Path, 'unlink', lambda path: original(path, missing_ok=True)):
                try:
                    release.main()
                finally:
                    unregistered = [call.args[0] for call in mocks['unregister_app'].call_args_list]
                    self.assertEqual(unregistered, [*extracted, output / 'Dilated.app'])
        self.assertTrue((output / 'Dilated.app').is_dir())

    def test_the_extracted_and_output_copies_are_unregistered(self):
        self.package()

    def test_copies_are_unregistered_after_a_failing_check_or_build(self):
        for arguments in [{'failing_label': 'extracted'}, {'failing_label': 'original'}, {'failing_build': True}]:
            with self.subTest(**arguments):
                self.root = self.root / next(iter(arguments)) / str(next(iter(arguments.values())))
                self.root.mkdir(parents=True)
                with self.assertRaisesRegex(RuntimeError, 'failed'):
                    self.package(**arguments)
                self.root = self.root.parents[1]


class PackageSetupTests(Temporary):
    def package(self, failing_label=None):
        app = self.root / '1.2.3' / f'{setup.APP_NAME}.app'
        extracted = []

        def run(args, **_):
            if args[:3] == ['ditto', '-c', '-k']:
                pathlib.Path(args[-1]).write_bytes(b'zip')
            if args[:3] == ['ditto', '-x', '-k']:
                extracted.append(pathlib.Path(args[-1]) / f'{setup.APP_NAME}.app')
            return 'arm64\n'

        def verify(checked, output, label):
            if label == failing_label:
                raise RuntimeError('check failed')

        metadata = PackageReleaseTests.METADATA
        with mock.patch.multiple(
                setup.release, notary_auth=mock.Mock(return_value=[]),
                release_metadata=mock.Mock(return_value=metadata), verify_source=mock.Mock(return_value='a' * 40),
                run=run, notarize=mock.Mock(return_value=('id', {'status': 'Accepted'})),
                unregister_app=mock.DEFAULT) as mocks, \
                mock.patch.multiple(
                    setup, build_executable=mock.Mock(return_value=(None, None)),
                    assemble_app=lambda path, *_: self.make_app(path), sign_app=mock.DEFAULT,
                    verify_app=verify, check_packaged_app=mock.DEFAULT), \
                mock.patch.object(setup.sys, 'argv', ['script', '--output-dir', str(self.root)]), \
                contextlib.redirect_stdout(io.StringIO()):
            try:
                setup.main()
            finally:
                unregistered = [call.args[0] for call in mocks['unregister_app'].call_args_list]
                self.assertEqual(unregistered, [*extracted, app])

    def test_the_extracted_and_output_copies_are_unregistered(self):
        self.package()

    def test_copies_are_unregistered_after_a_failing_check(self):
        with self.assertRaisesRegex(RuntimeError, 'failed'):
            self.package('extracted')


class StagePublicReleaseTests(Temporary):
    def run_stage(self, verify_failure=None):
        directory = self.root / 'release'
        # An existing public/ stops the run right after the extracted copy has been checked.
        (directory / 'public').mkdir(parents=True)
        info = {'CFBundleIdentifier': 'com.codeswhat.dilated', 'DilatedSourceRevision': 'a' * 40}
        app = self.make_app(directory / 'Dilated.app')
        (app / 'Contents/Info.plist').write_bytes(plistlib.dumps(info))
        tools = self.root / '.build/artifacts/sparkle/Sparkle/bin'
        tools.mkdir(parents=True)
        (tools / 'generate_appcast').write_text('')
        extracted = []

        def run(args, **_):
            if args[0] == 'ditto':
                extracted.append(pathlib.Path(args[-1]) / 'Dilated.app')
                self.make_app(extracted[0])
                (extracted[0] / 'Contents/Info.plist').write_bytes(plistlib.dumps(info))
            return 'key\n'

        manifest = {'version': '1.2.3', 'build': '4', 'sourceRevision': 'a' * 40,
                    'archive': 'a.zip', 'dmg': 'a.dmg'}
        with mock.patch.multiple(
                stage, ROOT=self.root, validate_archive=mock.Mock(return_value=json.loads(json.dumps(manifest))),
                load_acceptance=mock.DEFAULT, validate_acceptance=mock.DEFAULT,
                validate_build_monotonic=mock.DEFAULT, validate_update_policy=mock.DEFAULT,
                warn_if_history_missing=mock.DEFAULT), \
                mock.patch.multiple(
                    stage.release, run=run, verify_disk_image=mock.DEFAULT,
                    verify_app=mock.Mock(side_effect=verify_failure),
                    release_metadata=mock.Mock(return_value={'DilatedDisplayVersion': '1.2.3', 'CFBundleVersion': '4'}),
                    verify_source=mock.Mock(return_value='a' * 40), unregister_app=mock.DEFAULT) as mocks, \
                mock.patch.object(stage.sys, 'argv', ['script', str(directory), '--public-dir', str(self.root)]):
            try:
                stage.main()
            finally:
                mocks['unregister_app'].assert_called_once_with(extracted[0])

    def test_the_extracted_public_copy_is_unregistered_and_the_release_app_is_not(self):
        with self.assertRaises(FileExistsError):
            self.run_stage()

    def test_the_extracted_public_copy_is_unregistered_after_a_failing_check(self):
        with self.assertRaisesRegex(RuntimeError, 'bad copy'):
            self.run_stage(RuntimeError('bad copy'))


class MacAppStoreCheckTests(unittest.TestCase):
    def test_the_crash_check_unregisters_its_temporary_app_before_removing_it(self):
        script = (SCRIPTS / 'mas-crash-revert-check.sh').read_text()
        unregister = script.index('python3 -I "$repo/scripts/unregister-app.py" "$app"')
        self.assertLess(unregister, script.index('/bin/rm -rf "$build_dir"'))


if __name__ == '__main__':
    unittest.main()
