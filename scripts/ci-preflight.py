#!/usr/bin/env python3
from __future__ import annotations

from datetime import date
import argparse
import io
import os
from pathlib import Path
import plistlib
import py_compile
import re
import subprocess
import sys
import tempfile
import tokenize


SECRET_PATTERNS: list[tuple[str, re.Pattern[str]]] = [
    ("Anthropic API key", re.compile(r"sk-ant-[A-Za-z0-9_-]{12,}")),
    ("OpenAI project key", re.compile(r"sk-proj-[A-Za-z0-9_-]{12,}")),
    ("GitHub token", re.compile(r"(?:gh[pousr]_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,})")),
    ("Google API key", re.compile(r"AIza[0-9A-Za-z_-]{35}")),
    ("AWS access key", re.compile(r"AKIA[0-9A-Z]{16}")),
    ("Private key block", re.compile(r"-----BEGIN (?:RSA |EC |OPENSSH |DSA )?PRIVATE KEY-----")),
    ("Local macOS home path", re.compile(r"/Users/[A-Za-z0-9._-]{2,}/")),
]

SECRET_SCAN_EXEMPT_PREFIXES = (
    "TokenroomTests/",
    "TokenroomMobileTests/",
    "scripts/tests/",
)

WATCH_CONTEXT_TRY_OPTIONAL = re.compile(r"\btry[?!]\s*[^\n;{}]*?\bupdateApplicationContext\s*\(")

FORBIDDEN_TRACKED_PATTERNS = (
    re.compile(r"(^|/)DerivedData/"),
    re.compile(r"(^|/)build/"),
    re.compile(r"\.(?:app|xctest|appex|dSYM|xcarchive|ipa|profraw)(/|$)"),
    re.compile(r"^Config/Local\.xcconfig$"),
)

PII_FIXTURE_SUBSTRINGS = ("@", "sk-", "eyJ", "ghp_", "gho_", "ghu_", "github_pat_", "/Users/")


def git_tracked_files(root: Path) -> list[str]:
    out = subprocess.check_output(["git", "-C", str(root), "ls-files", "-z"])
    return [p.decode("utf-8") for p in out.split(b"\0") if p]


def check_pbxproj(root: Path) -> list[str]:
    errors: list[str] = []
    pbx = root / "Tokenroom.xcodeproj" / "project.pbxproj"
    if not pbx.is_file():
        return ["Missing Tokenroom.xcodeproj/project.pbxproj"]
    text = pbx.read_text(encoding="utf-8", errors="replace")
    for idx, line in enumerate(text.splitlines(), 1):
        if re.search(r"\bDEVELOPMENT_TEAM\b", line):
            errors.append(f"Tokenroom.xcodeproj/project.pbxproj:{idx}: forbidden DEVELOPMENT_TEAM in project.pbxproj (belongs in Config/*.xcconfig)")
        if re.search(r"\bCODE_SIGN_[A-Z_]+\b", line):
            errors.append(f"Tokenroom.xcodeproj/project.pbxproj:{idx}: forbidden CODE_SIGN_* in project.pbxproj (belongs in Config/*.xcconfig)")
    return errors


def check_tracked_build_products(files: list[str]) -> list[str]:
    errors: list[str] = []
    for name in files:
        for pat in FORBIDDEN_TRACKED_PATTERNS:
            if pat.search(name):
                errors.append(f"{name}: forbidden tracked build product or local config")
                break
    return errors


