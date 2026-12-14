#!/usr/bin/env python3
"""Fail when a release tag points at a commit whose Config/Version.xcconfig declares a different Mac version."""
from __future__ import annotations

import argparse
import os
from pathlib import Path
import re
import subprocess
import sys

VERSION_FILE = "Config/Version.xcconfig"
VERSION_KEY = "TOKENROOM_MAC_VERSION"


def declared_version(xcconfig: str) -> str | None:
    version = None
    for line in xcconfig.splitlines():
        match = re.match(rf"\s*{VERSION_KEY}\s*=\s*([^\s/]+)", line)
        if match:
            version = match.group(1)
    return version


def check(tag: str, root: Path) -> list[str]:
    def git(*args: str) -> subprocess.CompletedProcess:
        return subprocess.run(["git", *args], cwd=root, capture_output=True, text=True)

    resolved = git("rev-parse", "--verify", "--quiet", f"{tag}^{{commit}}")
    if resolved.returncode != 0:
        return [f"{tag}: no such tag or commit."]
    commit = resolved.stdout.strip()
    short = commit[:7]
    expected = tag[1:] if tag.startswith("v") else tag
    source = git("show", f"{commit}:{VERSION_FILE}")
    if source.returncode != 0:
        return [f"{tag} points at {short}, which has no {VERSION_FILE}. Tag a commit that declares {VERSION_KEY} = {expected}."]
    declared = declared_version(source.stdout)
    if declared == expected:
        return []
    return [
        f"{tag} points at {short}, where {VERSION_FILE} says {VERSION_KEY} = {declared or '<missing>'}. "
        f"The tagged source must build the version it is named for: bump {VERSION_KEY} to {expected} in {VERSION_FILE} "
        f"(with CHANGELOG.md and docs/app-store.md) in a pull request, then tag that merge commit "
        f"(gh release create {tag} --target <merge sha>)."
    ]


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("tag", nargs="?", default=os.environ.get("GITHUB_REF_NAME"), help="release tag, e.g. v2.6.10 (default: $GITHUB_REF_NAME)")
    parser.add_argument("--root", type=Path, default=Path(__file__).resolve().parents[1])
    args = parser.parse_args()
    if not args.tag:
        parser.error("pass a tag or set GITHUB_REF_NAME")
    errors = check(args.tag, args.root)
    for error in errors:
        print(f"::error file={VERSION_FILE}::{error}" if os.environ.get("GITHUB_ACTIONS") else f"error: {error}", file=sys.stderr)
    if not errors:
        print(f"{args.tag} matches {VERSION_KEY} in {VERSION_FILE}.")
    return 1 if errors else 0


if __name__ == "__main__":
    sys.exit(main())
