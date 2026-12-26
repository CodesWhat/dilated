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


INTENTS = 'Sources/Dilated/Intents.swift'
INTENT_TEXT = (
    'import AppIntents\n'
    'struct Extend {\n'
    '  static var parameterSummary: some ParameterSummary { Summary("Extend \\(\\.$hold) by \\(\\.$minutes) min") }\n'
    '  static var startSummary: some ParameterSummary {\n'
    '    Summary("Keep the Mac awake") { \\.$minutes }\n'
    '  }\n'
    '}\n'
    'let shortcut = AppShortcut(\n'
    '  intent: Extend(), phrases: [\n'
    '    "Extend with \\(.applicationName)",  // a comment\n'
    '    "Get my \\(.applicationName) status",\n'
    '  ])\n'
)
SUMMARY_KEY = 'Extend ${hold} by ${minutes} min'
PHRASE_KEY = 'Extend with ${applicationName}'


def unit(value, state='translated'):
    return {'stringUnit': {'state': state, 'value': value}}


def plural(**cases):
    return {'variations': {'plural': {name: unit(value) for name, value in cases.items()}}}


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

    def shortcuts(self):
        return json.loads((self.root / checker.SHORTCUTS).read_text())

    def save(self, name, catalog):
        (self.root / name).write_text(checker.serialize(catalog))

    def test_write_adds_summaries_and_phrases_to_their_catalogs(self):
        self.write(INTENT_TEXT, INTENTS)
        status, output = self.run_check('--write')
        self.assertEqual(status, 0, output)
        self.assertEqual(sorted(self.catalog()['strings']), [SUMMARY_KEY, 'Keep awake', 'Keep the Mac awake'])
        self.assertEqual(sorted(self.shortcuts()['strings']),
                         [PHRASE_KEY, 'Get my ${applicationName} status'])
        self.assertEqual(self.shortcuts()['strings'][PHRASE_KEY]['localizations']['en'], unit(PHRASE_KEY))
        status, output = self.run_check()
        self.assertEqual(status, 0, output)

    def test_missing_summary_fails(self):
        self.run_check('--write')
        self.write(INTENT_TEXT, INTENTS)
        status, output = self.run_check()
        self.assertEqual(status, 1)
        self.assertIn(f"{INTENTS}: {SUMMARY_KEY!r} is not in {checker.CATALOG}", output)
        self.assertIn(f"{INTENTS}: {PHRASE_KEY!r} is not in {checker.SHORTCUTS}", output)

    def test_stale_phrase_fails_and_write_removes_it(self):
        self.write(INTENT_TEXT, INTENTS)
        self.run_check('--write')
        self.write(INTENT_TEXT.replace('"Extend with \\(.applicationName)",', ''), INTENTS)
        status, output = self.run_check()
        self.assertEqual(status, 1)
        self.assertIn(f'{checker.SHORTCUTS}: no source uses {PHRASE_KEY!r}', output)
        self.assertEqual(self.run_check('--write')[0], 0)
        self.assertNotIn(PHRASE_KEY, self.shortcuts()['strings'])

    def test_unconvertible_text_is_an_error_and_write_leaves_the_catalogs(self):
        self.write(INTENT_TEXT, INTENTS)
        self.run_check('--write')
        before = (self.root / checker.SHORTCUTS).read_text()
        for old, new in [('\\(.applicationName)",  //', '\\(name)",  //'),
                         ('Summary("Keep the Mac awake")', 'Summary("Keep \\(mac) awake")'),
                         ('Summary("Keep the Mac awake")', 'Summary(title)'),
                         ('Summary("Keep the Mac awake")', 'Summary("Keep", table: "Other")'),
                         ('"Get my \\(.applicationName) status",', 'otherPhrase,')]:
            with self.subTest(new=new):
                self.assertIn(old, INTENT_TEXT)
                self.write(INTENT_TEXT.replace(old, new), INTENTS)
                status, output = self.run_check('--write')
                self.assertEqual(status, 1)
                self.assertRegex(output, f'{INTENTS}:\\d+: can\'t turn this summary or phrase')
                self.assertEqual((self.root / checker.SHORTCUTS).read_text(), before)

    def test_only_files_that_import_app_intents_are_read(self):
        self.assertEqual(checker.intent_strings('let phrases: [String] = words\nSummary(total)\n'), ([], [], []))

    def test_app_intents_import_is_read_however_it_is_written(self):
        body = 'struct Extend { static var s: some ParameterSummary { Summary("Extend") } }\n'
        for line in ('import  AppIntents', '\timport\tAppIntents', '@preconcurrency import AppIntents',
                     '@preconcurrency\nimport AppIntents', '@_spi(Private)  public   import AppIntents',
                     'import struct AppIntents.IntentDescription'):
            with self.subTest(line=line):
                self.assertEqual(checker.intent_strings(f'{line}\n{body}')[0], ['Extend'])
        for line in ('// @preconcurrency import AppIntents', 'import AppIntentsTesting'):
            with self.subTest(line=line):
                self.assertEqual(checker.intent_strings(f'{line}\n{body}')[0], [])

    def test_positional_leaves_names_alone(self):
        self.assertEqual(checker.positional(SUMMARY_KEY), SUMMARY_KEY)

    def test_the_repository_intents_are_in_the_catalogs(self):
        summaries, phrases, failed = checker.intent_strings(
            (ROOT / 'Sources/Dilated/AwakeIntents.swift').read_text())
        self.assertEqual(failed, [])
        self.assertEqual(len(summaries), 3)
        self.assertEqual(len(phrases), 5)
        for name, keys in ((checker.CATALOG, summaries), (checker.SHORTCUTS, phrases)):
            strings = json.loads((ROOT / name).read_text())['strings']
            for key in keys:
                self.assertEqual(strings[key]['localizations']['en']['stringUnit']['value'], key)