def check_plists_and_xcconfigs(root: Path, files: list[str]) -> list[str]:
    errors: list[str] = []
    for name in files:
        if name.endswith((".plist", ".entitlements", ".xcprivacy")):
            path = root / name
            if not path.is_file():
                continue
            try:
                data = plistlib.loads(path.read_bytes())
            except Exception as exc:
                errors.append(f"{name}: invalid XML plist ({exc})")
                continue
            if name.endswith("PrivacyInfo.xcprivacy"):
                if data.get("NSPrivacyTracking") is not False:
                    errors.append(f"{name}: NSPrivacyTracking must be false")
                if data.get("NSPrivacyCollectedDataTypes") not in ([], None):
                    errors.append(f"{name}: NSPrivacyCollectedDataTypes must be empty")
            if name == "Tokenroom/Tokenroom.entitlements":
                if "com.apple.developer.icloud-container-identifiers" in data:
                    errors.append(f"{name}: ad-hoc Mac entitlements must not contain CloudKit container")
            if name == "Tokenroom/TokenroomCloud.entitlements":
                containers = data.get("com.apple.developer.icloud-container-identifiers", [])
                if "$(TOKENROOM_CK_CONTAINER)" not in containers:
                    errors.append(f"{name}: TokenroomCloud.entitlements must reference $(TOKENROOM_CK_CONTAINER)")

    base_cfg = root / "Config" / "Base.xcconfig"
    if base_cfg.is_file():
        for idx, line in enumerate(base_cfg.read_text(encoding="utf-8").splitlines(), 1):
            m = re.match(r"^\s*TOKENROOM_TEAM_ID\s*=\s*(\S+)", line)
            if m:
                errors.append(f"Config/Base.xcconfig:{idx}: TOKENROOM_TEAM_ID must stay blank (set team ID in git-ignored Config/Local.xcconfig)")

    for cfg_name in ("Config/Watch.xcconfig", "Config/WatchWidgets.xcconfig", "Config/Widgets.xcconfig"):
        cfg_path = root / cfg_name
        if cfg_path.is_file():
            content = cfg_path.read_text(encoding="utf-8")
            if "TOKENROOM_RELAY_READONLY" not in content:
                errors.append(f"{cfg_name}: missing TOKENROOM_RELAY_READONLY flag")

    return errors


def scan_swift(text: str) -> tuple[str, list[tuple[int, int]]]:
    out: list[str] = []
    spans: list[tuple[int, int]] = []
    n = len(text)

    def scan(i: int, stop_on_rparen: bool = False) -> int:
        paren_depth = 0
        while i < n:
            ch = text[i]
            nxt = text[i + 1] if i + 1 < n else ""
            if stop_on_rparen:
                if ch == "(":
                    paren_depth += 1
                    out.append(ch)
                    i += 1
                    continue
                if ch == ")":
                    if paren_depth == 0:
                        return i + 1
                    paren_depth -= 1
                    out.append(ch)
                    i += 1
                    continue
            if ch == "/" and nxt == "/":
                start = i
                out.append(" ")
                i += 2
                while i < n and text[i] != "\n":
                    i += 1
                spans.append((start, i))
                continue
            if ch == "/" and nxt == "*":
                start = i
                out.append(" ")
                i += 2
                depth = 1
                while i < n and depth > 0:
                    if text[i] == "/" and i + 1 < n and text[i + 1] == "*":
                        depth += 1
                        i += 2
                    elif text[i] == "*" and i + 1 < n and text[i + 1] == "/":
                        depth -= 1
                        i += 2
                    else:
                        if text[i] == "\n":
                            out.append("\n")
                        i += 1
                spans.append((start, i))
                out.append(" ")
                continue
            if ch == "#" or ch == '"':
                j = i
                while j < n and text[j] == "#":
                    j += 1
                hashes = j - i
                if hashes and j < n and text[j] == "/":
                    close = text.find("/" + "#" * hashes, j + 1)
                    end = n if close == -1 else close + 1 + hashes
                    out.append(" " + "\n" * text.count("\n", i, end))
                    i = end
                    continue
                if j < n and text[j] == '"':
                    if text[j : j + 3] == '"""':
                        delim = '"""' + ("#" * hashes)
                        j += 3
                    else:
                        delim = '"' + ("#" * hashes)
                        j += 1
                    out.append('""')
                    dlen = len(delim)
                    interp_prefix = "\\" + ("#" * hashes) + "("
                    iplen = len(interp_prefix)
                    while j < n:
                        if text[j : j + dlen] == delim:
                            j += dlen
                            break
                        if text[j : j + iplen] == interp_prefix:
                            saved_len = len(out)
                            j = scan(j + iplen, stop_on_rparen=True)
                            del out[saved_len:]
                            continue
                        if text[j] == "\\" and text[j + 1 : j + 1 + hashes] == ("#" * hashes) and j + 1 + hashes < n:
                            if text[j + 1 + hashes] == "\n":
                                out.append("\n")
                            j += 2 + hashes
                            continue
                        if text[j] == "\n":
                            out.append("\n")
                        j += 1
                    i = j
                    continue
            out.append(ch)
            i += 1
        return i

    scan(0)
    return "".join(out), spans


