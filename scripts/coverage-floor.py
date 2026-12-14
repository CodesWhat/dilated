#!/usr/bin/env python3
"""Fail when total Sources/ line coverage in an lcov file is below the floor."""
import argparse
from pathlib import Path
import sys

FLOOR = 80.0


def totals(text):
    """Return (found, hit) summed across records, using DA: lines when LF/LH are absent."""
    found = hit = 0
    record_lf = record_lh = None
    da_found = da_hit = 0

    def close_record():
        nonlocal found, hit, record_lf, record_lh, da_found, da_hit
        found += record_lf if record_lf is not None else da_found
        hit += record_lh if record_lh is not None else da_hit
        record_lf = record_lh = None
        da_found = da_hit = 0

    for line in text.splitlines():
        line = line.strip()
        if line.startswith('LF:'):
            record_lf = int(line[3:])
        elif line.startswith('LH:'):
            record_lh = int(line[3:])
        elif line.startswith('DA:'):
            da_found += 1
            fields = line[3:].split(',')
            if len(fields) > 1 and int(fields[1]) > 0:
                da_hit += 1
        elif line == 'end_of_record':
            close_record()
    if record_lf is not None or record_lh is not None or da_found:
        close_record()
    return found, hit


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('lcov_path', type=Path)
    parser.add_argument('--minimum', type=float, default=FLOOR, help='minimum line coverage percent')
    args = parser.parse_args(argv)

    try:
        text = args.lcov_path.read_text()
    except OSError as error:
        print(f'coverage-floor: cannot read {args.lcov_path}: {error}', file=sys.stderr)
        return 1
    try:
        found, hit = totals(text)
    except ValueError as error:
        print(f'coverage-floor: malformed lcov data in {args.lcov_path}: {error}', file=sys.stderr)
        return 1
    if found == 0:
        print(f'coverage-floor: no instrumented lines in {args.lcov_path}', file=sys.stderr)
        return 1

    percent = hit / found * 100
    print(f'coverage-floor: {percent:.2f}% of {found} lines (floor {args.minimum:.2f}%)')
    if percent < args.minimum:
        print(
            f'coverage-floor: line coverage {percent:.2f}% is below the {args.minimum:.2f}% floor',
            file=sys.stderr,
        )
        return 1
    return 0


if __name__ == '__main__':
    sys.exit(main())
