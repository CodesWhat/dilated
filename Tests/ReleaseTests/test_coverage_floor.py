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


def record(path, found, hit):
    return f'SF:{path}\nLF:{found}\nLH:{hit}\nend_of_record\n'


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
        code, out, _ = self.run_floor(record('Sources/A.swift', 100, 83))
        self.assertEqual(code, 0)
        self.assertEqual(out.strip(), 'coverage-floor: 83.00% of 100 lines (floor 80.00%)')

    def test_below_floor_fails(self):
        code, out, err = self.run_floor(record('Sources/A.swift', 100, 79))
        self.assertEqual(code, 1)
        self.assertIn('79.00%', out)
        self.assertIn('below the 80.00% floor', err)

    def test_exactly_at_floor_passes(self):
        code, _, _ = self.run_floor(record('Sources/A.swift', 100, 80))
        self.assertEqual(code, 0)

    def test_minimum_override(self):
        content = record('Sources/A.swift', 100, 85)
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
        code, _, err = self.run_floor(record('Sources/A.swift', 0, 0))
        self.assertEqual(code, 1)
        self.assertIn('no instrumented lines', err)

    def test_multiple_records_are_summed(self):
        content = record('Sources/A.swift', 10, 10) + record('Sources/B.swift', 90, 70)
        code, out, _ = self.run_floor(content)
        self.assertEqual(code, 0)
        self.assertIn('80.00% of 100 lines', out)

    def test_falls_back_to_da_lines(self):
        content = 'SF:Sources/A.swift\nDA:1,3\nDA:2,0\nDA:3,1\nDA:4,0\nend_of_record\n'
        code, out, _ = self.run_floor(content, '--minimum', '50')
        self.assertEqual(code, 0)
        self.assertIn('50.00% of 4 lines', out)

    def test_malformed_data_fails(self):
        code, _, err = self.run_floor('SF:a\nLF:abc\nend_of_record\n')
        self.assertEqual(code, 1)
        self.assertIn('malformed', err)


if __name__ == '__main__':
    unittest.main()