def strip_swift_comments_and_strings(text: str) -> str:
    return scan_swift(text)[0]


def swift_comment_lines(text: str) -> set[int]:
    lines: set[int] = set()
    for start, end in scan_swift(text)[1]:
        first = text.count("\n", 0, start) + 1
        last = text.count("\n", 0, max(start, end - 1)) + 1
        lines.update(range(first, last + 1))
    return lines


def python_comment_lines(text: str) -> set[int]:
    lines: set[int] = set()
    try:
        for tok in tokenize.generate_tokens(io.StringIO(text).readline):
            if tok.type == tokenize.COMMENT and not (tok.start[0] == 1 and tok.string.startswith("#!")):
                lines.add(tok.start[0])
    except (tokenize.TokenError, SyntaxError):
        pass
    return lines


def prefixed_comment_lines(text: str, prefix: str) -> set[int]:
    return {
        idx for idx, line in enumerate(text.splitlines(), 1)
        if line.lstrip().startswith(prefix) and not (idx == 1 and line.startswith("#!"))
    }


def comment_lines(name: str, text: str) -> set[int]:
    if name.endswith(".swift"):
        return swift_comment_lines(text)
    if name.endswith(".py"):
        return python_comment_lines(text)
    if name.endswith((".sh", ".yml", ".yaml")) or name.startswith(".githooks/"):
        return prefixed_comment_lines(text, "#")
    if name.endswith(".xcconfig"):
        return prefixed_comment_lines(text, "//")
    return set()


COMMENT_SCANNED_SUFFIXES = (".swift", ".py", ".sh", ".yml", ".yaml", ".xcconfig")

COMMENT_EXCEPTION = re.compile(r"keep-comment\((\d{4}-\d{2}-\d{2}), @[A-Za-z0-9-]+\): \S")

NEW_COMMENT_FIX = (
    "new comment. Tokenroom keeps no comments (6e15c19): rename or extract so the code says it, "
    "put the why in a test or the commit message, or, for something outside our control, end the line with "
    "keep-comment(YYYY-MM-DD, @approver): reason"
)


def git(root: Path, *args: str) -> str:
    return subprocess.check_output(["git", "-C", str(root), *args], text=True, stderr=subprocess.DEVNULL)


def resolve_change_base(root: Path, base: str | None) -> str | None:
    candidates = [base] if base else ["origin/main"]
    for candidate in candidates:
        if not candidate or set(candidate) == {"0"}:
            continue
        try:
            git(root, "cat-file", "-e", f"{candidate}^{{commit}}")
        except subprocess.CalledProcessError:
            continue
        return candidate
    return None


def added_lines(root: Path, base: str, head: str) -> dict[str, set[int]]:
    merge_base = git(root, "merge-base", base, head).strip()
    diff = git(root, "diff", "-U0", "--no-color", "--no-renames", "--no-ext-diff", merge_base, head)
    added: dict[str, set[int]] = {}
    current: str | None = None
    for line in diff.splitlines():
        if line.startswith("+++ "):
            current = line[6:] if line.startswith("+++ b/") else None
        elif line.startswith("@@") and current:
            m = re.match(r"@@ -\S+ \+(\d+)(?:,(\d+))? @@", line)
            if m:
                start, count = int(m.group(1)), int(m.group(2) or "1")
                added.setdefault(current, set()).update(range(start, start + count))
    return added