class LanguageTests(unittest.TestCase):
    def check(self, key, localization):
        return checker.translation_problem(key, localization)

    def catalogs(self, strings, shortcuts=None):
        def catalog(entries):
            return {'strings': {key: {'localizations': {'en': unit(key), **languages}}
                                for key, languages in entries.items()}}
        return {checker.CATALOG: catalog(strings), checker.SHORTCUTS: catalog(shortcuts or {})}

    def test_complete_language_passes_and_english_alone_needs_nothing(self):
        self.assertEqual(checker.language_problems(self.catalogs({'Quit': {}}, {PHRASE_KEY: {}})), [])
        self.assertEqual(checker.language_problems(self.catalogs(
            {'Quit': {'de': unit('Beenden')}},
            {PHRASE_KEY: {'de': unit('Verlängern mit ${applicationName}')}})), [])

    def test_incomplete_language_is_reported_per_key(self):
        problems = checker.language_problems(self.catalogs(
            {'Quit': {'de': unit('Beenden')}, 'Stop': {}, 'Start': {'de': unit('Start', 'needs_review')}},
            {PHRASE_KEY: {}}))
        self.assertIn(f"{checker.CATALOG}: de: 'Stop' is not translated", problems)
        self.assertIn(f"{checker.CATALOG}: de: 'Start' is not translated", problems)
        self.assertIn(f'{checker.SHORTCUTS}: de: {PHRASE_KEY!r} is not translated', problems)
        self.assertIn(f'{checker.SHORTCUTS}: de: another catalog has this language and this one does not',
                      problems)
        self.assertEqual(len(problems), 4, problems)

    def test_catalogs_need_the_same_languages(self):
        problems = checker.language_problems(self.catalogs(
            {'Quit': {'de': unit('Beenden')}},
            {PHRASE_KEY: {'fr': unit(PHRASE_KEY)}}))
        self.assertIn(f'{checker.CATALOG}: fr: another catalog has this language and this one does not', problems)
        self.assertIn(f'{checker.SHORTCUTS}: de: another catalog has this language and this one does not', problems)

    def test_wrong_specifier_fails(self):
        for key, value in [('%@ left', '%lld übrig'), ('%@ left', 'übrig'), ('Quit', 'Beenden %@'),
                           ('%@ of %lld', '%lld von %@'), ('%@ of %lld', '%1$@ von %1$@')]:
            with self.subTest(key=key, value=value):
                self.assertIn('format specifiers', self.check(key, unit(value)))

    def test_swapped_positional_arguments_and_literal_percents_pass(self):
        for key, value in [('%@ of %lld', '%2$lld von %1$@'), ('%@ left', '%1$@ übrig'),
                           ('%lld%% left', '%lld %% übrig'), ('At least 10%, always.', 'Mindestens 10 % immer.')]:
            with self.subTest(key=key, value=value):
                self.assertIsNone(self.check(key, unit(value)))

    def test_missing_application_name_fails(self):
        for value in ['Verlängern', 'Verlängern mit ${applicationname}', 'Mit ${applicationName} ${hold}']:
            with self.subTest(value=value):
                self.assertIn('${...} names', self.check(PHRASE_KEY, unit(value)))
        values = {'stringSet': {'state': 'translated', 'values': ['A ${applicationName}', 'B']}}
        self.assertIn('${...} names', self.check(PHRASE_KEY, values))

    def test_every_plural_and_device_leaf_is_checked(self):
        self.assertIsNone(self.check('%lld files', plural(one='%lld Datei', other='%lld Dateien')))
        self.assertIn('format specifiers', self.check('%lld files', plural(one='Datei', other='%lld Dateien')))
        nested = {'variations': {'device': {'mac': plural(one='%lld Datei', other='%lld Dateien'),
                                            'other': unit('%lld Dateien', 'new')}}}
        self.assertEqual(self.check('%lld files', nested), 'is not translated')
        self.assertEqual(self.check('%lld files', {'variations': {}}), 'is not translated')

    def test_an_empty_leaf_is_not_translated(self):
        def device(leaf):
            return {'variations': {'device': {'mac': leaf, 'other': unit('Beenden')}}}

        for value in ('', ' \n\t'):
            for localization in (unit(value), device(unit(value)), device(plural(one=value, other='Beenden')),
                                 {'stringSet': {'state': 'translated', 'values': ['Beenden', value]}}):
                with self.subTest(localization=localization):
                    self.assertEqual(self.check('Quit', localization), 'is not translated')
        for leaf in ({}, {'stringSet': {'state': 'translated', 'values': []}}):
            with self.subTest(leaf=leaf):
                self.assertEqual(self.check('Quit', device(leaf)), 'is not translated')
        substituted = {**unit('%#@files@'),
                       'substitutions': {'files': {'argNum': 1, 'formatSpecifier': 'lld',
                                                   **plural(one=' ', other='%arg Dateien')}}}
        self.assertEqual(self.check('%lld files', substituted), 'is not translated')

    def test_substitutions_stand_for_their_argument(self):
        def localization(one):
            return {**unit('%1$@ hat %#@files@'),
                    'substitutions': {'files': {'argNum': 2, 'formatSpecifier': 'lld',
                                                **plural(one=one, other='%arg Dateien')}}}

        self.assertIsNone(self.check('%@ has %lld files', localization('%arg Datei')))
        self.assertIn('format specifiers', self.check('%@ has %lld files', localization('eine Datei')))

    def test_the_check_reports_an_incomplete_language(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary).resolve()
            (root / 'packaging/controls').mkdir(parents=True)
            catalog = self.catalogs({'Keep awake': {}, 'Quit': {'de': unit('Beenden')}})[checker.CATALOG]
            (root / checker.CATALOG).write_text(json.dumps(catalog))
            keys = {SOURCE: {entry('Keep awake'), entry('Quit', line=2)}}
            for write in (False, True):
                problems = checker.run(root, keys, write=write)
                self.assertIn(f"{checker.CATALOG}: de: 'Keep awake' is not translated", problems)


