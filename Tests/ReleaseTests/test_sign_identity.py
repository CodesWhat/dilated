import argparse
import importlib.util
import pathlib
import unittest
from unittest import mock

SCRIPTS = pathlib.Path(__file__).resolve().parents[2] / 'scripts'


def load(name, filename):
    spec = importlib.util.spec_from_file_location(name, SCRIPTS / filename)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


release = load('package_release', 'package-release.py')
setup = load('package_setup', 'package-setup.py')
dmg = load('build_dmg', 'build-dmg.py')

OLD = 'EF0BB4EC54905E99B1311AFA5F9845E2F7D3E881'
NEW = 'F94F47D1E6B11FEC23F1DDFCE8542CD84D895128'
NAME = 'Developer ID Application: Scott Benson (3524374A2S)'


class Stop(Exception):
    pass


def parser_identity_default(module):
    seen = []

    def capture(parser, *args, **kwargs):
        seen.append(parser.get_default('identity'))
        raise Stop

    with mock.patch.object(argparse.ArgumentParser, 'parse_args', autospec=True, side_effect=capture):
        with mock.patch.object(module.sys, 'argv', ['script']):
            with unittest.TestCase().assertRaises(Stop):
                module.main()
    return seen[0]


def listing(*lines):
    return mock.Mock(stdout='\n'.join(lines) + '\n     %d valid identities found\n' % len(lines))


class SignIdentityTests(unittest.TestCase):
    def test_constant_is_the_new_certificate_hash(self):
        self.assertEqual(release.DEVELOPER_ID, NEW)

    def test_release_default_identity_is_the_constant(self):
        self.assertEqual(parser_identity_default(release), release.DEVELOPER_ID)

    def test_setup_default_identity_is_the_constant(self):
        self.assertEqual(parser_identity_default(setup), release.DEVELOPER_ID)

    def test_default_identity_prefers_the_constant_when_both_exist(self):
        output = listing(f'  1) {OLD} "{NAME}"',
                         '  2) 63A3B41F9744A89CEB7A9AF0FFFC5931AA5CFC7F "Apple Distribution: Scott Benson (3524374A2S)"',
                         f'  3) {NEW} "{NAME}"')
        with mock.patch.object(dmg.subprocess, 'run', return_value=output):
            self.assertEqual(dmg.default_identity(), NEW)

    def test_default_identity_returns_the_only_hash(self):
        with mock.patch.object(dmg.subprocess, 'run', return_value=listing(f'  1) {OLD} "{NAME}"')):
            self.assertEqual(dmg.default_identity(), OLD)

    def test_default_identity_is_none_without_developer_id(self):
        output = listing('  1) 63A3B41F9744A89CEB7A9AF0FFFC5931AA5CFC7F "Apple Distribution: Scott Benson (3524374A2S)"')
        with mock.patch.object(dmg.subprocess, 'run', return_value=output):
            self.assertIsNone(dmg.default_identity())


if __name__ == '__main__':
    unittest.main()