def normalize_diff_path(raw: str) -> str:
    path = raw.rstrip("\t")
    if len(path) >= 2 and path[0] == '"' and path[-1] == '"':
        inner = path[1:-1]
        out = bytearray()
        i = 0
        escapes = {"n": 10, "r": 13, "t": 9, "\\": 92, '"': 34}
        while i < len(inner):
            if inner[i] == "\\" and i + 1 < len(inner):
                nxt = inner[i + 1]
                if i + 3 < len(inner) and all(c in "01234567" for c in inner[i + 1 : i + 4]):
                    out.append(int(inner[i + 1 : i + 4], 8))
                    i += 4
                    continue
                if nxt in escapes:
                    out.append(escapes[nxt])
                    i += 2
                    continue
            out.extend(inner[i].encode("utf-8"))
            i += 1
        path = out.decode("utf-8", errors="replace")
    if path.startswith("b/"):
        path = path[2:]
    return path


def added_lines_working_tree(root: Path, base: str) -> dict[str, set[int]]:
    merge_base = git(root, "merge-base", base, "HEAD").strip()
    diff = git(root, "diff", "-U0", "--no-color", "--no-renames", "--no-ext-diff", merge_base)
    added: dict[str, set[int]] = {}
    current: str | None = None
    for line in diff.splitlines():
        if line.startswith("+++ "):
            target = line[4:].rstrip("\t")
            current = None if target == "/dev/null" else normalize_diff_path(target)
        elif line.startswith("@@") and current:
            m = re.match(r"@@ -\S+ \+(\d+)(?:,(\d+))? @@", line)
            if m:
                start, count = int(m.group(1)), int(m.group(2) or "1")
                added.setdefault(current, set()).update(range(start, start + count))
    untracked_raw = subprocess.check_output(["git", "-C", str(root), "ls-files", "--others", "--exclude-standard", "-z"])
    for raw_name in untracked_raw.split(b"\0"):
        if not raw_name:
            continue
        name = raw_name.decode("utf-8")
        path = root / name
        if path.is_file():
            line_count = len(path.read_text(encoding="utf-8", errors="replace").splitlines())
            if line_count > 0:
                added.setdefault(name, set()).update(range(1, line_count + 1))
    return added


def check_no_new_comments_working_tree(root: Path, base: str, today: date | None = None) -> list[str]:
    today = today or date.today()
    errors: list[str] = []
    for name, lines in sorted(added_lines_working_tree(root, base).items()):
        if not name.endswith(COMMENT_SCANNED_SUFFIXES) and not name.startswith(".githooks/"):
            continue
        path = root / name
        if not path.is_file():
            continue
        text = path.read_text(encoding="utf-8", errors="replace")
        source = text.splitlines()
        for idx in sorted(lines & comment_lines(name, text)):
            m = COMMENT_EXCEPTION.search(source[idx - 1]) if idx <= len(source) else None
            if m and date.fromisoformat(m.group(1)) >= today:
                continue
            errors.append(f"{name}:{idx}: {NEW_COMMENT_FIX}")
    return errors


def check_no_new_comments(root: Path, base: str, head: str = "HEAD", today: date | None = None) -> list[str]:
    today = today or date.today()
    errors: list[str] = []
    for name, lines in sorted(added_lines(root, base, head).items()):
        if not name.endswith(COMMENT_SCANNED_SUFFIXES) and not name.startswith(".githooks/"):
            continue
        try:
            text = git(root, "show", f"{head}:{name}")
        except subprocess.CalledProcessError:
            continue
        source = text.splitlines()
        for idx in sorted(lines & comment_lines(name, text)):
            m = COMMENT_EXCEPTION.search(source[idx - 1]) if idx <= len(source) else None
            if m and date.fromisoformat(m.group(1)) >= today:
                continue
            errors.append(f"{name}:{idx}: {NEW_COMMENT_FIX}")
    return errors


