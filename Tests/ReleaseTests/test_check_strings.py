import contextlib
import importlib.util
import io
import json
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]


def load(name, file):
    spec = importlib.util.spec_from_file_location(name, ROOT / 'scripts' / file)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


checker = load('check_strings', 'check-strings.py')
release = load('package_release_strings', 'package-release.py')

SOURCE = 'Sources/DilatedUI/View.swift'
TEXT = 'let title = Text("Keep awake")\n'


def entry(key, line=1, column=18, comment=''):
    return (key, comment, line, column)


class CheckStringsTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name).resolve()
        (self.root / 'packaging/controls').mkdir(parents=True)
        (self.root / 'Sources/Dilated').mkdir(parents=True)
        (self.root / 'Sources/DilatedUI').mkdir(parents=True)
        self.write(TEXT)
        self.keys = {SOURCE: {entry('Keep awake')}}

    def write(self, text, path=SOURCE):
        (self.root / path).write_text(text)

    def run_check(self, *arguments):
        output, errors = io.StringIO(), io.StringIO()
        with contextlib.redirect_stdout(output), contextlib.redirect_stderr(errors):
            status = checker.main(list(arguments), root=self.root, extractor=lambda root: self.keys)
        return status, output.getvalue() + errors.getvalue()

    def catalog(self):
        return json.loads((self.root / checker.CATALOG).read_text())

    def test_written_catalog_passes(self):
        self.assertEqual(self.run_check('--write')[0], 0)
        status, output = self.run_check()
        self.assertEqual(status, 0, output)
        self.assertIn('OK 1 keys', output)
        self.assertEqual(self.catalog()['strings']['Keep awake']['localizations']['en']['stringUnit'],
                         {'state': 'translated', 'value': 'Keep awake'})

    def test_unlisted_string_fails(self):
        self.run_check('--write')
        self.keys[SOURCE].add(entry('New text', line=2))
        status, output = self.run_check()
        self.assertEqual(status, 1)
        self.assertIn(f"{SOURCE}: 'New text' is not in", output)

    def test_stale_key_fails_and_write_removes_it(self):
        self.run_check('--write')
        self.keys = {SOURCE: set()}
        self.write('')
        status, output = self.run_check()
        self.assertEqual(status, 1)
        self.assertIn("no source uses 'Keep awake'", output)
        self.run_check('--write')
        self.assertEqual(self.catalog()['strings'], {})

    def test_bypass_fails_even_after_write(self):
        self.write(TEXT + 'alert.messageText = "Couldn\'t start"\n')
        status, output = self.run_check('--write')
        self.assertEqual(status, 1)
        self.assertIn(f'{SOURCE}:2: string literal skips localization', output)

    def test_a_planted_literal_in_either_core_module_fails(self):
        for module in ('DilatedCore', 'DilatedControl'):
            with self.subTest(module=module):
                planted = self.root / 'Sources' / module / 'Planted.swift'
                planted.parent.mkdir(parents=True, exist_ok=True)
                planted.write_text('throw InputError("Planted text")\n')
                status, output = self.run_check('--write')
                planted.unlink()
                self.assertEqual(status, 1)
                self.assertIn(f'Sources/{module}/Planted.swift:1: string literal skips localization', output)

    def test_hand_edited_value_is_out_of_date(self):
        self.run_check('--write')
        path = self.root / checker.CATALOG
        path.write_text(path.read_text().replace('"value" : "Keep awake"', '"value" : "Stay up"'))
        status, output = self.run_check()
        self.assertEqual(status, 1)
        self.assertIn('out of date', output)

    def test_write_keeps_other_languages_and_comments(self):
        self.run_check('--write')
        catalog = self.catalog()
        german = {'stringUnit': {'state': 'translated', 'value': 'Wach bleiben'}}
        catalog['strings']['Keep awake']['localizations']['de'] = german
        (self.root / checker.CATALOG).write_text(json.dumps(catalog))
        self.keys = {SOURCE: {entry('Keep awake', comment='Menu item')}}
        self.run_check('--write')
        written = self.catalog()['strings']['Keep awake']
        self.assertEqual(written['localizations']['de'], german)
        self.assertEqual(written['comment'], 'Menu item')

    def test_extraction_failure_is_reported(self):
        def fail(root):
            raise RuntimeError('swiftc failed')

        errors = io.StringIO()
        with contextlib.redirect_stderr(errors):
            self.assertEqual(checker.main([], root=self.root, extractor=fail), 1)
        self.assertIn('swiftc failed', errors.getvalue())

    def test_arguments_are_numbered_only_when_there_are_two(self):
        self.assertEqual(checker.positional('%lld%% left'), '%lld%% left')
        self.assertEqual(checker.positional('%@ and %lld%%'), '%1$@ and %2$lld%%')

    def test_repository_catalog_is_consistent(self):
        catalog = json.loads((ROOT / checker.CATALOG).read_text())
        for key, value in catalog['strings'].items():
            self.assertEqual(value['localizations']['en']['stringUnit']['value'], checker.positional(key))


