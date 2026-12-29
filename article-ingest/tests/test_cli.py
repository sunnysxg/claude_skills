"""Check the public command surface without connecting to the vault."""
from pathlib import Path
import subprocess
import sys
import unittest


SCRIPT = Path(__file__).parents[1] / "scripts/article_ingest.py"


class CommandTests(unittest.TestCase):
    def test_help_lists_active_commands_without_rules(self):
        help_text = subprocess.check_output([sys.executable, "-B", SCRIPT, "--help"], encoding="utf-8")
        self.assertNotIn("rules", help_text)
        for command in ("ingest", "resume", "transcribe", "review", "fetch", "images",
                        "assemble", "write", "lookup", "doctor", "proxy"):
            self.assertRegex(help_text, rf"(?m)^  {command}\s")

    def test_rules_is_rejected_by_parser(self):
        result = subprocess.run([sys.executable, "-B", SCRIPT, "rules", "--help"], capture_output=True)
        self.assertEqual(result.returncode, 2)
        self.assertIn(b"rules", result.stderr)