def check_static_p0_invariants(root: Path, files: list[str]) -> list[str]:
    errors: list[str] = []
    swift_prod = [
        f for f in files
        if f.endswith(".swift")
        and not f.startswith(("TokenroomTests/", "TokenroomMobileTests/", "TokenroomUISnapshots/", "TokenroomWatchUISnapshots/", "scripts/"))
    ]
    allowlist_decls: list[tuple[str, str]] = []
    for name in swift_prod:
        path = root / name
        if not path.is_file():
            continue
        text = path.read_text(encoding="utf-8", errors="replace")
        for idx, line in enumerate(text.splitlines(), 1):
            if "publicCloudDatabase" in line or "sharedCloudDatabase" in line:
                errors.append(f"{name}:{idx}: forbidden non-private CloudKit database reference")
            if re.search(r"\bSecItem(?:CopyMatching|Add|Update|Delete)\s*\(", line) and name != "Shared/Core/BlockingIO.swift":
                errors.append(f"{name}:{idx}: direct SecItem* call outside Shared/Core/BlockingIO.swift")
        code_only = strip_swift_comments_and_strings(text)
        for match in WATCH_CONTEXT_TRY_OPTIONAL.finditer(code_only):
            line = code_only.count("\n", 0, match.start()) + 1
            errors.append(
                f"{name}:{line}: try?/try! on updateApplicationContext hides the WCError; use do/catch and log "
                "(error as NSError).code with privacy: .public, as PhoneLink.session(_:activationDidCompleteWith:error:) "
                "does in TokenroomWatch/WatchStore.swift"
            )
        for decl in re.finditer(r"\b(?:let|var)\s+(?:`productionAllowlist`|productionAllowlist\b)", code_only):
            tail = code_only[decl.end() : decl.end() + 400]
            allowlist_decls.append((name, tail))

    if len(allowlist_decls) != 1:
        locations = ", ".join(loc for loc, _ in allowlist_decls) or "none"
        errors.append(
            f"productionAllowlist: expected exactly 1 active declaration across production Swift sources, found {len(allowlist_decls)} ({locations})"
        )
    else:
        loc, tail = allowlist_decls[0]
        lit = re.match(
            r"^(?:\s*:\s*[^={]+?)?\s*=\s*\[([^\]]*)\][ \t]*"
            r"(?:;|}|$|\n\s*(?:}|@[A-Za-z_]|(?:public|private|fileprivate|internal|open|static|class|final|override|nonisolated|mutating|let|var|func|init|deinit|enum|struct|extension|protocol|typealias|case|import)\b|$))",
            tail,
            re.S,
        )
        if not lit:
            errors.append(f"{loc}: productionAllowlist must use a standalone array-literal initializer ([...]) so preflight can audit it")
        else:
            raw_items = [item.strip() for item in lit.group(1).split(",") if item.strip()]
            if not raw_items or not all(re.fullmatch(r"\.[A-Za-z_][A-Za-z0-9_]*", item) for item in raw_items):
                errors.append(f"{loc}: productionAllowlist elements must be direct enum-case literals (.foo)")
            elif ".claude" in raw_items:
                errors.append(f"{loc}: .claude must never be in productionAllowlist")

    for name in files:
        if name.startswith("TokenroomMobile/") and name.endswith(".swift"):
            text = (root / name).read_text(encoding="utf-8", errors="replace")
            if re.search(r"claude\.ai/oauth|claude\.ai/login|anthropic\.com/oauth", text, re.I):
                errors.append(f"{name}: forbidden Claude OAuth/login flow in iPhone app")

    return errors


