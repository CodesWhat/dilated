#!/usr/bin/env python3
"""Keep packaging/Localizable.xcstrings in step with the localizable strings in the app's sources.

Usage: python3 -I scripts/check-strings.py [--write]

Keys come from the compiler (-emit-localized-strings), so only what type checks as localizable counts.
Both channels are compiled because each has text behind MAS_CHANNEL. The check fails on a key that
isn't in the catalog, a catalog key no source uses, a string literal handed to a watched call that
takes a plain String, and a literal the compiler should have extracted but didn't.
`// not localized: reason` allows one line. --write updates the catalog.
Needs the resolved Sparkle artifact in .build, which any `swift build` leaves there.
"""
import argparse
import json
from pathlib import Path
import re
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
CATALOG = 'packaging/Localizable.xcstrings'
SOURCE_ROOTS = ('Sources/DilatedUI', 'Sources/Dilated', 'packaging/controls')
SPARKLE = '.build/artifacts/sparkle/Sparkle/Sparkle.xcframework/macos-arm64_x86_64'
CHANNELS = {'direct': [], 'mas': ['-D', 'MAS_CHANNEL']}

# Files whose text isn't converted yet. Their keys and literals are not checked.
PENDING = (
    'Sources/Dilated/AwakeIntents.swift',
    'Sources/Dilated/FocusFilter.swift',
    'Sources/Dilated/SetAwakeControlIntent.swift',
    'Sources/DilatedUI/AppModel.swift',
    'Sources/DilatedUI/ApplicationDelegate.swift',
    'Sources/DilatedUI/Automation/AgentActivity.swift',
    'Sources/DilatedUI/Automation/AppModel+EventActions.swift',
    'Sources/DilatedUI/Automation/AutomationService.swift',
    'Sources/DilatedUI/Automation/AwakeControlPublisher.swift',
    'Sources/DilatedUI/Automation/Bluetooth.swift',
    'Sources/DilatedUI/Automation/CalendarEvents.swift',
    'Sources/DilatedUI/Automation/DilatedScriptCommand.swift',
    'Sources/DilatedUI/Automation/Downloads.swift',
    'Sources/DilatedUI/Automation/EventActionDispatcher.swift',
    'Sources/DilatedUI/Automation/EventActionRunner.swift',
    'Sources/DilatedUI/Automation/LeavingActions.swift',
    'Sources/DilatedUI/Automation/ScriptStartOptions.swift',
    'Sources/DilatedUI/Automation/SecurityScopedBookmarks.swift',
    'Sources/DilatedUI/Automation/USBDevices.swift',
    'Sources/DilatedUI/Automation/WiFi.swift',
    'Sources/DilatedUI/ClosedLid/ClosedLidController.swift',
    'Sources/DilatedUI/ClosedLid/ClosedLidPermissionModel.swift',
    'Sources/DilatedUI/ClosedLid/ClosedLidTransporting.swift',
    'Sources/DilatedUI/ClosedLid/ClosedLidWatchdogSpawner.swift',
    'Sources/DilatedUI/ClosedLid/HelperMigration.swift',
    'Sources/DilatedUI/ClosedLid/LidCloseScreenSaver.swift',
    'Sources/DilatedUI/ClosedLid/LoginRecovery.swift',
    'Sources/DilatedUI/CommandLineInstallation.swift',
    'Sources/DilatedUI/Dock/DockIconMode.swift',
    'Sources/DilatedUI/DriveAlive/DriveAlive.swift',
    'Sources/DilatedUI/DriveAlive/DriveAliveController.swift',
    'Sources/DilatedUI/Feedback/FeedbackController.swift',
    'Sources/DilatedUI/Feedback/FeedbackSettings.swift',
    'Sources/DilatedUI/Feedback/NativeFeedback.swift',
    'Sources/DilatedUI/Glyph.swift',
    'Sources/DilatedUI/Menu/AwakeMenu.swift',
    'Sources/DilatedUI/Menu/CountdownFormat.swift',
    'Sources/DilatedUI/Menu/LoginItem.swift',
    'Sources/DilatedUI/Menu/MenuBarController.swift',
    'Sources/DilatedUI/Menu/ShortcutPreferences.swift',
    'Sources/DilatedUI/SupportLinks.swift',
    'Sources/DilatedUI/UISmokeIsolation.swift',
    'Sources/DilatedUI/Updates/AppUpdater.swift',
    'packaging/controls/DilatedControls.swift',
)

