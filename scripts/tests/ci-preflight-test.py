#!/usr/bin/env python3
import importlib.util
import subprocess
from pathlib import Path
import tempfile
import unittest

SPEC = importlib.util.spec_from_file_location("ci_preflight", Path(__file__).resolve().parents[1] / "ci-preflight.py")
PREFLIGHT = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(PREFLIGHT)


class PreflightTests(unittest.TestCase):
    def test_repo_passes_with_zero_false_positives(self):
        repo = Path(__file__).resolve().parents[2]
        errors = PREFLIGHT.run_preflight(repo)
        self.assertEqual(errors, [], f"Current repo must pass preflight cleanly: {errors}")

    def test_watch_context_errors_are_never_swallowed(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "TokenroomWatch").mkdir()
            (root / "TokenroomTests").mkdir()
            (root / "Shared" / "APIKeys").mkdir(parents=True)
            (root / "Shared" / "APIKeys" / "PhoneConnect.swift").write_text(
                "static let productionAllowlist: Set<Provider> = [.openai]\n", encoding="utf-8"
            )
            (root / "TokenroomWatch" / "Link.swift").write_text(
                "func a(_ session: WCSession) {\n"
                "    try? session.updateApplicationContext(context)\n"
                "    _ = try! WCSession.default.updateApplicationContext([:])\n"
                "    do { try session.updateApplicationContext(context) } catch { log(error) }\n"
                '    let s = "try? session.updateApplicationContext(x)"\n'
                "}\n",
                encoding="utf-8",
            )
            (root / "TokenroomTests" / "LinkTests.swift").write_text(
                "try? session.updateApplicationContext(context)\n", encoding="utf-8"
            )
            errors = PREFLIGHT.check_static_p0_invariants(
                root, ["Shared/APIKeys/PhoneConnect.swift", "TokenroomWatch/Link.swift", "TokenroomTests/LinkTests.swift"]
            )
            self.assertEqual([e.split(": ", 1)[0] for e in errors], ["TokenroomWatch/Link.swift:2", "TokenroomWatch/Link.swift:3"], errors)
            self.assertIn("TokenroomWatch/WatchStore.swift", errors[0])

    def test_pbxproj_blocks_signing_settings(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            pbx = root / "Tokenroom.xcodeproj" / "project.pbxproj"
            pbx.parent.mkdir(parents=True)
            pbx.write_text("DEVELOPMENT_TEAM = ABCDE12345;\nCODE_SIGN_STYLE = Automatic;\n", encoding="utf-8")
            errors = PREFLIGHT.check_pbxproj(root)
            self.assertEqual(len(errors), 2)

    def test_home_paths_are_blocked_in_docs_and_agent_skills(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            for name in ("docs/release.md", ".grok/skills/x/SKILL.md", "TokenroomTests/PathTests.swift"):
                (root / name).parent.mkdir(parents=True, exist_ok=True)
                (root / name).write_text("Checkout: `/Users/someone/Developer/tokenroom`\n", encoding="utf-8")
            errors = PREFLIGHT.check_secrets_and_pii(
                root, ["docs/release.md", ".grok/skills/x/SKILL.md", "TokenroomTests/PathTests.swift"]
            )
            self.assertEqual(
                [e.split(": ", 1)[0] for e in errors], ["docs/release.md:1", ".grok/skills/x/SKILL.md:1"], errors
            )

    def test_tracked_build_products_and_local_xcconfig_are_blocked(self):
        errors = PREFLIGHT.check_tracked_build_products([
            "Shared/Core/Foo.swift",
            "Config/Local.xcconfig",
            "DerivedData/Tokenroom/Build/Tokenroom.app/Contents/Info.plist",
            "Tokenroom.dSYM/Contents/Info.plist",
        ])
        self.assertEqual(len(errors), 3)

    def test_static_p0_invariants_catch_public_db_secitem_and_claude_on_iphone(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "Shared" / "Relay").mkdir(parents=True)
            (root / "Shared" / "APIKeys").mkdir(parents=True)
            (root / "TokenroomMobile").mkdir(parents=True)
            (root / "Shared" / "Relay" / "Bad.swift").write_text(
                "let db = CKContainer.default().publicCloudDatabase\n_ = SecItemCopyMatching(q, nil)\n",
                encoding="utf-8",
            )
            (root / "Shared" / "APIKeys" / "PhoneConnect.swift").write_text(
                "static let productionAllowlist: Set<Provider> = [.openai, .claude]\n",
                encoding="utf-8",
            )
            (root / "TokenroomMobile" / "BadSignIn.swift").write_text(
                'let url = "https://claude.ai/oauth/authorize"\n',
                encoding="utf-8",
            )
            files = [
                "Shared/Relay/Bad.swift",
                "Shared/APIKeys/PhoneConnect.swift",
                "TokenroomMobile/BadSignIn.swift",
            ]
            errors = PREFLIGHT.check_static_p0_invariants(root, files)
            self.assertEqual(len(errors), 4, errors)

            (root / "Shared" / "APIKeys" / "PhoneConnect.swift").write_text(
                "// static let productionAllowlist: Set<Provider> = [.openai, .grok]\n"
                "/* static let productionAllowlist: Set<Provider> = [.cursor] */\n"
                "static let productionAllowlist: Set<Provider> = [.openai, .claude]\n",
                encoding="utf-8",
            )
            comment_bypass_errors = PREFLIGHT.check_static_p0_invariants(root, ["Shared/APIKeys/PhoneConnect.swift"])
            self.assertEqual(len(comment_bypass_errors), 1, comment_bypass_errors)

            (root / "Shared" / "APIKeys" / "PhoneConnect.swift").write_text(
                "static let productionAllowlist: Set<Provider> = [.openai]\n"
                "static let productionAllowlist: Set<Provider> = [.grok]\n",
                encoding="utf-8",
            )
            dup_errors = PREFLIGHT.check_static_p0_invariants(root, ["Shared/APIKeys/PhoneConnect.swift"])
            self.assertEqual(len(dup_errors), 1, dup_errors)

            (root / "Shared" / "APIKeys" / "PhoneConnect.swift").write_text(
                "/* outer /* inner */ static let productionAllowlist: Set<Provider> = [.claude] */\n"
                "static let productionAllowlist: Set<Provider> = [.openai, .grok]\n",
                encoding="utf-8",
            )
            nested_ok = PREFLIGHT.check_static_p0_invariants(root, ["Shared/APIKeys/PhoneConnect.swift"])
            self.assertEqual(nested_ok, [], nested_ok)

            (root / "Shared" / "APIKeys" / "PhoneConnectMoved.swift").write_text(
                "static let productionAllowlist: Set<Provider> = [.openai, .claude]\n",
                encoding="utf-8",
            )
            moved_errors = PREFLIGHT.check_static_p0_invariants(root, ["Shared/APIKeys/PhoneConnectMoved.swift"])
            self.assertEqual(len(moved_errors), 1, moved_errors)

            (root / "Shared" / "APIKeys" / "PhoneConnectSpoof.swift").write_text(
                'let decoy = "static let productionAllowlist: Set<Provider> = [.openai]"\n',
                encoding="utf-8",
            )
            spoof_errors = PREFLIGHT.check_static_p0_invariants(root, ["Shared/APIKeys/PhoneConnectSpoof.swift"])
            self.assertEqual(len(spoof_errors), 1, spoof_errors)

            (root / "Shared" / "APIKeys" / "PhoneConnectDynamic.swift").write_text(
                "static let productionAllowlist = Set([Provider.claude])\n",
                encoding="utf-8",
            )
            dyn_errors = PREFLIGHT.check_static_p0_invariants(root, ["Shared/APIKeys/PhoneConnectDynamic.swift"])
            self.assertEqual(len(dyn_errors), 1, dyn_errors)
            both_errors = PREFLIGHT.check_static_p0_invariants(
                root, ["Shared/APIKeys/PhoneConnect.swift", "Shared/APIKeys/PhoneConnectDynamic.swift"]
            )
            self.assertEqual(len(both_errors), 1, both_errors)

            (root / "Shared" / "APIKeys" / "PhoneConnectInlineComment.swift").write_text(
                "static let/* outer /* nested */ */productionAllowlist: Set<Provider> = [.claude]\n",
                encoding="utf-8",
            )
            inline_errors = PREFLIGHT.check_static_p0_invariants(root, ["Shared/APIKeys/PhoneConnectInlineComment.swift"])
            self.assertEqual(len(inline_errors), 1, inline_errors)
            inline_dup = PREFLIGHT.check_static_p0_invariants(
                root, ["Shared/APIKeys/PhoneConnect.swift", "Shared/APIKeys/PhoneConnectInlineComment.swift"]
            )
            self.assertEqual(len(inline_dup), 1, inline_dup)

            (root / "Shared" / "APIKeys" / "PhoneConnectInterp.swift").write_text(
                'let msg = "prefix \\(fmt("static let productionAllowlist: Set<Provider> = [.openai]")) suffix"\n',
                encoding="utf-8",
            )
            interp_errors = PREFLIGHT.check_static_p0_invariants(root, ["Shared/APIKeys/PhoneConnectInterp.swift"])
            self.assertEqual(len(interp_errors), 1, interp_errors)

            for bad_src in (
                "static let productionAllowlist: Set<Provider> = [.openai].union([.claude])\n",
                "static let productionAllowlist: Set<Provider> = [.openai]\n    + [.claude]\n",
                "static let productionAllowlist: Set<Provider> = [.openai]\n    .union([.claude])\n",
                "static let productionAllowlist: Set<Provider> = [.openai]\n#if true\n    .union([.claude])\n#endif\n",
            ):
                (root / "Shared" / "APIKeys" / "PhoneConnectChained.swift").write_text(bad_src, encoding="utf-8")
                chained_errors = PREFLIGHT.check_static_p0_invariants(root, ["Shared/APIKeys/PhoneConnectChained.swift"])
                self.assertEqual(len(chained_errors), 1, (bad_src, chained_errors))

            (root / "Shared" / "APIKeys" / "PhoneConnectBacktick.swift").write_text(
                "static let `productionAllowlist`: Set<Provider> = [.claude]\n",
                encoding="utf-8",
            )
            backtick_errors = PREFLIGHT.check_static_p0_invariants(root, ["Shared/APIKeys/PhoneConnectBacktick.swift"])
            self.assertEqual(len(backtick_errors), 1, backtick_errors)
            backtick_dup = PREFLIGHT.check_static_p0_invariants(
                root, ["Shared/APIKeys/PhoneConnect.swift", "Shared/APIKeys/PhoneConnectBacktick.swift"]
            )
            self.assertEqual(len(backtick_dup), 1, backtick_dup)

            missing_errors = PREFLIGHT.check_static_p0_invariants(root, ["TokenroomMobile/BadSignIn.swift"])
            self.assertTrue(any("productionAllowlist" in e for e in missing_errors), missing_errors)

    def test_secrets_and_fixture_pii_scanner_catches_leaks(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "Tokenroom").mkdir()
            (root / "TokenroomTests" / "Fixtures").mkdir(parents=True)
            fake_ant = "sk-" + "ant-" + "fixture0123456789"
            fake_home = "/Users/" + "alice" + "/.codex/auth.json"
            (root / "Tokenroom" / "Leak.swift").write_text(
                f'let key = "{fake_ant}"\nlet p = "{fake_home}"\n',
                encoding="utf-8",
            )
            (root / "TokenroomTests" / "Fixtures" / "bad.json").write_text(
                '{"email":"person' + '@' + 'example.invalid"}\n',
                encoding="utf-8",
            )
            errors = PREFLIGHT.check_secrets_and_pii(
                root,
                ["Tokenroom/Leak.swift", "TokenroomTests/Fixtures/bad.json"],
            )
            self.assertEqual(len(errors), 3, errors)

    def test_workflow_integrity_catches_continue_on_error_and_unpinned_action(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            wf = root / ".github" / "workflows" / "ci.yml"
            wf.parent.mkdir(parents=True)
            wf.write_text(
                "on:\n  pull_request:\njobs:\n  a:\n    steps:\n      - uses: actions/checkout@v4\n        continue-on-error: true\n",
                encoding="utf-8",
            )
            errors = PREFLIGHT.check_ci_workflow_integrity(root)
            self.assertGreaterEqual(len(errors), 4, errors)

    def test_new_comments_fail_and_existing_code_does_not(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            def git(*args):
                subprocess.run(["git", "-C", tmp, *args], check=True, capture_output=True)
            git("init", "-q")
            git("config", "user.email", "ci@example.invalid")
            git("config", "user.name", "ci")
            (root / "A.swift").write_text('let url = "https://example.invalid"\n', encoding="utf-8")
            (root / "b.py").write_text("x = 1\n", encoding="utf-8")
            git("add", "-A")
            git("commit", "-qm", "base")
            (root / "A.swift").write_text(
                'let url = "https://example.invalid"\n'
                'let path = "a//b /* not a comment */"\n'
                'let re = #/a//b/#\n'
                "// restates the next line\n"
                "let x = 1 /* inline */\n"
                "let y = 2 // keep-comment(2999-01-01, @felipedrf74): vendor quirk\n"
                "let z = 3 // keep-comment(2000-01-01, @felipedrf74): expired\n",
                encoding="utf-8",
            )
            (root / "b.py").write_text('x = 1\ny = "# not a comment"\n# a comment\n', encoding="utf-8")
            git("commit", "-qam", "change")
            errors = PREFLIGHT.check_no_new_comments(root, "HEAD~1")
            self.assertEqual(
                [e.split(": ", 1)[0] for e in errors],
                ["A.swift:4", "A.swift:5", "A.swift:7", "b.py:3"],
                errors,
            )
            self.assertIn("keep-comment(YYYY-MM-DD, @approver)", errors[0])
            self.assertEqual(PREFLIGHT.check_no_new_comments(root, "HEAD"), [])

    def test_working_tree_comment_check_catches_uncommitted_and_untracked(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            def git(*args):
                subprocess.run(["git", "-C", tmp, *args], check=True, capture_output=True)
            git("init", "-q")
            git("config", "user.email", "ci@example.invalid")
            git("config", "user.name", "ci")
            (root / "A.swift").write_text("let a = 1\n", encoding="utf-8")
            (root / "My File.swift").write_text("let b = 1\n", encoding="utf-8")
            git("add", "-A")
            git("commit", "-qm", "base")
            (root / "A.swift").write_text("let a = 1\n// dirty comment\n", encoding="utf-8")
            (root / "My File.swift").write_text("let b = 1\n// spaced comment\n", encoding="utf-8")
            (root / "New.py").write_text("# untracked comment\nx = 1\n", encoding="utf-8")
            errors = PREFLIGHT.check_no_new_comments_working_tree(root, "HEAD")
            self.assertEqual(
                [e.split(": ", 1)[0] for e in errors],
                ["A.swift:2", "My File.swift:2", "New.py:1"],
                errors,
            )

if __name__ == "__main__":
    unittest.main()
