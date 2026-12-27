import importlib.util
import json
import os
from pathlib import Path
import plistlib
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location('bundle_metadata', ROOT / 'scripts/bundle-metadata.py')
metadata = importlib.util.module_from_spec(spec)
spec.loader.exec_module(metadata)


class StampTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        (self.root / 'packaging').mkdir()
        self.write_version()
        self.app_info = self.root / 'Dilated.app/Contents/Info.plist'
        self.extension_info = self.root / 'Dilated.app/Contents/PlugIns/DilatedControls.appex/Contents/Info.plist'
        for path in (self.app_info, self.extension_info):
            path.parent.mkdir(parents=True)
            path.write_bytes(plistlib.dumps({'CFBundleIdentifier': 'x'}))
        cwd = os.getcwd()
        os.chdir(self.root)
        self.addCleanup(os.chdir, cwd)

    def write_version(self):
        data = {'DilatedDisplayVersion': '1.1.0', 'CFBundleShortVersionString': '1.1.0',
                'CFBundleVersion': '21'}
        (self.root / 'packaging/Version.plist').write_bytes(plistlib.dumps(data))

    def stamp(self):
        with mock.patch.object(metadata.subprocess, 'check_output', return_value='abc123\n'):
            metadata.stamp(self.app_info, True, None)
        return plistlib.loads(self.app_info.read_bytes()), plistlib.loads(self.extension_info.read_bytes())

    def test_stamp_puts_the_build_number_on_both_bundles(self):
        info, extension = self.stamp()
        self.assertEqual(info['CFBundleVersion'], '21')
        self.assertEqual(extension['CFBundleVersion'], '21')


class LocalizationTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.catalog = Path(temp.name) / 'Localizable.xcstrings'
        self.info = Path(temp.name) / 'Info.plist'
        self.info.write_bytes(plistlib.dumps({'CFBundleLocalizations': ['en']}, fmt=plistlib.FMT_BINARY))

    def declare(self, *languages):
        entries = {'Quit': {'localizations': {language: {} for language in languages}}, 'Stop': {}}
        self.catalog.write_text(json.dumps({'sourceLanguage': 'en', 'strings': entries}))
        metadata.main(['localizations', str(self.info), str(self.catalog)])
        return plistlib.loads(self.info.read_bytes())['CFBundleLocalizations']

    def test_the_plist_lists_the_languages_of_the_catalog(self):
        self.assertEqual(self.declare('pt-BR', 'en', 'de'), ['en', 'de', 'pt-BR'])

    def test_english_alone_leaves_the_file_untouched(self):
        before = self.info.read_bytes()
        self.assertEqual(self.declare('en'), ['en'])
        self.assertEqual(self.info.read_bytes(), before)


if __name__ == '__main__':
    unittest.main()