# Calls and properties that take a plain String and show it. The value expression that follows each
# match must not hold a literal with words in it, unless it's wrapped in String(localized:).
WATCHED = (
    ('NSMenuItem title', r'\bNSMenu(?:Item)?\s*\(\s*title:\s*'),
    ('menu or alert button title', r'\.(?:addItem|addButton)\s*\(\s*withTitle:\s*'),
    ('AppKit control title', r'\bNS(?:Button|TextField)\s*\(\s*(?:title|checkboxWithTitle|'
                             r'radioButtonWithTitle|labelWithString|wrappingLabelWithString):\s*'),
    ('NSAlert, panel, window or notification text',
     r'\.(?:messageText|informativeText|prompt|title|subtitle|body|toolTip|placeholderString|'
     r'stringValue|nameFieldLabel)\s*=(?!=)\s*'),
    ('message', r'\bmessage\s*=(?!=)\s*'),
    ('accessibility text', r'\baccessibilityDescription\s*(?::|=(?!=))\s*'),
    ('accessibility setter', r'\.setAccessibility(?:Label|Help|Title|Value|RoleDescription)\s*\(\s*'),
    ('InputError', r'\bInputError\s*\(\s*'),
    ('errorDescription', r'\berrorDescription\s*=(?!=)\s*'),
    ('NSError description', r'\bNSLocalizedDescriptionKey\s*:\s*'),
)
# A computed errorDescription: every literal in its body is shown to the user.
ERROR_BODY = re.compile(r'\berrorDescription\s*:\s*String\?\s*\{')
LOCALIZING = re.compile(
    r'\b(?:(?:String|AttributedString)\s*\(\s*localized:|LocalizedString(?:Resource|Key)\s*\()')
ALLOW = re.compile(r'//\s*not localized:\s*\S')
SPECIFIER = re.compile(r'%(%|(?:\d+\$)?(?:lld|llu|ld|lu|lf|d|u|f|@))')


def scan(text):
    """Return (code, literals, allowed_lines). `code` is the source with comments and string contents
    blanked, the same length and line breaks, interpolated expressions kept. Each literal is
    (start, has_words, nested)."""
    code = list(text)
    literals = []
    allowed = set()
    length = len(text)

    def blank(start, end):
        for index in range(start, end):
            if code[index] != '\n':
                code[index] = ' '

    def string(index, depth):
        start = index
        hashes = 0
        while text[index] == '#':
            hashes += 1
            index += 1
        quote = '"""' if text.startswith('"""', index) else '"'
        index += len(quote)
        closing = quote + '#' * hashes
        escape = '\\' + '#' * hashes
        words = []
        content = index
        while index < length and not text.startswith(closing, index):
            if text.startswith(escape + '(', index):
                blank(content, index)
                index = expression(index + len(escape) + 1, depth + 1, inside=True)
                content = index
            elif text.startswith(escape, index):
                index += len(escape) + 1
            else:
                words.append(text[index])
                index += 1
        blank(content, min(index, length))
        literals.append((start, any(character.isalpha() for character in words), depth > 0))
        return index + len(closing)

    def expression(index, depth, inside):
        parentheses = 0
        while index < length:
            character = text[index]
            if text.startswith('//', index):
                end = text.find('\n', index)
                end = length if end < 0 else end
                if ALLOW.match(text, index):
                    allowed.add(text.count('\n', 0, index) + 1)
                blank(index, end)
                index = end
            elif text.startswith('/*', index):
                end, nesting = index + 2, 1
                while end < length and nesting:
                    if text.startswith('/*', end):
                        nesting, end = nesting + 1, end + 2
                    elif text.startswith('*/', end):
                        nesting, end = nesting - 1, end + 2
                    else:
                        end += 1
                blank(index, end)
                index = end
            elif character == '"' or (character == '#' and re.compile(r'#+"').match(text, index)):
                index = string(index, depth)
            elif inside and character == ')' and parentheses == 0:
                return index + 1
            else:
                parentheses += {'(': 1, ')': -1}.get(character, 0)
                index += 1
        return index

    expression(0, 0, inside=False)
    return ''.join(code), literals, allowed