PROMPT = 'NSLocationUsageDescription'
PROMPT_TEXT = 'Dilated needs Location access.'


class UsageCatalogTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name).resolve()
        (self.root / 'packaging').mkdir()
        self.plists({PROMPT: PROMPT_TEXT})

    def plists(self, prompts):
        (self.root / checker.INFO_PLIST).write_bytes(plistlib.dumps({'CFBundleName': 'Dilated', **prompts}))

    def problems(self, write=False):
        return checker.run(self.root, {}, write=write)

    def catalog(self):
        return json.loads((self.root / checker.USAGE).read_text())

    def save(self, catalog):
        (self.root / checker.USAGE).write_text(checker.serialize(catalog))

    def translate(self, language, value, state='translated'):
        catalog = self.catalog()
        localizations = catalog['strings'][PROMPT]['localizations']
        localizations[language] = unit(value, state)
        # The check wants languages in the order --write leaves them.
        catalog['strings'][PROMPT]['localizations'] = dict(sorted(localizations.items()))
        self.save(catalog)

    def test_write_takes_the_prompts_from_the_plist(self):
        self.assertEqual(self.problems(write=True), [])
        self.assertEqual(self.catalog()['strings'], {PROMPT: {'localizations': {'en': unit(PROMPT_TEXT)}}})
        self.assertEqual(self.catalog()['sourceLanguage'], 'en')
        self.assertEqual(self.problems(), [])

    def test_missing_catalog_or_key_fails(self):
        self.assertIn(f'{checker.INFO_PLIST}: {PROMPT!r} is not in {checker.USAGE}', self.problems())
        self.problems(write=True)
        self.plists({PROMPT: PROMPT_TEXT, 'NSCameraUsageDescription': 'Camera.'})
        self.assertEqual(self.problems(),
                         [f"{checker.INFO_PLIST}: 'NSCameraUsageDescription' is not in {checker.USAGE}"])

    def test_extra_key_fails_and_write_removes_it(self):
        self.problems(write=True)
        catalog = self.catalog()
        catalog['strings']['NSCameraUsageDescription'] = {'localizations': {'en': unit('Camera.')}}
        self.save(catalog)
        self.assertEqual(self.problems(),
                         [f"{checker.USAGE}: {checker.INFO_PLIST} does not declare 'NSCameraUsageDescription'"])
        self.problems(write=True)
        self.assertEqual(list(self.catalog()['strings']), [PROMPT])

    def test_drift_between_plist_and_catalog_fails_until_written(self):
        self.problems(write=True)
        self.translate('de', 'Ortung.')
        self.plists({PROMPT: 'New text.'})
        self.assertIn(f'{checker.USAGE}: the English for {PROMPT!r} differs from {checker.INFO_PLIST}',
                      self.problems())
        # A translation of the old English needs another look.
        stale = [f'{checker.USAGE}: de: {PROMPT!r} is not translated']
        self.assertEqual(self.problems(write=True), stale)
        self.assertEqual(self.catalog()['strings'][PROMPT]['localizations'],
                         {'de': unit('Ortung.', 'needs_review'), 'en': unit('New text.')})
        self.assertEqual(self.problems(write=True), stale)

    def test_new_english_marks_nested_translations_for_review(self):
        def german(state):
            cases = {'plural': {'one': unit('Ort.', state), 'other': unit('Orte.', state)}}
            return {'variations': {'device': {'mac': {'variations': cases}, 'other': unit('Ortung.', state)}}}

        self.problems(write=True)
        catalog = self.catalog()
        catalog['strings'][PROMPT]['localizations']['de'] = german('translated')
        self.save(catalog)
        self.assertEqual(self.problems(write=True), [])
        self.plists({PROMPT: 'New text.'})
        self.assertEqual(self.problems(write=True), [f'{checker.USAGE}: de: {PROMPT!r} is not translated'])
        self.assertEqual(self.catalog()['strings'][PROMPT]['localizations']['de'], german('needs_review'))

    def test_hand_edited_english_state_is_out_of_date(self):
        self.problems(write=True)
        self.translate('en', PROMPT_TEXT, 'needs_review')
        self.assertEqual(self.problems(), [f'{checker.USAGE}: content is out of date'])

    def test_a_language_is_compared_with_the_english_value(self):
        self.problems(write=True)
        self.translate('de', 'Ortung.')
        self.assertEqual(self.problems(), [])
        self.translate('de', 'Ortung %@.')
        self.assertEqual(self.problems(),
                         [f"{checker.USAGE}: de: {PROMPT!r} doesn't use the same format specifiers as the English"])

    def test_an_incomplete_language_fails(self):
        self.problems(write=True)
        self.translate('de', 'Ortung.', 'needs_review')
        self.assertEqual(self.problems(), [f'{checker.USAGE}: de: {PROMPT!r} is not translated'])

    def test_all_three_catalogs_need_the_same_languages(self):
        self.problems(write=True)
        catalogs = {checker.CATALOG: {'strings': {'Quit': {'localizations': {'de': unit('Beenden')}}}},
                    checker.SHORTCUTS: {'strings': {PHRASE_KEY: {'localizations': {'de': unit(PHRASE_KEY)}}}},
                    checker.USAGE: self.catalog()}
        self.assertEqual(checker.language_problems(catalogs), [
            f'{checker.USAGE}: de: another catalog has this language and this one does not',
            f'{checker.USAGE}: de: {PROMPT!r} is not translated'])

    def test_the_repository_prompts_are_in_the_catalog(self):
        prompts = checker.usage_descriptions(ROOT / checker.INFO_PLIST)
        self.assertEqual(sorted(prompts), ['NSBluetoothAlwaysUsageDescription',
                                           'NSCalendarsFullAccessUsageDescription', PROMPT])
        self.assertEqual(checker.check_usage_catalog(ROOT, write=False)[1], [])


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
        def build(step):
            subprocess.run(['bash', '-c', f'source scripts/build-lib.sh; {step} "$1"', 'bash', str(app)], cwd=ROOT,
                           check=True, capture_output=True, timeout=120)

        build('dilated_add_string_catalog')
        with self.assertRaisesRegex(RuntimeError, 'no InfoPlist table for de'):
            release.validate_string_catalog(app)
        build('dilated_add_usage_descriptions')
        release.validate_string_catalog(app)
        prompts = plistlib.loads((app / 'Contents/Resources/en.lproj/InfoPlist.strings').read_bytes())
        self.assertEqual(prompts, checker.usage_descriptions(ROOT / checker.INFO_PLIST))
        table = plistlib.loads((app / 'Contents/Resources/en.lproj/Localizable.strings').read_bytes())
        self.assertEqual(len(table), len(json.loads((ROOT / checker.CATALOG).read_text())['strings']))
        # The build declares the catalog's languages and changes nothing else.
        self.assertEqual(plistlib.loads((app / 'Contents/Info.plist').read_bytes()),
                         {**info, 'CFBundleLocalizations': ['en', 'de']})
        german = plistlib.loads((app / 'Contents/Resources/de.lproj/Localizable.strings').read_bytes())
        self.assertEqual(set(german), set(table))
        self.assertEqual(german['Quit Dilated'], 'Dilated beenden')
        german_prompts = plistlib.loads((app / 'Contents/Resources/de.lproj/InfoPlist.strings').read_bytes())
        self.assertEqual(set(german_prompts), set(prompts))
        for key, value in german_prompts.items():
            self.assertNotEqual(value, prompts[key], key)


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

    def test_every_declared_language_needs_its_table(self):
        self.info({'CFBundleLocalizations': ['en', 'de']})
        with self.assertRaisesRegex(RuntimeError, 'no Localizable table for de'):
            release.validate_string_catalog(self.app)
        folder = self.app / 'Contents/Resources/de.lproj'
        folder.mkdir()
        (folder / 'Localizable.stringsdict').write_bytes(plistlib.dumps({'%lld files': {}}))
        release.validate_string_catalog(self.app)

    def test_every_declared_prompt_needs_an_entry_in_every_language(self):
        self.info({'CFBundleLocalizations': ['en', 'de'], PROMPT: PROMPT_TEXT,
                   'NSCameraUsageDescription': 'Camera.'})
        self.table('Localizable', {'Plain': 'Schlicht'}, 'de')
        with self.assertRaisesRegex(RuntimeError, 'no InfoPlist table for de'):
            release.validate_string_catalog(self.app)
        complete = {PROMPT: 'x', 'NSCameraUsageDescription': 'x'}
        self.table('InfoPlist', complete, 'de')
        with self.assertRaisesRegex(RuntimeError, 'no InfoPlist table for en'):
            release.validate_string_catalog(self.app)
        self.table('InfoPlist', complete)
        release.validate_string_catalog(self.app)
        self.table('InfoPlist', {PROMPT: 'x'}, 'de')
        with self.assertRaisesRegex(RuntimeError, 'the de InfoPlist table has no NSCameraUsageDescription'):
            release.validate_string_catalog(self.app)

    def intent_metadata(self):
        folder = self.app / 'Contents/Resources/Metadata.appintents'
        folder.mkdir()
        summary = {'wrapper': {'summaryString': {'formatString': SUMMARY_KEY}}}
        (folder / 'extract.actionsdata').write_text(json.dumps({
            'actions': {'Extend': {'actionConfiguration': {'actionSummary': summary}}},
            'autoShortcuts': [{'phraseTemplates': [{'key': PHRASE_KEY}]}]}))

    def table(self, name, value, language='en'):
        folder = self.app / f'Contents/Resources/{language}.lproj'
        folder.mkdir(exist_ok=True)
        (folder / f'{name}.strings').write_bytes(plistlib.dumps(value))

    def test_metadata_text_must_be_in_the_tables(self):
        self.intent_metadata()
        with self.assertRaisesRegex(RuntimeError, 'no AppShortcuts table for en'):
            release.validate_intent_strings(self.app)
        self.table('AppShortcuts', {'Another ${applicationName}': 'x'})
        with self.assertRaisesRegex(RuntimeError, 'without a catalog entry') as raised:
            release.validate_intent_strings(self.app)
        self.assertIn(f'{SUMMARY_KEY!r} is not in the en Localizable table', str(raised.exception))
        self.assertIn(f'{PHRASE_KEY!r} is not in the en AppShortcuts table', str(raised.exception))
        self.table('Localizable', {SUMMARY_KEY: SUMMARY_KEY})
        self.table('AppShortcuts', {PHRASE_KEY: PHRASE_KEY})
        release.validate_intent_strings(self.app)

    def test_metadata_text_is_needed_in_every_language(self):
        self.intent_metadata()
        self.table('Localizable', {SUMMARY_KEY: SUMMARY_KEY})
        self.table('AppShortcuts', {PHRASE_KEY: PHRASE_KEY})
        self.info({'CFBundleLocalizations': ['en', 'de']})
        self.table('Localizable', {SUMMARY_KEY: 'x'}, 'de')
        with self.assertRaisesRegex(RuntimeError, 'no AppShortcuts table for de'):
            release.validate_intent_strings(self.app)
        # A translated string set compiles to numbered keys.
        self.table('AppShortcuts', {f'#!SET#!_{PHRASE_KEY}[0]': 'x ${applicationName}'}, 'de')
        release.validate_intent_strings(self.app)

    def test_metadata_titles_must_be_in_the_tables(self):
        self.intent_metadata()
        path = self.app / 'Contents/Resources/Metadata.appintents/extract.actionsdata'
        metadata = json.loads(path.read_text())
        metadata['actions']['Extend']['title'] = {'alternatives': [], 'key': 'Extend awake hold'}
        metadata['actions']['Extend']['parameters'] = [{'title': {'alternatives': [], 'key': 'Minutes to add'}}]
        metadata['entities'] = {'Hold': {'displayTypeName': {'alternatives': [], 'key': 'Awake hold'}}}
        metadata['autoShortcuts'][0]['shortTitle'] = {'alternatives': [], 'key': 'Awake status'}
        path.write_text(json.dumps(metadata))
        self.table('Localizable', {SUMMARY_KEY: SUMMARY_KEY})
        self.table('AppShortcuts', {PHRASE_KEY: PHRASE_KEY})
        with self.assertRaisesRegex(RuntimeError, 'without a catalog entry') as raised:
            release.validate_intent_strings(self.app)
        titles = ['Extend awake hold', 'Minutes to add', 'Awake hold', 'Awake status']
        for title in titles:
            self.assertIn(f'{title!r} is not in the en Localizable table', str(raised.exception))
        self.table('Localizable', {key: key for key in [SUMMARY_KEY, *titles]})
        release.validate_intent_strings(self.app)

    def test_missing_metadata_fails(self):
        with self.assertRaisesRegex(RuntimeError, 'could not be checked'):
            release.validate_intent_strings(self.app)

    def test_check_automation_runs_the_catalog_check(self):
        self.strings.unlink()
        with mock.patch.object(release, 'validate_automation_bundle'), \
                mock.patch.object(sys, 'argv', ['package-release.py', '--check-automation', str(self.app)]):
            with self.assertRaisesRegex(RuntimeError, 'string catalog'):
                release.main()

    def test_the_shipping_plist_declares_english(self):
        info = plistlib.loads((ROOT / 'packaging/Info.plist').read_bytes())
        self.assertEqual(info['CFBundleLocalizations'], ['en'])


if __name__ == '__main__':
    unittest.main()
