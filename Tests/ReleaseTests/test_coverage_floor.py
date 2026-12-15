import contextlib
import importlib.util
import io
from pathlib import Path
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
SCRIPT = ROOT / 'scripts/coverage-floor.py'
spec = importlib.util.spec_from_file_location('coverage_floor', SCRIPT)
floor = importlib.util.module_from_spec(spec)
spec.loader.exec_module(floor)


def record(path, lines, summary=None):
    """lines is a list of (line number, hits); summary is an optional (LF, LH) pair."""
    out = f'SF:{path}\n'
    for number, hits in lines:
        out += f'DA:{number},{hits}\n'
    if summary:
        out += f'LF:{summary[0]}\nLH:{summary[1]}\n'
    return out + 'end_of_record\n'


def spread(path, found, hit, start=1):
    return record(path, [(start + i, 1 if i < hit else 0) for i in range(found)])


class CoverageFloorTests(unittest.TestCase):
    def run_floor(self, content, *extra):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / 'lcov.info'
            if content is not None:
                path.write_text(content)
            out, err = io.StringIO(), io.StringIO()
            with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
                code = floor.main([str(path), *extra])
            return code, out.getvalue(), err.getvalue()

    def test_above_floor_passes(self):
        code, out, _ = self.run_floor(spread('Sources/A.swift', 100, 83))
        self.assertEqual(code, 0)
        self.assertEqual(out.strip(), 'coverage-floor: 83.00% of 100 lines (floor 80.00%)')

    def test_below_floor_fails(self):
        code, out, err = self.run_floor(spread('Sources/A.swift', 100, 79))
        self.assertEqual(code, 1)
        self.assertIn('79.00%', out)
        self.assertIn('below the 80.00% floor', err)

    def test_exactly_at_floor_passes(self):
        code, _, _ = self.run_floor(spread('Sources/A.swift', 100, 80))
        self.assertEqual(code, 0)

    def test_exactly_at_fractional_boundary_passes(self):
        # 29/50 is exactly 58%, but 29 / 50 * 100 is 57.999... as a float.
        code, _, _ = self.run_floor(spread('Sources/A.swift', 50, 29), '--minimum', '58')
        self.assertEqual(code, 0)

    def test_minimum_override(self):
        content = spread('Sources/A.swift', 100, 85)
        self.assertEqual(self.run_floor(content, '--minimum', '90')[0], 1)
        self.assertEqual(self.run_floor(content, '--minimum', '85')[0], 0)

    def test_missing_file_fails(self):
        code, _, err = self.run_floor(None)
        self.assertEqual(code, 1)
        self.assertIn('cannot read', err)

    def test_empty_file_fails(self):
        code, _, err = self.run_floor('')
        self.assertEqual(code, 1)
        self.assertIn('no instrumented lines', err)

    def test_zero_lines_fails(self):
        code, _, err = self.run_floor(record('Sources/A.swift', [], summary=(0, 0)))
        self.assertEqual(code, 1)
        self.assertIn('no instrumented lines', err)

    def test_multiple_files_are_summed(self):
        content = spread('Sources/A.swift', 10, 10) + spread('Sources/B.swift', 90, 70)
        code, out, _ = self.run_floor(content)
        self.assertEqual(code, 0)
        self.assertIn('80.00% of 100 lines', out)

    def test_da_lines_win_over_lf_lh(self):
        content = record('Sources/A.swift', [(1, 1), (2, 0), (3, 0), (4, 0)], summary=(100, 100))
        code, out, _ = self.run_floor(content)
        self.assertEqual(code, 1)
        self.assertIn('25.00% of 4 lines', out)

    def test_same_file_overlapping_lines_count_once_and_covered(self):
        content = record('Sources/A.swift', [(1, 0), (2, 0)]) + record('Sources/A.swift', [(1, 5), (2, 0)])
        code, out, _ = self.run_floor(content, '--minimum', '50')
        self.assertEqual(code, 0)
        self.assertIn('50.00% of 2 lines', out)

    def test_same_file_disjoint_lines_are_unioned(self):
        content = record('Sources/A.swift', [(1, 1), (2, 1)]) + record('Sources/A.swift', [(3, 0), (4, 1)])
        code, out, _ = self.run_floor(content, '--minimum', '70')
        self.assertEqual(code, 0)
        self.assertIn('75.00% of 4 lines', out)

    def test_same_line_in_different_files_are_distinct(self):
        content = record('Sources/A.swift', [(1, 1)]) + record('Sources/B.swift', [(1, 0)])
        self.assertIn('50.00% of 2 lines', self.run_floor(content, '--minimum', '0')[1])

    def test_summing_lf_lh_would_pass_but_unique_da_fails(self):
        # Two records for one file: LF/LH sum to 170/200 (85%), but the unique lines are 2/10.
        first = record('Sources/A.swift', [(i, 1 if i <= 2 else 0) for i in range(1, 11)], summary=(100, 90))
        second = record('Sources/A.swift', [(i, 0) for i in range(1, 11)], summary=(100, 80))
        code, out, err = self.run_floor(first + second)
        self.assertEqual(code, 1)
        self.assertIn('20.00% of 10 lines', out)
        self.assertIn('below the 80.00% floor', err)

    def test_checksum_field_is_accepted(self):
        code, out, _ = self.run_floor('SF:Sources/A.swift\nDA:1,2,abc\nend_of_record\n')
        self.assertEqual(code, 0)
        self.assertIn('100.00% of 1 lines', out)

    def test_malformed_data_fails(self):
        code, _, err = self.run_floor('SF:a\nDA:abc,1\nend_of_record\n')
        self.assertEqual(code, 1)
        self.assertIn('malformed', err)
        code, _, err = self.run_floor('SF:a\nDA:7\nend_of_record\n')
        self.assertEqual(code, 1)
        self.assertIn('malformed', err)

    def test_da_before_any_sf_fails(self):
        code, _, err = self.run_floor('DA:1,1\nSF:Sources/A.swift\nDA:2,1\nend_of_record\n')
        self.assertEqual(code, 1)
        self.assertIn('malformed', err)

    def test_da_after_end_of_record_without_sf_fails(self):
        code, _, err = self.run_floor('SF:Sources/A.swift\nDA:1,1\nend_of_record\nDA:2,1\n')
        self.assertEqual(code, 1)
        self.assertIn('malformed', err)


if __name__ == '__main__':
    unittest.main()