def expression_end(code, start):
    """End of the expression that begins at `start` in blanked source."""
    depth = 0
    index = start
    while index < len(code):
        character = code[index]
        if character in '([{':
            depth += 1
        elif character in ')]}':
            if depth == 0:
                break
            depth -= 1
        elif depth == 0 and character in ',;':
            break
        elif depth == 0 and character == '\n':
            before = code[start:index].rstrip()
            after = code[index:].lstrip()
            if before and before[-1] not in '=?:+&|.' and not after.startswith(('?', ':', '+', '.', '&&', '||')):
                break
        index += 1
    return index


def closing(code, start):
    """Index of the bracket that closes the one opened just before `start`."""
    depth = 0
    for index in range(start, len(code)):
        if code[index] in '([{':
            depth += 1
        elif code[index] in ')]}':
            if depth == 0:
                return index
            depth -= 1
    return len(code)


def missed(text, locations):
    """Lines of literals the compiler left out although their neighbours say they're localizable.
    Swift 6.4 extracts only the first branch of a ternary or switch that fills an optional
    LocalizedStringResource, and nothing from String(localized: flag ? "a" : "b").
    `locations` holds the (line, column) of every extracted key in the file."""
    code, literals, allowed = scan(text)

    def location(start):
        line_start = text.rfind('\n', 0, start) + 1
        return text.count('\n', 0, start) + 1, len(text[line_start:start].encode()) + 1

    words = [start for start, has_words, nested in literals if has_words and not nested]
    before = {start: code[:start].rstrip() for start in words}
    required = set()
    for match in LOCALIZING.finditer(code):
        opening = code.index('(', match.start())
        argument = match.end() if code[:match.end()].endswith(':') else opening + 1
        end = expression_end(code, argument)
        required.update(start for start in words if argument <= start < end)
    cases = {}
    for start in words:
        head = before[start]
        if head.endswith('?') and location(start) in locations:
            after = re.compile(r'"[^"]*"#*\s*:').search(code, start)
            if after and after.start() == code.index('"', start):
                end = expression_end(code, after.end())
                required.update(other for other in words
                                if after.end() <= other < end and before[other].endswith(('?', ':')))
        if re.search(r'\b(?:case\b[^\n{}]*|default\s*):$', head):
            depth, index = 0, start
            while index and not (code[index] == '{' and depth == 0):
                depth += {'}': 1, '{': -1}.get(code[index], 0)
                index -= 1
            cases.setdefault(index, []).append(start)
    for group in cases.values():
        if any(location(start) in locations for start in group):
            required.update(group)
    lines = (location(start) for start in sorted(required))
    return [line for line, column in lines if (line, column) not in locations and line not in allowed]


def bypasses(text):
    """Return (line, watched name) for every string literal that skips localization."""
    code, literals, allowed = scan(text)
    localized = []
    for match in LOCALIZING.finditer(code):
        opening = code.index('(', match.start())
        localized.append((opening, closing(code, opening + 1)))
    spans = [(name, match.end(), expression_end(code, match.end()))
             for name, pattern in WATCHED for match in re.finditer(pattern, code)]
    spans += [('errorDescription', match.end(), closing(code, match.end())) for match in ERROR_BODY.finditer(code)]
    found = {}
    for start, has_words, nested in literals:
        if not has_words:
            continue
        if not nested and (any(low < start < high for low, high in localized)
                           or code[:start].rstrip().endswith('verbatim:')):
            continue
        line = text.count('\n', 0, start) + 1
        if line in allowed:
            continue
        for name, low, high in spans:
            if low <= start < high:
                found.setdefault(start, (line, name))
    return [found[start] for start in sorted(found)]


