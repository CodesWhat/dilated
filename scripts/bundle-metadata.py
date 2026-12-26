#!/usr/bin/env python3
"""Metadata helpers for the app bundle (build-app.sh).

stamp APP_INFO_PLIST [--display-version] [--updates 0|1]
    Layers packaging/Version.plist and the source revision onto the app Info.plist, then copies
    the version keys onto the controls extension. Run from the repository root.
localizations INFO_PLIST CATALOG
    Sets CFBundleLocalizations to the languages in a string catalog.
"""
import argparse
import json
import plistlib
import subprocess
import sys
from pathlib import Path


def stamp(destination, display_version, updates):
    info = plistlib.loads(destination.read_bytes())
    info.update(plistlib.loads(Path('packaging/Version.plist').read_bytes()))
    if display_version:
        info['DilatedDisplayVersion'] = info['CFBundleShortVersionString']
    info['DilatedSourceRevision'] = subprocess.check_output(['git', 'rev-parse', 'HEAD'], text=True).strip()
    if updates is not None:
        info['DilatedUpdatesEnabled'] = updates == '1'
    destination.write_bytes(plistlib.dumps(info))
    extension = destination.parent / 'PlugIns/DilatedControls.appex/Contents/Info.plist'
    control_info = plistlib.loads(extension.read_bytes())
    for key in ('CFBundleShortVersionString', 'CFBundleVersion'):
        control_info[key] = info[key]
    extension.write_bytes(plistlib.dumps(control_info))


def localizations(destination, catalog):
    data = json.loads(Path(catalog).read_text())
    source = data['sourceLanguage']
    found = {language for entry in data['strings'].values() for language in entry.get('localizations', {})}
    languages = [source, *sorted(found - {source})]
    info = plistlib.loads(destination.read_bytes())
    # An unchanged list leaves the file alone.
    if info.get('CFBundleLocalizations') != languages:
        info['CFBundleLocalizations'] = languages
        destination.write_bytes(plistlib.dumps(info))


def string_tables(bundle, table='Localizable'):
    """{language: {key: value}} of one compiled table, for English and every language the bundle's Info.plist
    declares. Raises ValueError for a language without it."""
    info = plistlib.loads((bundle / 'Contents/Info.plist').read_bytes())
    tables = {}
    for language in sorted({'en', *info.get('CFBundleLocalizations', [])}):
        strings = {}
        for suffix in ('strings', 'stringsdict'):
            path = bundle / f'Contents/Resources/{language}.lproj/{table}.{suffix}'
            if path.is_file():
                strings.update(plistlib.loads(path.read_bytes()))
        if not strings:
            raise ValueError(f'String catalog is missing or empty in {bundle.name}: no {table} table for {language}')
        tables[language] = strings
    return tables


def main(argv):
    parser = argparse.ArgumentParser()
    commands = parser.add_subparsers(dest='command', required=True)
    stamp_parser = commands.add_parser('stamp')
    stamp_parser.add_argument('info_plist', type=Path)
    stamp_parser.add_argument('--display-version', action='store_true')
    stamp_parser.add_argument('--updates', choices=('0', '1'), default=None)
    localizations_parser = commands.add_parser('localizations')
    localizations_parser.add_argument('info_plist', type=Path)
    localizations_parser.add_argument('catalog', type=Path)
    args = parser.parse_args(argv)
    if args.command == 'stamp':
        stamp(args.info_plist, args.display_version, args.updates)
    else:
        localizations(args.info_plist, args.catalog)


if __name__ == '__main__':
    main(sys.argv[1:])