class BypassTests(unittest.TestCase):
    def lines(self, text):
        return [line for line, _ in checker.bypasses(text)]

    def test_watched_calls_and_properties(self):
        for call in ['NSMenuItem(title: "Quit", action: nil)', 'NSMenu(title: "Edit")',
                     'alert.addButton(withTitle: "Cancel")', 'alert.informativeText = "Read this"',
                     'panel.prompt = "Choose"', 'panel.message = "Pick one"', 'content.body = "Done now"',
                     'model.message = "Saved"', 'window.title = "Settings"',
                     'image.accessibilityDescription = "Eyes"', 'view.setAccessibilityLabel("Eyes")',
                     'throw InputError("Try again")', 'NSButton(title: "Go", target: nil, action: nil)',
                     '[NSLocalizedDescriptionKey: "Broken"]']:
            with self.subTest(call=call):
                self.assertEqual(self.lines(call), [1])

    def test_app_helpers_that_take_plain_strings(self):
        for call in ['menu.addItem(action("Quit", key: "q") {})', 'AwakeMenu.action("Quit") {}',
                     'menu.addItem(information("Paused"))', 'DriveAliveError("Read only")',
                     'TriggerConfigurationError("Too many")', 'HistoryError("Gone")',
                     'throw HelperClientError.rejected("No reply")', 'WatchdogSpawnError(detail: "No copy")',
                     'command.scriptErrorString = "Unsupported"', 'scriptErrorString = "Unsupported"',
                     'reply(ok: false, message: "Stopped", code: nil)', 'presetIssue = "Too long"',
                     'lastError = "Failed"', 'errorMessage = "Failed"',
                     '.init(kind: .ended, title: "Ended")',
                     '.init(kind: .ended, title: String(localized: "Ended"), body: "Gone")']:
            with self.subTest(call=call):
                self.assertEqual(self.lines(call), [1])
        self.assertEqual(self.lines('.init(\n  kind: .ended, title: String(localized: "Ended"),\n  body: "Gone")'), [3])
        for call in ['button.action(for: "id")', 'let transaction = action', 'Alert(message: { Text(value) })',
                     'reply(message: String(localized: "Stopped"), code: "unavailable")',
                     'if presetIssue == "Too long" {}']:
            with self.subTest(call=call):
                self.assertEqual(self.lines(call), [])

    def test_core_module_calls(self):
        for call in ['StoreError("Gone")', 'AgentRenewerSpawnError(detail: "No copy")',
                     'socketError("Open lock")', 'reply(false, code: "busy", text: "Busy")',
                     'AppConnectionUnavailable(text: "Start the app")', 'return .failed("Timed out")',
                     'statuses[rule.id] = "Off"', 'attention = "Stopped"']:
            with self.subTest(call=call):
                self.assertEqual(self.lines(call), [1])
        for call in ['InputError.commandLine("Use dilated --help.")', 'func socketError(_ operation: String) {}',
                     'SettingsNote(text: "x")', 'socketError(String(localized: "Open lock"))',
                     'return .failed(message)']:
            with self.subTest(call=call):
                self.assertEqual(self.lines(call), [])

    def test_computed_text_bodies(self):
        for name in ['title', 'armedTitle', 'cancelTitle', 'cancelledMessage', 'armFailure', 'failure',
                     'confirmation', 'validationMessage']:
            with self.subTest(name=name):
                self.assertEqual(self.lines(f'public var {name}: String {{\n  "Text"\n}}\n'), [2])
        self.assertEqual(self.lines('var validationMessage: String? {\n  return "Text"\n}\n'), [2])
        self.assertEqual(self.lines('var title: String = makeTitle()\nlet other = f { "id" }\n'), [])

    def test_a_comment_on_its_own_line_allows_the_next_line_only(self):
        self.assertEqual(self.lines('  // not localized: saved\n  model.message = "Saved"\n'), [])
        self.assertEqual(self.lines('// not localized: saved\nmodel.message = "A"\nmodel.message = "B"\n'), [3])
        self.assertEqual(self.lines('f() // not localized: saved\nmodel.message = "A"\n'), [2])

    def test_literals_anywhere_in_the_value_expression(self):
        self.assertEqual(self.lines('model.message = ok ? nil : "Failed"'), [1])
        self.assertEqual(self.lines('panel.message = folder\n  ? "A folder"\n  : "A file"\n'), [2, 3])
        self.assertEqual(self.lines('alert.informativeText =\n  "First "\n  + "second"\nlet x = "id"\n'), [2, 3])
        self.assertEqual(self.lines('InputError("\\(name ?? "nobody") left")'), [1, 1])
        self.assertEqual(self.lines('InputError(flag ? String(localized: "A \\(x ?? "none")") : "B")'), [1, 1])

    def test_error_description_bodies(self):
        text = ('var errorDescription: String? {\n  switch self {\n  case .a: "Gone"\n'
                '  case .b: String(localized: "Kept")\n  }\n}\nlet other = "id"\n')
        self.assertEqual(self.lines(text), [3])

    def test_localized_verbatim_wordless_allowed_and_commented_text_passes(self):
        for text in ['model.message = String(localized: "Saved")',
                     'model.message = String(\n  localized: "Saved \\(count)")',
                     'window.title = verbatim: "Dilated"', 'model.message = "\\(count) · \\(total)\\n"',
                     'model.message = error.localizedDescription', 'let title = "identifier"',
                     'window.title = "Dilated" // not localized: brand name',
                     '// model.message = "old"', '/* model.message = "old" /* nested */ */',
                     'if model.message == "Saved" {}', 'log("panel.prompt = \\"x\\"")']:
            with self.subTest(text=text):
                self.assertEqual(self.lines(text), [])

    def test_a_comment_without_a_reason_allows_nothing(self):
        self.assertEqual(self.lines('model.message = "Saved" // not localized:\n'), [1])

    def test_raw_and_multiline_literals(self):
        self.assertEqual(self.lines('model.message = #"A "quoted" word"#'), [1])
        self.assertEqual(self.lines('model.message = """\n  Two\n  lines\n  """\n'), [1])