def source_files(root):
    return sorted(path for folder in SOURCE_ROOTS for path in (root / folder).rglob('*.swift'))


def compile_module(name, sources, flags, out, strings):
    """Type check one module with swiftc, leaving its .swiftmodule and, with `strings`, one
    .stringsdata per source file in `out`."""
    sdk = subprocess.run(['xcrun', '--show-sdk-path'], capture_output=True, text=True, check=True,
                         timeout=60).stdout.strip()
    command = ['xcrun', 'swiftc', '-sdk', sdk, '-target', 'arm64-apple-macosx26.0', '-swift-version', '6',
               '-package-name', 'dilated', '-D', 'DEBUG', '-D', 'SWIFT_PACKAGE', '-module-name', name,
               '-emit-module', '-emit-module-path', str(out / f'{name}.swiftmodule'), '-j', '4', *flags]
    if strings:
        folder = out / f'strings-{name}'
        folder.mkdir()
        command += ['-c', '-emit-localized-strings', '-emit-localized-strings-path', str(folder)]
    work = out / f'objects-{name}'
    work.mkdir()
    result = subprocess.run(command + [str(path) for path in sources], cwd=work, capture_output=True,
                            text=True, timeout=600)
    if result.returncode:
        raise RuntimeError(f'swiftc failed for {name}:\n{result.stderr[-8000:]}')
    if strings and not list((out / f'strings-{name}').glob('*.stringsdata')):
        raise RuntimeError(f'swiftc wrote no .stringsdata for {name}')


def read_stringsdata(folder, root, keys):
    """Add the entries of every .stringsdata file under `folder` to keys[source path]."""
    for path in sorted(folder.rglob('*.stringsdata')):
        data = json.loads(path.read_text())
        source = Path(data['source']).resolve()
        if not source.is_relative_to(root):
            continue
        for table, entries in data['tables'].items():
            if table != 'Localizable':
                raise RuntimeError(f'{source.relative_to(root)}: unexpected strings table {table}')
            found = keys.setdefault(str(source.relative_to(root)), set())
            for entry in entries:
                location = entry['location']
                found.add((entry['key'], entry.get('comment') or '', location['startingLine'],
                           location['startingColumn']))


def extract(root):
    """Return {source path: {(key, comment, line, column)}} for both channels."""
    root = root.resolve()
    sparkle = root / SPARKLE
    if not sparkle.is_dir():
        raise RuntimeError(f'{SPARKLE} is missing. Run swift build first.')

    def swift(folder):
        return sorted((root / folder).rglob('*.swift'))

    keys = {}
    with tempfile.TemporaryDirectory(prefix='dilated-strings-') as temporary:
        for channel, defines in CHANNELS.items():
            out = Path(temporary).resolve() / channel
            out.mkdir()
            flags = defines + ['-I', str(out)] + (['-F', str(sparkle)] if channel == 'direct' else [])
            for name in ('DilatedCore', 'DilatedControl', 'DilatedUpdates'):
                compile_module(name, swift(f'Sources/{name}'), flags + ['-parse-as-library'], out, False)
            # SwiftPM generates Bundle.module for a target with resources.
            accessor = out / 'resource_bundle_accessor.swift'
            accessor.write_text('import Foundation\nextension Foundation.Bundle { static let module = Bundle.main }\n')
            compile_module('DilatedUI', swift('Sources/DilatedUI') + [accessor], flags + ['-parse-as-library'],
                           out, True)
            compile_module('Dilated', swift('Sources/Dilated'), flags, out, True)
            compile_module('DilatedControls',
                           swift('packaging/controls') + [root / 'Sources/Dilated/SetAwakeControlIntent.swift'],
                           flags + ['-parse-as-library', '-application-extension', '-D', 'DILATED_CONTROL_EXTENSION'],
                           out, True)
            read_stringsdata(out, root, keys)
    return keys


