import contextlib
import io
import sys
import tempfile
import unittest
from pathlib import Path

from golden import run


class GoldenTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.path = self.root / "scenario_filetest.gno"
        self.original = b'package main\nfunc main(cur realm) {}\n// Output:\n// before\n'
        self.path.write_bytes(self.original)

    def update(self, source, exit_code=0):
        command = [
            sys.executable,
            "-c",
            "import pathlib, sys; pathlib.Path(sys.argv[1]).write_bytes(sys.argv[2].encode()); "
            "sys.exit(int(sys.argv[3]))",
            str(self.path),
            source,
            str(exit_code),
        ]
        with contextlib.redirect_stderr(io.StringIO()):
            return run(self.root, command)

    def test_runtime_panic_cannot_be_accepted_as_a_golden(self):
        result = self.update(
            'package main\nfunc main(cur realm) {}\n// Output:\n// partial\n'
            '// Error:\n// runtime error: nil pointer dereference\n'
        )
        self.assertEqual(1, result)
        self.assertEqual(self.original, self.path.read_bytes())

    def test_other_updated_files_are_restored_when_one_scenario_panics(self):
        other = self.root / "other_filetest.gno"
        other.write_bytes(self.original)
        command = [
            sys.executable,
            "-c",
            "import pathlib, sys; root = pathlib.Path(sys.argv[1]); "
            "(root / 'other_filetest.gno').write_text('package main\\n// Output:\\n// changed\\n'); "
            "(root / 'scenario_filetest.gno').write_text('package main\\n// Error:\\n// unauthorized\\n')",
            str(self.root),
        ]
        with contextlib.redirect_stderr(io.StringIO()):
            self.assertEqual(1, run(self.root, command))
        self.assertEqual(self.original, self.path.read_bytes())
        self.assertEqual(self.original, other.read_bytes())

    def test_nonzero_update_restores_previous_output(self):
        self.assertEqual(1, self.update('package main\n// Output:\n// incomplete\n', 1))
        self.assertEqual(self.original, self.path.read_bytes())

    def test_successful_output_update_is_kept(self):
        source = 'package main\n// Output:\n// [EXPECT] abort contains="[LIMIT-010]"\n'
        self.assertEqual(0, self.update(source))
        self.assertEqual(source, self.path.read_text())

    def test_check_rejects_existing_error_goldens_in_nested_modules(self):
        nested = self.root / "nested"
        nested.mkdir()
        path = nested / "hidden_filetest.gno"
        path.write_text('package main\n// Error:\n// unauthorized\n')
        with contextlib.redirect_stderr(io.StringIO()):
            self.assertEqual(1, run(self.root, []))

    def test_existing_early_termination_directives_are_rejected(self):
        for directive in ["Stacktrace", "TypeCheckError"]:
            with self.subTest(directive=directive):
                self.path.write_text(f'package main\n// {directive}:\n// unexpected failure\n')
                with contextlib.redirect_stderr(io.StringIO()):
                    self.assertEqual(1, run(self.root, []))


if __name__ == "__main__":
    unittest.main()