class MissedExtractionTests(unittest.TestCase):
    def test_second_branch_of_a_ternary(self):
        text = 'row(detail: on ? "First" : "Second")\n'
        self.assertEqual(checker.missed(text, {(1, 18)}), [1])
        self.assertEqual(checker.missed(text, {(1, 18), (1, 28)}), [])
        self.assertEqual(checker.missed(text, set()), [])

    def test_nested_ternary_and_switch(self):
        self.assertEqual(checker.missed('f(a ? "One" : b ? "Two" : "Three")\n', {(1, 7)}), [1, 1])
        text = 'switch x {\ncase .a: "One"\ndefault: "Two"\n}\n'
        self.assertEqual(checker.missed(text, {(2, 10)}), [3])
        self.assertEqual(checker.missed(text, set()), [])

    def test_every_literal_given_to_string_localized(self):
        self.assertEqual(checker.missed('String(localized: on ? "One" : "Two")\n', set()), [1, 1])
        self.assertEqual(checker.missed('String(localized: "One", comment: "Where")\n', {(1, 19)}), [])

    def test_allow_comment(self):
        text = 'row(on ? "First" : "second") // not localized: identifier\n'
        self.assertEqual(checker.missed(text, {(1, 10)}), [])


@unittest.skipUnless(sys.platform == 'darwin' and shutil.which('xcrun'), 'needs the Swift toolchain')
class ToolchainTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name).resolve()

    def test_compiler_keys_and_locations(self):
        source = self.root / 'View.swift'
        source.write_text('import SwiftUI\n'
                          'func views(_ count: Int, _ name: String) {\n'
                          '  _ = Text("Count \\(count) of \\(name)")\n'
                          '  _ = Text(verbatim: "Not a key")\n'
                          '  _ = String(localized: "Plain")\n'
                          '}\n')
        out = self.root / 'out'
        out.mkdir()
        checker.compile_module('Probe', [source], ['-parse-as-library'], out, True)
        keys = {}
        checker.read_stringsdata(out, self.root, keys)
        self.assertEqual(keys, {'View.swift': {('Count %lld of %@', '', 3, 12), ('Plain', '', 5, 25)}})

    def test_built_bundle_needs_the_compiled_catalog(self):
        app = self.root / 'Dilated.app'
        (app / 'Contents/Resources').mkdir(parents=True)
        info = plistlib.loads((ROOT / 'packaging/Info.plist').read_bytes())
        (app / 'Contents/Info.plist').write_bytes(plistlib.dumps(info))
        with self.assertRaisesRegex(RuntimeError, 'string catalog'):
            release.validate_string_catalog(app)
        subprocess.run(['bash', '-c', 'source scripts/build-lib.sh; dilated_add_string_catalog "$1"', 'bash',
                        str(app)], cwd=ROOT, check=True, capture_output=True, timeout=120)
        release.validate_string_catalog(app)
        table = plistlib.loads((app / 'Contents/Resources/en.lproj/Localizable.strings').read_bytes())
        self.assertEqual(len(table), len(json.loads((ROOT / checker.CATALOG).read_text())['strings']))


class BundleCatalogTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.app = Path(self.tmp.name) / 'Dilated.app'
        (self.app / 'Contents/Resources/en.lproj').mkdir(parents=True)
        self.strings = self.app / 'Contents/Resources/en.lproj/Localizable.strings'
        self.strings.write_bytes(plistlib.dumps({'Plain': 'Plain'}))
        self.info({'CFBundleLocalizations': ['en']})

    def info(self, value):
        (self.app / 'Contents/Info.plist').write_bytes(plistlib.dumps(value))

    def test_complete_bundle_passes(self):
        release.validate_string_catalog(self.app)

    def test_missing_or_empty_table_and_undeclared_english_fail(self):
        for mutate in [lambda: self.strings.unlink(), lambda: self.strings.write_bytes(plistlib.dumps({})),
                       lambda: self.info({})]:
            self.setUp()
            mutate()
            with self.assertRaisesRegex(RuntimeError, 'string catalog'):
                release.validate_string_catalog(self.app)

    def test_check_automation_runs_the_catalog_check(self):
        self.strings.unlink()
        with mock.patch.object(release, 'validate_automation_bundle'), \
                mock.patch.object(sys, 'argv', ['package-release.py', '--check-automation', str(self.app)]):
            with self.assertRaisesRegex(RuntimeError, 'string catalog'):
                release.main()

    def test_both_shipping_plists_declare_english(self):
        for name in ['packaging/Info.plist', 'packaging/mas/Info-MAS.plist']:
            self.assertEqual(plistlib.loads((ROOT / name).read_bytes())['CFBundleLocalizations'], ['en'])


if __name__ == '__main__':
    unittest.main()
