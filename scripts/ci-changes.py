#!/usr/bin/env python3
import os
from pathlib import PurePosixPath
import re
import subprocess


def requires_build(files):
    def prose(name):
        path = PurePosixPath(name)
        return name in {"README.md", "CHANGELOG.md"} or (
            path.parts[0] == "docs" and path.suffix == ".md"
            and not any(part.startswith(".") for part in path.parts)
        )

    return not files or not all(prose(name) for name in files)


def affected_lanes(files):
    if not files:
        return ["mac", "mobile"]
    shared_or_global = (
        "Shared/", "Config/", "Tokenroom.xcodeproj/", ".github/workflows/",
        "scripts/", "PRIVACY.md",
    )
    mac_only = ("Tokenroom/", "TokenroomTests/")
    mobile_only = ("TokenroomMobile/", "TokenroomMobileTests/", "TokenroomWidgets/",
                   "TokenroomWatch/", "TokenroomWatchWidgets/", "TokenroomUISnapshots/",
                   "TokenroomWatchUISnapshots/")
    lanes = set()
    for name in files:
        if not requires_build([name]):
            continue
        if name.startswith(shared_or_global):
            return ["mac", "mobile"]
        if name.startswith(mac_only):
            lanes.add("mac")
        elif name.startswith(mobile_only):
            lanes.add("mobile")
        else:
            return ["mac", "mobile"]
    return sorted(lanes)


def changed_files(event, base):
    if event not in {"pull_request", "push"} or not re.fullmatch(r"[0-9a-f]{40}", base) or base == "0" * 40:
        return None
    diff = subprocess.check_output([
        "git", "diff", "--no-ext-diff", "--no-renames", "--name-only", "-z", base, "HEAD", "--",
    ])
    return [name.decode("utf-8") for name in diff.split(b"\0") if name]


def classify(event, base):
    files = changed_files(event, base)
    if files is None:
        return True
    return requires_build(files)


if __name__ == "__main__":
    event = os.environ.get("GITHUB_EVENT_NAME", "")
    base = os.environ.get("CHANGE_BASE", "")
    files = changed_files(event, base)
    required = str(True if files is None else requires_build(files)).lower()
    print(f"build_required={required}")
    lanes = ["mac", "mobile"] if files is None else affected_lanes(files)
    summary_path = os.environ.get("GITHUB_STEP_SUMMARY")
    if summary_path:
        with open(summary_path, "a", encoding="utf-8") as summary:
            summary.write(
                f"### Change classification (reporting-only lane map)\n\n"
                f"- `build_required`: `{required}`\n"
                f"- Affected Apple lanes (all lanes run when `build_required=true`): `{', '.join(lanes) or 'none'}`\n\n"
            )
    with open(os.environ["GITHUB_OUTPUT"], "a") as output:
        output.write(f"build_required={required}\n")
