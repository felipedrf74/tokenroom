#!/bin/zsh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
common=("${(@f)$(find Shared -name '*.swift' -not -path 'Shared/Widgets/*' | sort)}")
widget_sources=("${(@f)$(find Shared/Widgets -name '*.swift' | sort)}")

tmp_dir="$(mktemp -d "${TMPDIR:-/tmp}/tokenroom-typecheck.XXXXXX")"
trap 'rm -rf "$tmp_dir"' EXIT

check() {
  local name="$1" sdk="$2" target="$3"
  shift 3
  local log="$tmp_dir/$name.log"
  (
    echo "Typechecking Shared/ for $target"
    swiftc -typecheck -parse-as-library -whole-module-optimization -warnings-as-errors -swift-version 6 \
      -sdk "$(xcrun --sdk "$sdk" --show-sdk-path)" \
      -target "$target" \
      "$@"
  ) >"$log" 2>&1 &
  pids+=("$!")
  logs+=("$log")
}

pids=()
logs=()
check macosx macosx arm64-apple-macosx15.0 "${common[@]}"
check iphoneos iphoneos arm64-apple-ios26.0 "${common[@]}" "${widget_sources[@]}"
check watchos watchos arm64-apple-watchos26.0 "${common[@]}"

rc=0
for i in {1..${#pids[@]}}; do
  if ! wait "${pids[$i]}"; then
    rc=1
  fi
  cat "${logs[$i]}"
done

if (( rc != 0 )); then
  exit "$rc"
fi
echo "Shared/ typechecks on macOS, iOS, and watchOS."
