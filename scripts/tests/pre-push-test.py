#!/usr/bin/env python3
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

HOOK = Path(__file__).resolve().parents[1] / "pre-push.py"
ZERO = "0" * 40


class PushSnapshotTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.git("init")
        self.git("config", "user.name", "Fixture")
        self.git("config", "user.email", "fixture@example.invalid")
        (self.root / "README.md").write_text("Fixture\n")
        self.base = self.commit("base")
        self.git("update-ref", "refs/remotes/origin/main", self.base)

    def git(self, *args):
        return subprocess.check_output(["git", "-C", str(self.root), *args], stderr=subprocess.DEVNULL).decode().strip()

    def commit(self, message):
        self.git("add", "-A")
        self.git("commit", "-m", message)
        return self.git("rev-parse", "HEAD")

    def push(self, head, previous=ZERO):
        return subprocess.run([sys.executable, "-B", str(HOOK), "origin"], cwd=self.root,
                              input=f"refs/heads/task {head} refs/heads/task {previous}\n", text=True, capture_output=True)

    def test_invalid_committed_swift_cannot_hide_behind_a_fixed_worktree(self):
        source = self.root / "example.swift"
        source.write_text("let broken =\n")
        head = self.commit("broken")
        source.write_text("let fixed = 1\n")
        self.assertNotEqual(self.push(head).returncode, 0)

    def test_only_pushed_snapshot_is_checked(self):
        source = self.root / "example.swift"
        source.write_text("let value = 1\n")
        head = self.commit("valid")
        source.write_text("let broken =\n")
        result = self.push(head, self.base)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("1 changed Swift files parsed", result.stdout)

    def test_missing_remote_commit_expands_validation(self):
        (self.root / "example.swift").write_text("let broken =\n")
        self.assertNotEqual(self.push(self.commit("broken"), "f" * 40).returncode, 0)

    def test_whitespace_errors_block_and_deletion_has_no_source(self):
        (self.root / "README.md").write_text("Trailing space \n")
        self.assertNotEqual(self.push(self.commit("whitespace")).returncode, 0)
        self.assertEqual(self.push(ZERO, self.base).returncode, 0)

    def test_new_comment_blocks_and_existing_comment_passes(self):
        (self.root / "kept.swift").write_text("// old\nlet a = 1\n")
        base = self.commit("old comment")
        self.git("update-ref", "refs/remotes/origin/main", base)
        (self.root / "kept.swift").write_text("// old\nlet a = 2\n")
        ok = self.push(self.commit("edit code"), base)
        self.assertEqual(ok.returncode, 0, ok.stderr)
        (self.root / "kept.swift").write_text("// old\n// new\nlet a = 2\n")
        blocked = self.push(self.commit("add comment"), base)
        self.assertNotEqual(blocked.returncode, 0)
        self.assertIn("kept.swift:2", blocked.stderr)

    def test_missing_remote_main_skips_comment_check(self):
        self.git("update-ref", "-d", "refs/remotes/origin/main")
        (self.root / "note.swift").write_text("// note\nlet x = 1\n")
        result = self.push(self.commit("with comment"), self.base)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("skipping new-comment check", result.stdout)

    def test_filename_with_space_and_top_level_script_with_library(self):
        (self.root / "my file.swift").write_text("struct Box { let value = 1 }\n")
        (self.root / "script.swift").write_text("print(1)\n")
        result = self.push(self.commit("two files"), self.base)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("2 changed Swift files parsed", result.stdout)

    def test_one_bad_file_among_several_names_that_file(self):
        (self.root / "good_one.swift").write_text("let a = 1\n")
        (self.root / "bad_target.swift").write_text("let broken =\n")
        (self.root / "good_two.swift").write_text("let b = 2\n")
        result = self.push(self.commit("mixed"), self.base)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("bad_target.swift", result.stderr)


if __name__ == "__main__":
    unittest.main()
