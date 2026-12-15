#!/usr/bin/env python3
"""Shard Sources/DilatedCore and DilatedControl for Muter and combine the shard reports.

  muter_shards.py matrix --shards N   JSON for a GitHub Actions matrix
  muter_shards.py summary REPORT...   Markdown score, counts and survivors

Muter skips the `exclude` list of muter.conf.yml when --files-to-mutate is
given, so the exclusions live here too and the file list is built from the
tree on every run. Reports are Muter's `--format json` output. A missing,
unreadable or malformed report fails closed.
"""

import argparse
import json
import re
import sys
from pathlib import Path

SOURCE_DIRS = [Path("Sources/DilatedCore"), Path("Sources/DilatedControl")]
# Same exclusions as muter.conf.yml: these files spawn processes or open sockets, and
# their mutants mostly time out instead of failing a test.
EXCLUDED_FILES = {
    "Sources/DilatedCore/BoundedProcess.swift",
    "Sources/DilatedControl/LocalSocket.swift",
}

KILLED = {"failed", "runtimeError"}
SURVIVED = {"passed"}
# Muter 17 emits a synthetic record for a file no test covers. Every shard that
# lists the file reports it, and it is not a mutant that was built or run.
NO_COVERAGE = "noCoverage"
SHARD_REPORT = re.compile(r"^shard-(\d+)\.json$")


class ReportError(ValueError):
    pass


def core_files(root):
    """Return (path, line_count) for every mutable source file, sorted by path."""
    found = []
    for source_dir in SOURCE_DIRS:
        for path in sorted((root / source_dir).rglob("*.swift")):
            relative = source_dir / path.relative_to(root / source_dir)
            if str(relative) in EXCLUDED_FILES:
                continue
            found.append((relative, len(path.read_text("utf-8").splitlines())))
    return found


def split(files, shards):
    """Greedy longest-first split by line count, a stand-in for mutant count."""
    if shards < 1:
        raise ValueError("shards must be at least 1")
    shards = min(shards, len(files))
    bins = [{"lines": 0, "files": []} for _ in range(shards)]
    for path, lines in sorted(files, key=lambda item: (-item[1], str(item[0]))):
        target = min(bins, key=lambda entry: (entry["lines"], len(entry["files"])))
        target["lines"] += lines
        target["files"].append(str(path))
    return [
        {"shard": index + 1, "files": ",".join(sorted(entry["files"]))}
        for index, entry in enumerate(bins)
    ]


def load_report(path):
    try:
        report = json.loads(Path(path).read_text("utf-8"))
        files = report["fileReports"]
        if not isinstance(files, list):
            raise TypeError("fileReports must be a list")
        for file_report in files:
            file_report["fileName"]
            operators = file_report["appliedOperators"]
            if not isinstance(operators, list):
                raise TypeError(
                    f"appliedOperators must be a list in {file_report['fileName']}"
                )
            for applied in operators:
                applied["testSuiteOutcome"]
                applied["mutationPoint"]["position"]["line"]
    except (OSError, ValueError, KeyError, TypeError) as error:
        raise ReportError(f"{path}: not a Muter JSON report ({error})") from error
    return files


def score(killed, build_errors, total):
    """Muter's own formula: killed over every mutant that built."""
    built = total - build_errors
    return 0.0 if built <= 0 else 100.0 * killed / built


def check_shards(report_paths, expected):
    """Require exactly shard-1.json .. shard-N.json, each given once."""
    found = []
    for path in report_paths:
        match = SHARD_REPORT.match(Path(path).name)
        if not match:
            raise ReportError(f"{path}: not named shard-<n>.json")
        found.append(int(match.group(1)))
    wanted = set(range(1, expected + 1))
    missing = sorted(wanted - set(found))
    extra = sorted(set(found) - wanted)
    duplicate = sorted({n for n in found if found.count(n) > 1})
    if missing or extra or duplicate:
        raise ReportError(
            f"expected shards 1..{expected}: missing {missing}, unexpected {extra}, "
            f"duplicated {duplicate}"
        )


def file_key(file_report):
    """Identify a file by its full path, not the basename Muter puts in fileName.

    The path is cut at the last Sources directory so shards built on different
    checkouts agree. A report with no mutants has no path and keeps its fileName.
    """
    for item in file_report["appliedOperators"]:
        path = item["mutationPoint"].get("filePath")
        if isinstance(path, str) and path:
            parts = Path(path).parts
            if "Sources" in parts:
                index = len(parts) - 1 - parts[::-1].index("Sources")
                return "/".join(parts[index:])
            return path
    return file_report["fileName"]


def display_names(keys):
    """Basename when it is unique, the repo-relative path when two files share one."""
    counts = {}
    for key in keys:
        counts[Path(key).name] = counts.get(Path(key).name, 0) + 1
    return {key: Path(key).name if counts[Path(key).name] == 1 else key for key in keys}


