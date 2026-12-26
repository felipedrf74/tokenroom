#!/bin/zsh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
all_sources=("${(@f)$(find Shared -name '*.swift' | LC_ALL=C sort)}")
common=()
widget_sources=()
for src in "${all_sources[@]}"; do
  if [[ "$src" == Shared/Widgets/* ]]; then
    widget_sources+=("$src")
  else
    common+=("$src")
  fi
done

macosx_sdk="$(xcrun --sdk macosx --show-sdk-path)"
iphoneos_sdk="$(xcrun --sdk iphoneos --show-sdk-path)"
watchos_sdk="$(xcrun --sdk watchos --show-sdk-path)"

use_cache=0
if [[ -z "${CI:-}" && "${TOKENROOM_TYPECHECK_NO_CACHE:-0}" != "1" ]]; then
  use_cache=1
fi

compute_cache_key() {
  local swift_ver mac_build ios_build watch_build
  swift_ver="$(swiftc --version 2>&1)"
  mac_build="$(xcrun --sdk macosx --show-sdk-build-version 2>/dev/null || true)"
  ios_build="$(xcrun --sdk iphoneos --show-sdk-build-version 2>/dev/null || true)"
  watch_build="$(xcrun --sdk watchos --show-sdk-build-version 2>/dev/null || true)"
  {
    printf 'v1\n%s\n%s\n%s\n%s\n%s\n%s\n%s\n' \
      "$swift_ver" "$macosx_sdk" "$mac_build" "$iphoneos_sdk" "$ios_build" "$watchos_sdk" "$watch_build"
    shasum -a 256 scripts/typecheck-shared.sh "$@"
  } | shasum -a 256 | awk '{print $1}'
}

cache_dir="${TOKENROOM_TYPECHECK_CACHE_DIR:-$HOME/Library/Caches/Tokenroom/typecheck}"
cache_key=""
stamp=""
if (( use_cache == 1 )); then
  cache_key="$(compute_cache_key "${all_sources[@]}")"
  stamp="$cache_dir/$cache_key"
  if [[ -f "$stamp" ]]; then
    echo "Shared/ typechecks on macOS, iOS, and watchOS (cached)."
    exit 0
  fi
fi

tmp_dir="$(mktemp -d "${TMPDIR:-/tmp}/tokenroom-typecheck.XXXXXX")"
trap 'rm -rf "$tmp_dir"' EXIT

check() {
  local name="$1" sdk_path="$2" target="$3"
  shift 3
  local log="$tmp_dir/$name.log"
  (
    echo "Typechecking Shared/ for $target"
    swiftc -typecheck -parse-as-library -whole-module-optimization -warnings-as-errors -swift-version 6 \
      -sdk "$sdk_path" \
      -target "$target" \
      "$@"
  ) >"$log" 2>&1 &
  pids+=("$!")
  logs+=("$log")
}

pids=()
logs=()
check macosx "$macosx_sdk" arm64-apple-macosx15.0 "${common[@]}"
check iphoneos "$iphoneos_sdk" arm64-apple-ios26.0 "${common[@]}" "${widget_sources[@]}"
check watchos "$watchos_sdk" arm64-apple-watchos26.0 "${common[@]}"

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

if (( use_cache == 1 )); then
  after_sources=("${(@f)$(find Shared -name '*.swift' | LC_ALL=C sort)}")
  after_key="$(compute_cache_key "${after_sources[@]}")"
  if [[ "$after_key" == "$cache_key" ]]; then
    if mkdir -p "$cache_dir" 2>/dev/null; then
      local_tmp="$(mktemp "$cache_dir/.stamp.XXXXXX" 2>/dev/null || true)"
      if [[ -n "$local_tmp" ]]; then
        printf '%s\n' "$cache_key" > "$local_tmp"
        mv -f "$local_tmp" "$stamp" 2>/dev/null || rm -f "$local_tmp"
      fi
    fi
  fi
fi

echo "Shared/ typechecks on macOS, iOS, and watchOS."
