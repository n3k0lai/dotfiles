import os
import subprocess
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parent.parent / "scripts" / "lint-scripts.sh"

GOOD_SH = "#!/usr/bin/env bash\necho good\n"
BROKEN_SH = "if [ -f /tmp/x ]; then\n  echo broken\n"
GOOD_PY = "print('good')\n"
BROKEN_PY = "def broken(:\n    pass\n"


class LintScriptsTest(unittest.TestCase):
    def make_repo(self, files):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        root = Path(tmp.name)
        subprocess.run(["git", "init", "-q"], cwd=root, check=True)
        for name, content in files.items():
            path = root / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(content)
            subprocess.run(["git", "add", name], cwd=root, check=True)
        return root

    def run_lint(self, root):
        return subprocess.run(
            ["bash", str(SCRIPT)],
            cwd=root,
            capture_output=True,
            text=True,
        )

    def test_reports_broken_files(self):
        root = self.make_repo(
            {
                "good.sh": GOOD_SH,
                "broken.sh": BROKEN_SH,
                "good.py": GOOD_PY,
                "broken.py": BROKEN_PY,
            }
        )
        result = self.run_lint(root)
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertIn("FAIL broken.sh:", result.stdout)
        self.assertIn("FAIL broken.py:", result.stdout)
        self.assertIn("checked 4 files, 2 failed", result.stdout)

    def test_passes_with_good_files(self):
        root = self.make_repo({"good.sh": GOOD_SH, "good.py": GOOD_PY})
        result = self.run_lint(root)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("checked 2 files, 0 failed", result.stdout)


if __name__ == "__main__":
    unittest.main()
