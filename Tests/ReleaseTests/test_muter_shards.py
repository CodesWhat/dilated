import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SCRIPT = ROOT / "scripts/muter_shards.py"


def applied(line, outcome, path="/tmp/x/Sources/DilatedCore/A.swift"):
    return {
        "mutationPoint": {
            "mutationOperatorId": "RelationalOperatorReplacement",
            "filePath": path,
            "position": {"line": line, "column": 1, "utf8Offset": 0},
        },
        "mutationSnapshot": {"before": "a < b", "after": "a > b", "description": "x"},
        "testSuiteOutcome": outcome,
    }


def source_path(name):
    return f"/tmp/x/Sources/DilatedCore/{name}"


def report(name, outcomes):
    return {
        "globalMutationScore": 0,
        "fileReports": [
            {
                "fileName": name,
                "mutationScore": 0,
                "appliedOperators": [
                    applied(i + 1, o, source_path(name)) for i, o in enumerate(outcomes)
                ],
            }
        ],
    }


class MuterShardTests(unittest.TestCase):
    def setUp(self):
        self.scratch = tempfile.TemporaryDirectory()
        self.addCleanup(self.scratch.cleanup)
        self.root = Path(self.scratch.name)

    def run_script(self, *args):
        return subprocess.run(
            [sys.executable, "-I", str(SCRIPT), *args], capture_output=True, text=True
        )

    def write_sources(self, core, control):
        for directory, sizes in (("DilatedCore", core), ("DilatedControl", control)):
            folder = self.root / "Sources" / directory
            folder.mkdir(parents=True)
            for name, lines in sizes.items():
                (folder / name).write_text("let x = 1\n" * lines)

    def test_matrix_covers_every_file_once_and_balances(self):
        self.write_sources(
            {"A.swift": 100, "B.swift": 60, "BoundedProcess.swift": 500},
            {"C.swift": 50, "D.swift": 40, "LocalSocket.swift": 500},
        )
        result = self.run_script("matrix", "--shards", "2", "--root", str(self.root))
        self.assertEqual(result.returncode, 0, result.stderr)
        include = json.loads(result.stdout)["include"]
        listed = [f for entry in include for f in entry["files"].split(",")]
        self.assertEqual(
            sorted(listed),
            [
                "Sources/DilatedControl/C.swift",
                "Sources/DilatedControl/D.swift",
                "Sources/DilatedCore/A.swift",
                "Sources/DilatedCore/B.swift",
            ],
        )
        self.assertEqual([e["shard"] for e in include], [1, 2])
        self.assertEqual(
            include[0]["files"],
            "Sources/DilatedControl/D.swift,Sources/DilatedCore/A.swift",
        )

    def test_matrix_never_makes_more_shards_than_files(self):
        self.write_sources({"A.swift": 10, "B.swift": 10}, {})
        result = self.run_script("matrix", "--shards", "8", "--root", str(self.root))
        self.assertEqual(len(json.loads(result.stdout)["include"]), 2)

    def test_matrix_fails_without_sources(self):
        result = self.run_script("matrix", "--shards", "2", "--root", str(self.root))
        self.assertNotEqual(result.returncode, 0)

    def test_matrix_on_the_real_tree_lists_core_and_control_without_exclusions(self):
        result = self.run_script("matrix", "--shards", "8", "--root", str(ROOT))
        self.assertEqual(result.returncode, 0, result.stderr)
        listed = [
            f for entry in json.loads(result.stdout)["include"] for f in entry["files"].split(",")
        ]
        self.assertIn("Sources/DilatedCore/WakeEngine.swift", listed)
        self.assertIn("Sources/DilatedControl/Protocol.swift", listed)
        self.assertNotIn("Sources/DilatedCore/BoundedProcess.swift", listed)
        self.assertNotIn("Sources/DilatedControl/LocalSocket.swift", listed)
        self.assertEqual(len(listed), len(set(listed)))

    def test_summary_scores_and_lists_survivors_across_shards(self):
        first = self.root / "one.json"
        second = self.root / "two.json"
        first.write_text(json.dumps(report("A.swift", ["failed", "passed", "buildError"])))
        second.write_text(json.dumps(report("B.swift", ["runtimeError", "failed", "timeout"])))
        result = self.run_script("summary", str(first), str(second))
        self.assertEqual(result.returncode, 0, result.stderr)
        # 3 killed of 5 built mutants.
        self.assertIn("**60.0%** killed 3 of 5 built mutants", result.stdout)
        self.assertIn("| A.swift | 3 | 1 | 1 | 1 | 0 | 50.0% |", result.stdout)
        self.assertIn("| B.swift | 3 | 2 | 0 | 0 | 1 | 66.7% |", result.stdout)
        self.assertIn("- line 2, RelationalOperatorReplacement: `a < b` to `a > b`", result.stdout)

    def test_summary_excludes_no_coverage_and_dedupes_it_across_shards(self):
        paths = []
        for shard in range(1, 9):
            path = self.root / f"shard-{shard}.json"
            body = report("A.swift", ["failed"])
            body["fileReports"].append(
                {
                    "fileName": "Uncovered.swift",
                    "mutationScore": 0,
                    "appliedOperators": [applied(7, "noCoverage", source_path("Uncovered.swift"))],
                }
            )
            path.write_text(json.dumps(body))
            paths.append(str(path))
        result = self.run_script("summary", "--expect-shards", "8", *paths)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("**100.0%** killed 8 of 8 built mutants", result.stdout)
        self.assertIn("| A.swift | 8 | 8 | 0 | 0 | 0 | 100.0% |", result.stdout)
        self.assertNotIn("| Uncovered.swift", result.stdout)
        self.assertIn("### No test coverage", result.stdout)
        self.assertEqual(result.stdout.count("- Uncovered.swift (1)"), 1)

    def test_summary_no_coverage_mixed_with_real_mutants_stays_out_of_the_score(self):
        path = self.root / "shard-1.json"
        path.write_text(json.dumps(report("A.swift", ["failed", "noCoverage", "passed"])))
        result = self.run_script("summary", str(path))
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("| A.swift | 2 | 1 | 1 | 0 | 0 | 50.0% |", result.stdout)
        self.assertIn("- A.swift (1)", result.stdout)

    def test_summary_keeps_same_basename_files_in_different_directories_apart(self):
        core = "/tmp/x/Sources/DilatedCore/Foo.swift"
        control = "/runner/work/Sources/DilatedControl/Foo.swift"
        body = {
            "fileReports": [
                {
                    "fileName": "Foo.swift",
                    "appliedOperators": [
                        applied(1, "failed", core),
                        applied(2, "passed", core),
                        applied(3, "noCoverage", core),
                    ],
                },
                {
                    "fileName": "Foo.swift",
                    "appliedOperators": [
                        applied(1, "failed", control),
                        applied(2, "noCoverage", control),
                        applied(3, "noCoverage", control),
                    ],
                },
            ]
        }
        path = self.root / "shard-1.json"
        path.write_text(json.dumps(body))
        result = self.run_script("summary", str(path))
        self.assertEqual(result.returncode, 0, result.stderr)
        out = result.stdout
        self.assertIn("| Sources/DilatedCore/Foo.swift | 2 | 1 | 1 | 0 | 0 | 50.0% |", out)
        self.assertIn("| Sources/DilatedControl/Foo.swift | 1 | 1 | 0 | 0 | 0 | 100.0% |", out)
        self.assertIn("<summary>Sources/DilatedCore/Foo.swift (1)</summary>", out)
        self.assertNotIn("<summary>Sources/DilatedControl/Foo.swift", out)
        self.assertIn("- Sources/DilatedCore/Foo.swift (1)", out)
        self.assertIn("- Sources/DilatedControl/Foo.swift (2)", out)

    def test_summary_same_file_from_different_checkouts_merges(self):
        for shard, root in ((1, "/home/a"), (2, "/Users/b")):
            body = {
                "fileReports": [
                    {
                        "fileName": "A.swift",
                        "appliedOperators": [
                            applied(shard, "failed", f"{root}/Sources/DilatedCore/A.swift")
                        ],
                    }
                ]
            }
            (self.root / f"shard-{shard}.json").write_text(json.dumps(body))
        result = self.run_script(
            "summary", str(self.root / "shard-1.json"), str(self.root / "shard-2.json")
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("| A.swift | 2 | 2 | 0 | 0 | 0 | 100.0% |", result.stdout)

    def test_summary_coverage_note_does_not_claim_whole_files_are_unscored(self):
        path = self.root / "shard-1.json"
        path.write_text(json.dumps(report("A.swift", ["failed", "noCoverage"])))
        result = self.run_script("summary", str(path))
        self.assertIn("These mutants have no test coverage, so they are not counted", result.stdout)
        self.assertNotIn("not in the score", result.stdout)
        self.assertNotIn("reaches these files", result.stdout)

    def test_summary_requires_every_planned_shard(self):
        paths = []
        for shard in (1, 3):
            path = self.root / f"shard-{shard}.json"
            path.write_text(json.dumps(report("A.swift", ["failed"])))
            paths.append(str(path))
        result = self.run_script("summary", "--expect-shards", "3", *paths)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("missing [2]", result.stderr)
        ok = self.run_script("summary", "--expect-shards", "2", *paths)
        self.assertNotEqual(ok.returncode, 0)
        self.assertIn("unexpected [3]", ok.stderr)

    def test_summary_rejects_duplicate_and_misnamed_shard_reports(self):
        first = self.root / "shard-1.json"
        first.write_text(json.dumps(report("A.swift", ["failed"])))
        duplicate = self.run_script("summary", "--expect-shards", "1", str(first), str(first))
        self.assertNotEqual(duplicate.returncode, 0)
        self.assertIn("duplicated [1]", duplicate.stderr)
        other = self.root / "other.json"
        other.write_text(json.dumps(report("A.swift", ["failed"])))
        misnamed = self.run_script("summary", "--expect-shards", "1", str(other))
        self.assertNotEqual(misnamed.returncode, 0)

    def test_summary_fails_closed_on_bad_input(self):
        bad = self.root / "bad.json"
        bad.write_text("{")
        for args in ([str(bad)], [str(self.root / "missing.json")]):
            self.assertNotEqual(self.run_script("summary", *args).returncode, 0)
        wrong = self.root / "wrong.json"
        wrong.write_text(json.dumps({"fileReports": [{"fileName": "A.swift"}]}))
        self.assertNotEqual(self.run_script("summary", str(wrong)).returncode, 0)

    def test_summary_rejects_wrong_typed_containers(self):
        cases = {
            "files.json": {"fileReports": {}},
            "ops.json": {"fileReports": [{"fileName": "A.swift", "appliedOperators": {}}]},
            "ops_str.json": {"fileReports": [{"fileName": "A.swift", "appliedOperators": "x"}]},
        }
        for name, body in cases.items():
            path = self.root / name
            path.write_text(json.dumps(body))
            result = self.run_script("summary", str(path))
            self.assertNotEqual(result.returncode, 0, name)
            self.assertIn("must be a list", result.stderr, name)

    def test_summary_accepts_empty_lists(self):
        path = self.root / "empty.json"
        path.write_text(json.dumps({"fileReports": []}))
        self.assertEqual(self.run_script("summary", str(path)).returncode, 0)
        path.write_text(json.dumps(
            {"fileReports": [{"fileName": "A.swift", "appliedOperators": []}]}))
        self.assertEqual(self.run_script("summary", str(path)).returncode, 0)


if __name__ == "__main__":
    unittest.main()
