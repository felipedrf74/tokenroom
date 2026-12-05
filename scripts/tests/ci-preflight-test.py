#!/usr/bin/env python3
import importlib.util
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

            # Commented-out clean declaration above an active .claude declaration must NOT fool preflight.
            (root / "Shared" / "APIKeys" / "PhoneConnect.swift").write_text(
                "// static let productionAllowlist: Set<Provider> = [.openai, .grok]\n"
                "/* static let productionAllowlist: Set<Provider> = [.cursor] */\n"
                "static let productionAllowlist: Set<Provider> = [.openai, .claude]\n",
                encoding="utf-8",
            )
            comment_bypass_errors = PREFLIGHT.check_static_p0_invariants(root, ["Shared/APIKeys/PhoneConnect.swift"])
            self.assertEqual(len(comment_bypass_errors), 1, comment_bypass_errors)

            # Ambiguous duplicate active declarations must fail closed.
            (root / "Shared" / "APIKeys" / "PhoneConnect.swift").write_text(
                "static let productionAllowlist: Set<Provider> = [.openai]\n"
                "static let productionAllowlist: Set<Provider> = [.grok]\n",
                encoding="utf-8",
            )
            dup_errors = PREFLIGHT.check_static_p0_invariants(root, ["Shared/APIKeys/PhoneConnect.swift"])
            self.assertEqual(len(dup_errors), 1, dup_errors)

            # Nested Swift block comments containing an old declaration must not create false duplicate hits.
            (root / "Shared" / "APIKeys" / "PhoneConnect.swift").write_text(
                "/* outer /* inner */ static let productionAllowlist: Set<Provider> = [.claude] */\n"
                "static let productionAllowlist: Set<Provider> = [.openai, .grok]\n",
                encoding="utf-8",
            )
            nested_ok = PREFLIGHT.check_static_p0_invariants(root, ["Shared/APIKeys/PhoneConnect.swift"])
            self.assertEqual(nested_ok, [], nested_ok)

            # Moving PhoneConnect.swift to another filename must still enforce the allowlist check,
            # and removing the declaration altogether must fail closed.
            (root / "Shared" / "APIKeys" / "PhoneConnectMoved.swift").write_text(
                "static let productionAllowlist: Set<Provider> = [.openai, .claude]\n",
                encoding="utf-8",
            )
            moved_errors = PREFLIGHT.check_static_p0_invariants(root, ["Shared/APIKeys/PhoneConnectMoved.swift"])
            self.assertEqual(len(moved_errors), 1, moved_errors)

            # String literal spoofing a clean declaration must not satisfy the check when real declaration is absent.
            (root / "Shared" / "APIKeys" / "PhoneConnectSpoof.swift").write_text(
                'let decoy = "static let productionAllowlist: Set<Provider> = [.openai]"\n',
                encoding="utf-8",
            )
            spoof_errors = PREFLIGHT.check_static_p0_invariants(root, ["Shared/APIKeys/PhoneConnectSpoof.swift"])
            self.assertEqual(len(spoof_errors), 1, spoof_errors)

            # Unsupported initializer (Set([...])) alongside or replacing literal must fail closed.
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

            # Inline comment between `let` and `productionAllowlist` must NOT join tokens or hide `.claude`.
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

            # String interpolation containing quoted declaration text must NOT satisfy the check.
            (root / "Shared" / "APIKeys" / "PhoneConnectInterp.swift").write_text(
                'let msg = "prefix \\(fmt("static let productionAllowlist: Set<Provider> = [.openai]")) suffix"\n',
                encoding="utf-8",
            )
            interp_errors = PREFLIGHT.check_static_p0_invariants(root, ["Shared/APIKeys/PhoneConnectInterp.swift"])
            self.assertEqual(len(interp_errors), 1, interp_errors)

            # Chained method on literal (same-line, multiline, or Swift #if postfix continuation) must fail closed.
            for bad_src in (
                "static let productionAllowlist: Set<Provider> = [.openai].union([.claude])\n",
                "static let productionAllowlist: Set<Provider> = [.openai]\n    + [.claude]\n",
                "static let productionAllowlist: Set<Provider> = [.openai]\n    .union([.claude])\n",
                "static let productionAllowlist: Set<Provider> = [.openai]\n#if true\n    .union([.claude])\n#endif\n",
            ):
                (root / "Shared" / "APIKeys" / "PhoneConnectChained.swift").write_text(bad_src, encoding="utf-8")
                chained_errors = PREFLIGHT.check_static_p0_invariants(root, ["Shared/APIKeys/PhoneConnectChained.swift"])
                self.assertEqual(len(chained_errors), 1, (bad_src, chained_errors))

            # Backtick-escaped `productionAllowlist` must be counted and audited.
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

            # Missing/unparseable productionAllowlist must fail closed even when PhoneConnect.swift is absent.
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


if __name__ == "__main__":
    unittest.main()