def check_secrets_and_pii(root: Path, files: list[str]) -> list[str]:
    errors: list[str] = []
    for name in files:
        path = root / name
        if not path.is_file():
            continue
        if name.startswith("TokenroomTests/Fixtures/"):
            raw = path.read_bytes()
            if b"\0" in raw:
                continue
            text = raw.decode("utf-8", errors="replace")
            for needle in PII_FIXTURE_SUBSTRINGS:
                if needle in text:
                    errors.append(f"{name}: fixture contains forbidden token/PII marker {needle!r}")
            continue
        if name.startswith(SECRET_SCAN_EXEMPT_PREFIXES):
            continue
        if path.suffix.lower() in {".png", ".jpg", ".jpeg", ".icns", ".svg", ".pdf", ".webp", ".gif", ".ico", ".zip"}:
            continue
        raw = path.read_bytes()
        if b"\0" in raw:
            continue
        text = raw.decode("utf-8", errors="replace")
        for idx, line in enumerate(text.splitlines(), 1):
            for label, pat in SECRET_PATTERNS:
                if pat.search(line):
                    if name == "scripts/ci-preflight.py" or name == ".github/workflows/claude-review.yml":
                        continue
                    errors.append(f"{name}:{idx}: matched forbidden {label} pattern")
    return errors


def check_ci_workflow_integrity(root: Path) -> list[str]:
    errors: list[str] = []
    ci = root / ".github" / "workflows" / "ci.yml"
    if not ci.is_file():
        return ["Missing .github/workflows/ci.yml"]
    text = ci.read_text(encoding="utf-8")
    for required_trigger in ("pull_request:", "branches: [main]", "schedule:"):
        if required_trigger not in text:
            errors.append(f".github/workflows/ci.yml: missing required trigger {required_trigger!r}")
    if re.search(r"continue-on-error:\s*true", text):
        errors.append(".github/workflows/ci.yml: continue-on-error: true is forbidden on required CI")
    for idx, line in enumerate(text.splitlines(), 1):
        m = re.search(r"\buses:\s*([^\s#]+)", line)
        if m:
            ref = m.group(1)
            if "@" not in ref or not re.fullmatch(r"[0-9a-f]{40}", ref.split("@", 1)[1]):
                errors.append(f".github/workflows/ci.yml:{idx}: GitHub Action must be pinned to a 40-char commit SHA ({ref})")
    if "build-and-test:" not in text:
        errors.append(".github/workflows/ci.yml: missing required build-and-test aggregate job")
    return errors


def check_python_syntax(root: Path, files: list[str]) -> list[str]:
    errors: list[str] = []
    with tempfile.TemporaryDirectory() as tmp:
        for name in files:
            if name.startswith("scripts/") and name.endswith(".py"):
                path = root / name
                if not path.is_file():
                    continue
                try:
                    cfile = os.path.join(tmp, name.replace("/", "_") + "c")
                    py_compile.compile(str(path), cfile=cfile, doraise=True)
                except py_compile.PyCompileError as exc:
                    errors.append(f"{name}: Python syntax error: {exc.msg}")
    return errors


def run_preflight(root: Path, change_base: str | None = None, working_tree: bool = False) -> list[str]:
    files = git_tracked_files(root)
    errors: list[str] = []
    errors.extend(check_pbxproj(root))
    errors.extend(check_tracked_build_products(files))
    errors.extend(check_plists_and_xcconfigs(root, files))
    errors.extend(check_static_p0_invariants(root, files))
    errors.extend(check_secrets_and_pii(root, files))
    errors.extend(check_ci_workflow_integrity(root))
    errors.extend(check_python_syntax(root, files))
    if change_base:
        if working_tree:
            errors.extend(check_no_new_comments_working_tree(root, change_base))
        else:
            errors.extend(check_no_new_comments(root, change_base))
    return errors


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--working-tree", action="store_true")
    args = parser.parse_args(argv)
    root = Path(__file__).resolve().parents[1]
    errors = run_preflight(root, resolve_change_base(root, os.environ.get("CHANGE_BASE")), working_tree=args.working_tree)
    if errors:
        print(f"CI preflight failed with {len(errors)} violation(s):", file=sys.stderr)
        for err in errors:
            print(f"::error::{err}", file=sys.stderr)
        return 1
    print("CI preflight passed: pbxproj, clean-tree, plists/xcconfigs, P0 invariants, secrets/PII, workflow integrity, and Python syntax OK.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
