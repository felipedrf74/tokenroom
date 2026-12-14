#!/usr/bin/env python3
import importlib.util
from pathlib import Path
import subprocess
import tempfile
import unittest

SPEC = importlib.util.spec_from_file_location("check_release_tag", Path(__file__).resolve().parents[1] / "check-release-tag.py")
CHECK = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(CHECK)


class ReleaseTagTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.git("init", "-q")

    def tearDown(self):
        self.tmp.cleanup()

    def git(self, *args):
        subprocess.run(
            ["git", "-c", "user.name=test", "-c", "user.email=test@example.invalid", "-c", "commit.gpgsign=false", *args],
            cwd=self.root, check=True, capture_output=True,
        )

    def commit_version(self, version, tag):
        (self.root / "Config").mkdir(exist_ok=True)
        (self.root / CHECK.VERSION_FILE).write_text(f"TOKENROOM_MAC_VERSION = {version}\nTOKENROOM_MAC_BUILD = 1\n\nTOKENROOM_MOBILE_VERSION = 1.0.0\n")
        self.git("add", "-A")
        self.git("commit", "-q", "-m", version)
        self.git("tag", tag)

    def test_tag_matching_version_file_passes(self):
        self.commit_version("2.6.10", "v2.6.10")
        self.assertEqual(CHECK.check("v2.6.10", self.root), [])

    def test_tag_ahead_of_version_file_names_the_file_to_bump(self):
        self.commit_version("2.6.10", "v2.6.11")
        errors = CHECK.check("v2.6.11", self.root)
        self.assertEqual(len(errors), 1)
        self.assertIn("TOKENROOM_MAC_VERSION = 2.6.10", errors[0])
        self.assertIn("bump TOKENROOM_MAC_VERSION to 2.6.11 in Config/Version.xcconfig", errors[0])

    def test_mobile_version_is_not_mistaken_for_the_mac_version(self):
        self.assertEqual(CHECK.declared_version("TOKENROOM_MOBILE_VERSION = 1.0.0\nTOKENROOM_MAC_VERSION = 2.0.0 // x\n"), "2.0.0")

    def test_unknown_tag_fails(self):
        self.commit_version("2.6.10", "v2.6.10")
        self.assertEqual(len(CHECK.check("v9.9.9", self.root)), 1)


if __name__ == "__main__":
    unittest.main()
