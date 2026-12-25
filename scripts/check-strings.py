#!/usr/bin/env python3
"""Keep the string catalogs in packaging/ in step with the localizable strings in the app's sources.

Usage: python3 -I scripts/check-strings.py [--write]

Keys come from the compiler (-emit-localized-strings), so only what type checks as localizable counts.
Both channels are compiled because each has text behind MAS_CHANNEL. The check fails on a key that
isn't in the catalog, a catalog key no source uses, a string literal handed to a watched call that
takes a plain String, and a literal the compiler should have extracted but didn't.
The compiler doesn't extract App Intents parameter summaries or App Shortcut phrases, so those come
from the source: Summary("...") goes in Localizable.xcstrings and phrases: [...] in
AppShortcuts.xcstrings, with \\(\\.$name) written ${name} and \\(.applicationName) ${applicationName}.
The permission prompts are in InfoPlist.xcstrings, keyed by the Info.plist key: every
*UsageDescription in packaging/Info.plist, with the same English, and the Mac App Store plist has to
declare the same ones.
Every other language in a catalog has to cover every key, in state translated, with the English
format specifiers and ${...} names, and all three catalogs need the same languages.
`// not localized: reason` allows one line: its own, or the one under a comment that stands alone.
--write updates the catalogs.
Needs the resolved Sparkle artifact in .build, which any `swift build` leaves there.
"""
import argparse
import json
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
CATALOG = 'packaging/Localizable.xcstrings'
SHORTCUTS = 'packaging/AppShortcuts.xcstrings'
USAGE = 'packaging/InfoPlist.xcstrings'
INFO_PLIST = 'packaging/Info.plist'
MAS_INFO_PLIST = 'packaging/mas/Info-MAS.plist'
SOURCE_ROOTS = ('Sources/DilatedCore', 'Sources/DilatedControl', 'Sources/DilatedUI', 'Sources/Dilated',
                'packaging/controls')
SPARKLE = '.build/artifacts/sparkle/Sparkle/Sparkle.xcframework/macos-arm64_x86_64'
CHANNELS = {'direct': [], 'mas': ['-D', 'MAS_CHANNEL']}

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
    ('menu item title', r'(?:\bAwakeMenu\.action|(?<![.\w])(?:action|information))\s*\(\s*'),
    ('error message', r'\b(?:DriveAliveError|TriggerConfigurationError|HistoryError|StoreError)\s*\(\s*|'
                      r'\bHelperClientError\.rejected\s*\(\s*|'
                      r'\b(?:WatchdogSpawnError|AgentRenewerSpawnError)\s*\(\s*detail:\s*'),
    ('socket error', r'(?<!func )\bsocketError\s*\(\s*'),
    ('reply or error text', r'(?:\bcode:[^,\n]*,|\bAppConnectionUnavailable\s*\()\s*text:\s*(?![\s{])'),
    ('failure outcome', r'\.failed\s*\(\s*'),
    ('status or attention', r'\b(?:statuses\[[^\]\n]*\]|attention)\s*=(?!=)\s*'),
    ('AppleScript error', r'\.scriptErrorString\s*=(?!=)\s*|(?<![.\w])scriptErrorString\s*=(?!=)\s*'),
    ('message argument', r'\bmessage:\s*(?![\s{])'),
    ('issue or error text', r'\b(?:\w+Issue|lastError|errorMessage)\s*=(?!=)\s*'),
    ('notification title', r'\bkind:[^,\n]*,\s*title:\s*'),
    ('notification body', r'\bkind:[^,\n]*,\s*title:[^\n]*?\bbody:\s*(?![\s])'),
    ('notification body', r'\bkind:[^,\n]*,\s*title:[^\n]*,\s*\n\s*body:\s*(?![\s])'),
)
# A computed property that is shown: every literal in its body reaches the user.
TEXT_BODY = re.compile(r'\b(errorDescription|validationMessage|confirmation|title|armedTitle|cancelTitle|'
                       r'cancelledMessage|armFailure|failure)\b[^\n=(){}]*:\s*String\??\s*\{')
LOCALIZING = re.compile(
    r'\b(?:(?:String|AttributedString)\s*\(\s*localized:|LocalizedString(?:Resource|Key)\s*\()')