def summarize(report_paths, expected_shards=None):
    if not report_paths:
        raise ReportError("no Muter reports were given")
    if expected_shards is not None:
        check_shards(report_paths, expected_shards)
    files = {}
    for path in report_paths:
        for file_report in load_report(path):
            files.setdefault(file_key(file_report), []).extend(
                file_report["appliedOperators"]
            )

    rows = []
    survivors = {}
    uncovered = {}
    totals = {"total": 0, "killed": 0, "survived": 0, "build": 0, "other": 0}
    names = display_names(files)
    for key in sorted(files):
        name = names[key]
        # Deduplicate the synthetic records, which repeat across shards.
        uncovered_records = {
            (
                item["mutationPoint"]["position"]["line"],
                item["mutationPoint"].get("mutationOperatorId", "?"),
            )
            for item in files[key]
            if item["testSuiteOutcome"] == NO_COVERAGE
        }
        if uncovered_records:
            uncovered[name] = len(uncovered_records)
        applied = [item for item in files[key] if item["testSuiteOutcome"] != NO_COVERAGE]
        if not applied:
            continue
        outcomes = [item["testSuiteOutcome"] for item in applied]
        row = {
            "file": name,
            "total": len(outcomes),
            "killed": sum(outcome in KILLED for outcome in outcomes),
            "survived": sum(outcome in SURVIVED for outcome in outcomes),
            "build": outcomes.count("buildError"),
        }
        row["other"] = row["total"] - row["killed"] - row["survived"] - row["build"]
        row["score"] = score(row["killed"], row["build"], row["total"])
        rows.append(row)
        for key in totals:
            totals[key] += row[key]
        survivors[name] = sorted(
            (
                item["mutationPoint"]["position"]["line"],
                item["mutationPoint"].get("mutationOperatorId", "?"),
                item.get("mutationSnapshot", {}).get("before", ""),
                item.get("mutationSnapshot", {}).get("after", ""),
            )
            for item in applied
            if item["testSuiteOutcome"] in SURVIVED
        )
    totals["score"] = score(totals["killed"], totals["build"], totals["total"])
    totals["uncovered"] = sum(uncovered.values())
    return rows, survivors, totals, uncovered


def code(text):
    return "`" + text.replace("`", "'").replace("\n", " ").strip() + "`"


def render(rows, survivors, totals, uncovered):
    lines = [
        "## Muter mutation score",
        "",
        f"**{totals['score']:.1f}%** killed {totals['killed']} of "
        f"{totals['total'] - totals['build']} built mutants. "
        f"Survived {totals['survived']}, build errors {totals['build']}, "
        f"timed out or skipped {totals['other']}.",
        "",
        "| File | Mutants | Killed | Survived | Build errors | Other | Score |",
        "| --- | ---: | ---: | ---: | ---: | ---: | ---: |",
    ]
    for row in rows:
        lines.append(
            f"| {row['file']} | {row['total']} | {row['killed']} | {row['survived']} "
            f"| {row['build']} | {row['other']} | {row['score']:.1f}% |"
        )
    lines += ["", "### Survivors", ""]
    any_survivor = False
    for name in sorted(survivors):
        if not survivors[name]:
            continue
        any_survivor = True
        lines += [f"<details><summary>{name} ({len(survivors[name])})</summary>", ""]
        for line, operator, before, after in survivors[name]:
            change = f": {code(before)} to {code(after)}" if before or after else ""
            lines.append(f"- line {line}, {operator}{change}")
        lines += ["", "</details>", ""]
    if not any_survivor:
        lines += ["No mutant survived.", ""]
    if uncovered:
        lines += [
            "### No test coverage",
            "",
            "These mutants have no test coverage, so they are not counted in the score. "
            "The number is how many each file has.",
            "",
        ]
        lines += [f"- {name} ({uncovered[name]})" for name in sorted(uncovered)]
        lines.append("")
    return "\n".join(lines)


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    commands = parser.add_subparsers(dest="command", required=True)
    matrix = commands.add_parser("matrix")
    matrix.add_argument("--shards", type=int, required=True)
    matrix.add_argument("--root", type=Path, default=Path("."))
    summary = commands.add_parser("summary")
    summary.add_argument("reports", nargs="+", type=Path)
    summary.add_argument(
        "--expect-shards",
        type=int,
        help="fail unless exactly shard-1.json .. shard-N.json are given",
    )
    args = parser.parse_args(argv)

    try:
        if args.command == "matrix":
            files = core_files(args.root)
            if not files:
                raise ValueError(f"no Swift files under {args.root}")
            print(json.dumps({"include": split(files, args.shards)}, separators=(",", ":")))
        else:
            print(render(*summarize(args.reports, args.expect_shards)))
    except (ValueError, ReportError) as error:
        print(f"FAIL: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
