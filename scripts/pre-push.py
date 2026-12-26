#!/usr/bin/env python3
import importlib.util
import io
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

ZERO = "0" * 40
BATCH_SIZE = 64


def git(*args):
    return subprocess.check_output(["git", *args])


def load_preflight():
    preflight_path = Path(__file__).resolve().parent / "ci-preflight.py"
    if not preflight_path.is_file():
        return None
    spec = importlib.util.spec_from_file_location("tokenroom_ci_preflight", preflight_path)
    if spec is None or spec.loader is None:
        return None
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def read_blobs(head, names):
    requests = b"".join(f"{head}:{name}\0".encode("utf-8") for name in names)
    proc = subprocess.Popen(
        ["git", "cat-file", "--batch", "-z"],
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
    )
    stdout, stderr = proc.communicate(requests)
    if proc.returncode != 0:
        if b"unknown option" in stderr or b"usage:" in stderr.lower():
            return [git("show", f"{head}:{name}") for name in names]
        raise subprocess.CalledProcessError(proc.returncode, proc.args, output=stdout, stderr=stderr)
    data = io.BytesIO(stdout)
    blobs = []
    for name in names:
        header_line = data.readline()
        header = header_line.split()
        if len(header) != 3 or header[1] != b"blob" or not header[2].isdigit():
            raise ValueError(f"Expected committed Swift blob for {name}, got: {header_line.decode('utf-8', 'replace').strip()}")
        size = int(header[2])
        contents = data.read(size)
        if len(contents) != size or data.read(1) != b"\n":
            raise ValueError(f"Incomplete Swift blob for {name}")
        blobs.append(contents)
    if data.read(1):
        raise ValueError("Unexpected trailing git cat-file batch output")
    return blobs


def parse_batch(swiftc, head, names, directory):
    blobs = read_blobs(head, names)
    sources = []
    for index, (name, contents) in enumerate(zip(names, blobs)):
        source = directory / f"source-{index}.swift"
        source.write_bytes(contents)
        sources.append((name, str(source)))
        print(f"Swift syntax: {name}", flush=True)

    compiler = [swiftc, "-frontend", "-parse", "-enable-bare-slash-regex"]
    result = subprocess.run([*compiler, *(src for _, src in sources)], stderr=subprocess.PIPE)
    if result.returncode == 0:
        return 1

    for name, src in sources:
        single = subprocess.run([*compiler, src], stderr=subprocess.PIPE)
        if single.returncode != 0:
            sys.stderr.write(f"Swift syntax error in {name}:\n")
            sys.stderr.buffer.write(single.stderr)
            single.check_returncode()
    return 1 + len(sources)


def check_comments_for_push(repo_root, remote, head):
    preflight = load_preflight()
    if preflight is None:
        return
    remote_main = f"refs/remotes/{remote}/main"
    probe = subprocess.run(
        ["git", "-C", str(repo_root), "cat-file", "-e", f"{remote_main}^{{commit}}"],
        capture_output=True,
    )
    if probe.returncode != 0:
        print(f"Pre-push: skipping new-comment check ({remote_main} unavailable).", flush=True)
        return
    errors = preflight.check_no_new_comments(repo_root, remote_main, head)
    if errors:
        print(f"Pre-push failed with {len(errors)} new-comment violation(s):", file=sys.stderr)
        for err in errors:
            print(err, file=sys.stderr)
        raise SystemExit(1)


def check_updates(lines, remote):
    swiftc = None
    repo_root = Path(git("rev-parse", "--show-toplevel").decode("utf-8").strip())
    for line in lines:
        if not line.strip():
            continue
        fields = line.split()
        if len(fields) != 4 or not all(re.fullmatch(r"[0-9a-f]{40}", value) for value in (fields[1], fields[3])):
            raise ValueError("Malformed pre-push ref update")
        _, local, _, previous = fields
        if local == ZERO:
            continue
        head = git("rev-parse", "--verify", local + "^{commit}").decode("utf-8").strip()
        if previous == ZERO:
            base = subprocess.run(["git", "merge-base", head, f"refs/remotes/{remote}/main"], capture_output=True)
            previous = base.stdout.decode("utf-8").strip() if base.returncode == 0 else ""
        available = subprocess.run(["git", "cat-file", "-e", previous + "^{commit}"], capture_output=True) if previous else None
        if available is None or available.returncode:
            previous = subprocess.check_output(["git", "hash-object", "-t", "tree", "--stdin"], input=b"").decode("utf-8").strip()
        subprocess.run(["git", "diff", "--no-ext-diff", "--check", previous, head, "--"], check=True)
        names = git("diff", "--no-ext-diff", "--no-renames", "--name-only", "--diff-filter=ACMRT", "-z", previous, head, "--")
        swift = [name.decode("utf-8") for name in names.split(b"\0") if name.endswith(b".swift")]
        if swift:
            if swiftc is None:
                swiftc = subprocess.check_output(["xcrun", "--find", "swiftc"], text=True).strip()
            with tempfile.TemporaryDirectory(prefix="swift-pre-push-") as directory:
                for start in range(0, len(swift), BATCH_SIZE):
                    parse_batch(swiftc, head, swift[start:start + BATCH_SIZE], Path(directory))
        check_comments_for_push(repo_root, remote, head)
        print(f"Pre-push: whitespace checked; {len(swift)} changed Swift files parsed. Semantic typechecking remains in CI.", flush=True)


if __name__ == "__main__":
    for key in list(os.environ):
        if key.startswith("GIT_"):
            del os.environ[key]
    os.environ["GIT_NO_REPLACE_OBJECTS"] = "1"
    check_updates(sys.stdin, sys.argv[1])