ALLOW = re.compile(r'//\s*not localized:\s*\S')
SPECIFIER = re.compile(r'%(%|(?:\d+\$)?(?:lld|llu|ld|lu|lf|d|u|f|@))')
# Any printf conversion a translation might hold. No space flag, so "100 % done" isn't one.
CONVERSION = re.compile(
    r'%(?:%|(?:(\d+)\$)?[-+#0]*\d*(?:\.\d+)?((?:hh|h|ll|l|q|L|z|t|j)?[@diouxXeEfFgGaAcCsSp]))')
NAME = re.compile(r'\$\{(\w+)\}')
# Matched against blanked source, so comments and strings don't count.
APP_INTENTS = re.compile(r'^\s*(?:@\w+(?:\s*\([^)]*\))?\s*)*(?:(?:public|package|internal|fileprivate|private)\s+)?'
                         r'import\s+(?:(?:typealias|struct|class|enum|protocol|let|var|func)\s+)?AppIntents\b',
                         re.MULTILINE)
SUMMARY = re.compile(r'(?<![.\w])Summary\s*\(\s*')
PHRASES = re.compile(r'\bphrases\s*:\s*')
# \(\.$name) and \(.applicationName), the interpolations the system has a ${...} name for.
INTERPOLATION = re.compile(r'\\\((?:\\\.\$(\w+)|\.(applicationName))\)')
ESCAPES = {'"': '"', "'": "'", '\\': '\\', 'n': '\n', 't': '\t'}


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
                    line = text.count('\n', 0, index) + 1
                    # A comment on its own line allows the line under it.
                    alone = not text[text.rfind('\n', 0, index) + 1:index].strip()
                    allowed.add(line + 1 if alone else line)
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
    spans += [(match.group(1), match.end(), closing(code, match.end())) for match in TEXT_BODY.finditer(code)]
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


def intent_key(text, start):
    """(key, end) for the summary or phrase literal at `start`, or None when it isn't one this can
    turn into a key."""
    if not text.startswith('"', start) or text.startswith('"""', start):
        return None
    parts = []
    index = start + 1
    while index < len(text) and text[index] not in '"\n':
        interpolation = INTERPOLATION.match(text, index)
        if interpolation:
            parts.append('${%s}' % (interpolation.group(1) or interpolation.group(2)))
            index = interpolation.end()
        elif text[index] == '\\':
            escaped = ESCAPES.get(text[index + 1:index + 2])
            if escaped is None:
                return None
            parts.append(escaped)
            index += 2
        else:
            parts.append(text[index])
            index += 1
    return (''.join(parts), index + 1) if text.startswith('"', index) else None


def intent_strings(text):
    """(summary keys, phrase keys, lines that couldn't be converted) for one source file."""
    code, _, _ = scan(text)
    summaries, phrases, failed = [], [], []
    if not APP_INTENTS.search(code):
        return summaries, phrases, failed

    def line(index):
        return text.count('\n', 0, index) + 1

    for match in SUMMARY.finditer(code):
        found = intent_key(text, match.end())
        if found and code[found[1]:].lstrip().startswith(')'):
            summaries.append(found[0])
        else:
            failed.append(line(match.start()))
    space = re.compile(r'\s*')
    for match in PHRASES.finditer(code):
        if not code.startswith('[', match.end()):
            failed.append(line(match.start()))
            continue
        end = closing(code, match.end() + 1)
        index = space.match(code, match.end() + 1).end()
        while index < end:
            found = intent_key(text, index)
            after = space.match(code, found[1]).end() if found else 0
            if not found or (after < end and code[after] != ','):
                failed.append(line(index))
                break
            phrases.append(found[0])
            index = space.match(code, after + 1).end() if after < end else end
    return summaries, phrases, failed


def specifiers(value):
    """{(argument number, type)} for the format specifiers in `value`."""
    found = set()
    position = 0
    for match in CONVERSION.finditer(value):
        number, kind = match.groups()
        if kind is None:
            continue
        if not number:
            position += 1
        found.add((int(number or position), kind))
    return found


def units(node):
    """(state, value) for every string a catalog localization can resolve to, plural and device
    variations included."""
    if 'stringUnit' in node:
        yield node['stringUnit'].get('state'), node['stringUnit'].get('value', '')
    if 'stringSet' in node:
        for value in node['stringSet'].get('values', []):
            yield node['stringSet'].get('state'), value
    # A case that holds no text resolves to nothing.
    if not (node.get('stringUnit') or node.get('stringSet', {}).get('values') or 'variations' in node):
        yield None, ''
    for cases in node.get('variations', {}).values():
        for child in cases.values():
            yield from units(child)