def positional(key):
    """The English value for a key. With two or more arguments the specifiers are numbered."""
    if sum(match.group(1) != '%' for match in SPECIFIER.finditer(key)) < 2:
        return key
    position = 0

    def number(match):
        nonlocal position
        if match.group(1) == '%' or '$' in match.group(1):
            return match.group(0)
        position += 1
        return f'%{position}${match.group(1)}'

    return SPECIFIER.sub(number, key)


def build_catalog(keys, existing):
    """The catalog for `keys` ({key: comment}), keeping any other language already in `existing`."""
    strings = {}
    for key, comment in sorted(keys.items()):
        localizations = dict(existing.get('strings', {}).get(key, {}).get('localizations', {}))
        # An entry without an English unit compiles to nothing.
        localizations['en'] = {'stringUnit': {'state': 'translated', 'value': positional(key)}}
        entry = {'comment': comment} if comment else {}
        entry['localizations'] = dict(sorted(localizations.items()))
        strings[key] = entry
    return {'sourceLanguage': 'en', 'strings': strings, 'version': '1.0'}


def serialize(catalog):
    return json.dumps(catalog, ensure_ascii=False, indent=2, separators=(',', ' : ')) + '\n'


def run(root, extracted, pending, write=False):
    """Return the failures, one line each."""
    problems = []
    files = {str(path.relative_to(root)): path for path in source_files(root)}
    for entry in pending:
        if entry not in files:
            problems.append(f'{entry}: listed in PENDING but not a source file')
    keys = {}
    users = {}
    for source, found in sorted(extracted.items()):
        if source in pending:
            continue
        for key, comment, _, _ in sorted(found):
            keys[key] = keys.get(key) or comment
            users.setdefault(key, source)
    for source, path in files.items():
        if source not in pending:
            text = path.read_text()
            problems += [f'{source}:{line}: string literal skips localization ({name})'
                         for line, name in bypasses(text)]
            locations = {(line, column) for _, _, line, column in extracted.get(source, ())}
            problems += [f'{source}:{line}: the compiler did not extract this string. Wrap each branch in '
                         'its own String(localized:) or take a non-optional LocalizedStringResource'
                         for line in missed(text, locations)]
    catalog_path = root / CATALOG
    text = catalog_path.read_text() if catalog_path.is_file() else ''
    existing = json.loads(text) if text else {'strings': {}}
    wanted = serialize(build_catalog(keys, existing))
    if write:
        catalog_path.write_text(wanted)
        return problems
    present = existing['strings']
    problems += [f'{users[key]}: {key!r} is not in {CATALOG}' for key in sorted(set(keys) - set(present))]
    problems += [f'{CATALOG}: no source uses {key!r}' for key in sorted(set(present) - set(keys))]
    if set(keys) == set(present) and text != wanted:
        problems.append(f'{CATALOG}: content is out of date')
    return problems


def main(argv=None, root=ROOT, extractor=extract, pending=PENDING):
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument('--write', action='store_true', help='update the catalog')
    args = parser.parse_args(argv)
    root = Path(root).resolve()
    try:
        problems = run(root, extractor(root), set(pending), write=args.write)
    except (OSError, RuntimeError, ValueError, KeyError, subprocess.SubprocessError) as error:
        print(f'check-strings: FAIL: {error}', file=sys.stderr)
        return 1
    for problem in problems:
        print(f'check-strings: FAIL: {problem}', file=sys.stderr)
    if problems:
        print(f'check-strings: {len(problems)} failure(s). After changing text, run '
              'python3 -I scripts/check-strings.py --write', file=sys.stderr)
        return 1
    count = len(json.loads((root / CATALOG).read_text())['strings'])
    print(f'check-strings: OK {count} keys, {len(pending)} files pending')
    return 0


if __name__ == '__main__':
    sys.exit(main())
