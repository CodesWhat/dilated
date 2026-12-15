#!/usr/bin/env python3
"""Fail when total Sources/ line coverage in an lcov file is below the floor."""
import argparse
from fractions import Fraction
from pathlib import Path
import sys

FLOOR = 80.0


def totals(text):
    """Return (found, hit) over unique (source file, line) keys using DA: lines only.

    llvm-cov emits one record per source file per object, and its LF/LH summaries can
    count a line more than once, so they are ignored. A line counts once per file, and
    is covered if any record hit it.
    """
    hits = {}
    source = None
    for line in text.splitlines():
        line = line.strip()
        if line.startswith('SF:'):
            source = line[3:]
        elif line.startswith('DA:'):
            if source is None:
                raise ValueError(f'DA line outside an SF record: {line}')
            fields = line[3:].split(',')
            if len(fields) < 2:
                raise ValueError(f'bad DA line: {line}')
            key = (source, int(fields[0]))
            hits[key] = max(hits.get(key, 0), int(fields[1]))
        elif line == 'end_of_record':
            source = None
    return len(hits), sum(1 for count in hits.values() if count > 0)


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
    # Compare exactly: 29/50 against a 58 floor is 58 on paper but 57.999... as a float.
    below = Fraction(hit * 100, found) < Fraction(str(args.minimum))
    print(f'coverage-floor: {percent:.2f}% of {found} lines (floor {args.minimum:.2f}%)')
    if below:
        print(
            f'coverage-floor: line coverage {percent:.2f}% is below the {args.minimum:.2f}% floor',
            file=sys.stderr,
        )
        return 1
    return 0


if __name__ == '__main__':
    sys.exit(main())