def needs_review(node):
    """A copy of a localization with every string in it marked for review, variations included."""
    if not isinstance(node, dict):
        return node
    return {key: {**value, 'state': 'needs_review'} if key in ('stringUnit', 'stringSet') else needs_review(value)
            for key, value in node.items()}


def translation_problem(key, localization):
    """What's wrong with one language's entry for `key`, or None."""
    reference = positional(key)
    substitutions = localization.get('substitutions', {})
    found = list(units(localization))
    states = [state for state, _ in found]
    values = []
    empty = any(not value.strip() for _, value in found)
    for _, value in found:
        # %#@name@ stands for the argument its substitution describes.
        for name, substitution in substitutions.items():
            argument = f'%{substitution["argNum"]}${substitution["formatSpecifier"]}'
            value = value.replace(f'%#@{name}@', argument)
        values.append((value, specifiers(reference), set(NAME.findall(reference))))
    for substitution in substitutions.values():
        number, kind = substitution['argNum'], substitution['formatSpecifier']
        leaves = list(units(substitution))
        states += [state for state, _ in leaves] or [None]
        empty = empty or any(not value.strip() for _, value in leaves)
        # Inside a substitution %arg is its own argument.
        values += [(value.replace('%arg', f'%{number}${kind}'), {(number, kind)}, set())
                   for _, value in leaves]
    if not found or empty or any(state != 'translated' for state in states):
        return 'is not translated'
    if any(specifiers(value) != wanted for value, wanted, _ in values):
        return "doesn't use the same format specifiers as the English"
    if any(set(NAME.findall(value)) != names for value, _, names in values):
        return "doesn't use the same ${...} names as the English"
    return None


def language_problems(catalogs):
    """Every language other than English has to be complete, in every catalog."""
    languages = {name: {language for entry in catalog['strings'].values()
                        for language in entry.get('localizations', {})} - {'en'}
                 for name, catalog in catalogs.items()}
    every = sorted(set().union(*languages.values()))
    problems = []
    for name, catalog in catalogs.items():
        if catalog['strings']:
            problems += [f'{name}: {language}: another catalog has this language and this one does not'
                         for language in every if language not in languages[name]]
        for key, entry in sorted(catalog['strings'].items()):
            localizations = entry.get('localizations', {})
            # An InfoPlist key is a plist key, so its translations are held to the English value.
            english = (localizations.get('en', {}).get('stringUnit', {}).get('value', '')
                       if name == USAGE else key)
            for language in every:
                problem = translation_problem(english, localizations.get(language, {}))
                if problem:
                    problems.append(f'{name}: {language}: {key!r} {problem}')
    return problems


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
                # DilatedUpdates holds no text of its own.
                compile_module(name, swift(f'Sources/{name}'), flags + ['-parse-as-library'], out,
                               name != 'DilatedUpdates')
            # SwiftPM generates Bundle.module for a target with resources.
            accessor = out / 'resource_bundle_accessor.swift'
            accessor.write_text('import Foundation\nextension Foundation.Bundle { static let module = Bundle.main }\n')
            compile_module('DilatedUI', swift('Sources/DilatedUI') + [accessor], flags + ['-parse-as-library'],
                           out, True)
            compile_module('Dilated', swift('Sources/Dilated'), flags, out, True)
            compile_module('DilatedControls',
                           swift('packaging/controls')
                           + [root / f'Sources/Dilated/SetAwake{kind}Intent.swift' for kind in ('Control', 'Widget')],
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


def check_catalog(root, name, keys, users, write):
    """Compare one catalog with the `keys` ({key: comment}) its sources use, or update it. Returns
    (catalog, failures)."""
    path = root / name
    text = path.read_text() if path.is_file() else ''
    existing = json.loads(text) if text else {'strings': {}}
    catalog = build_catalog(keys, existing)
    wanted = serialize(catalog)
    if write:
        # A catalog that has never had a key isn't created.
        if keys or text:
            path.write_text(wanted)
        return catalog, []
    present = existing['strings']
    problems = [f'{users[key]}: {key!r} is not in {name}' for key in sorted(set(keys) - set(present))]
    problems += [f'{name}: no source uses {key!r}' for key in sorted(set(present) - set(keys))]
    if (keys or text) and set(keys) == set(present) and text != wanted:
        problems.append(f'{name}: content is out of date')
    return existing, problems


def usage_descriptions(path):
    """{key: text} for the permission prompts an Info.plist declares."""
    if not path.is_file():
        return {}
    info = plistlib.loads(path.read_bytes())
    return {key: value for key, value in info.items() if key.endswith('UsageDescription')}


def check_usage_catalog(root, write):
    """Compare InfoPlist.xcstrings with the permission prompts in both Info.plists, or update it from
    the direct build's. Returns (catalog, failures)."""
    declared = usage_descriptions(root / INFO_PLIST)
    store = usage_descriptions(root / MAS_INFO_PLIST)
    problems = [f'{INFO_PLIST} and {MAS_INFO_PLIST} disagree on {key}'
                for key in sorted(set(declared) | set(store)) if declared.get(key) != store.get(key)]
    path = root / USAGE
    text = path.read_text() if path.is_file() else ''
    existing = json.loads(text) if text else {'strings': {}}
    present = existing['strings']
    strings = {}
    for key, value in sorted(declared.items()):
        entry = dict(present.get(key, {}))
        localizations = dict(entry.get('localizations', {}))
        english = {'stringUnit': {'state': 'translated', 'value': value}}
        before = localizations.get('en', english).get('stringUnit', {}).get('value')
        if before != value:
            # The key stays the same when the English changes, so the old translations need another look.
            localizations = {language: needs_review(node) for language, node in localizations.items()}
        localizations['en'] = english
        entry['localizations'] = dict(sorted(localizations.items()))
        strings[key] = entry
    catalog = {'sourceLanguage': 'en', 'strings': strings, 'version': '1.0'}
    wanted = serialize(catalog)
    if write:
        # Without the plist there is nothing to write from, and translations would be thrown away.
        if (root / INFO_PLIST).is_file() and (declared or text):
            path.write_text(wanted)
        return catalog, problems
    missing = [f'{INFO_PLIST}: {key!r} is not in {USAGE}' for key in sorted(set(declared) - set(present))]
    extra = [f'{USAGE}: {INFO_PLIST} does not declare {key!r}' for key in sorted(set(present) - set(declared))]
    differing = [f'{USAGE}: the English for {key!r} differs from {INFO_PLIST}'
                 for key in sorted(set(declared) & set(present))
                 if present[key].get('localizations', {}).get('en', {}).get('stringUnit', {}).get('value')
                 != declared[key]]
    found = missing + extra + differing
    if not found and (declared or text) and text != wanted:
        found = [f'{USAGE}: content is out of date']
    return existing, problems + found


def run(root, extracted, write=False):
    """Return the failures, one line each."""
    problems = []
    files = {str(path.relative_to(root)): path for path in source_files(root)}
    keys, shortcuts = {}, {}
    users, shortcut_users = {}, {}
    for source, found in sorted(extracted.items()):
        for key, comment, _, _ in sorted(found):
            keys[key] = keys.get(key) or comment
            users.setdefault(key, source)
    unconverted = []
    for source, path in files.items():
        text = path.read_text()
        problems += [f'{source}:{line}: string literal skips localization ({name})'
                     for line, name in bypasses(text)]
        locations = {(line, column) for _, _, line, column in extracted.get(source, ())}
        problems += [f'{source}:{line}: the compiler did not extract this string. Wrap each branch in '
                     'its own String(localized:) or take a non-optional LocalizedStringResource'
                     for line in missed(text, locations)]
        summaries, phrases, failed = intent_strings(text)
        for key in summaries:
            keys.setdefault(key, '')
            users.setdefault(key, source)
        for key in phrases:
            shortcuts.setdefault(key, '')
            shortcut_users.setdefault(key, source)
        unconverted += [f'{source}:{line}: can\'t turn this summary or phrase into a catalog key. Use a '
                        'plain literal with only \\(\\.$name) and \\(.applicationName) interpolated'
                        for line in failed]
    problems += unconverted
    # Writing without a key would throw its translations away.
    write = write and not unconverted
    catalogs = {}
    for name, wanted, sources in ((CATALOG, keys, users), (SHORTCUTS, shortcuts, shortcut_users)):
        catalogs[name], found = check_catalog(root, name, wanted, sources, write)
        problems += found
    catalogs[USAGE], found = check_usage_catalog(root, write)
    problems += found
    return problems + language_problems(catalogs)


def main(argv=None, root=ROOT, extractor=extract):
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument('--write', action='store_true', help='update the catalogs')
    args = parser.parse_args(argv)
    root = Path(root).resolve()
    try:
        problems = run(root, extractor(root), write=args.write)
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
    print(f'check-strings: OK {count} keys')
    return 0


if __name__ == '__main__':
    sys.exit(main())
