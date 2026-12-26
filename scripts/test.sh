#!/bin/zsh
set -euo pipefail
zmodload zsh/system

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PHYSICAL_ROOT="$(cd "$ROOT" && pwd -P)"
if [[ -n "${DERIVED_DATA_PATH:-}" ]]; then
  DERIVED="$DERIVED_DATA_PATH"
elif [[ -f "$ROOT/.git" ]]; then
  worktree_hash="$(printf '%s' "$PHYSICAL_ROOT" | shasum -a 256 | cut -c1-12)"
  DERIVED="$HOME/Library/Developer/Xcode/DerivedData/Tokenroom-wt-$worktree_hash"
else
  DERIVED="$HOME/Library/Developer/Xcode/DerivedData/Tokenroom"
fi

LANE="all"
CHANGED_ONLY=0
SIGNED_MOBILE=0
WORKERS="${TOKENROOM_TEST_WORKERS:-}"
JOBS="${TOKENROOM_JOBS:-}"
POOL_SIZE="${TOKENROOM_SIM_POOL_SIZE:-4}"

while (( $# > 0 )); do
  case "$1" in
    mac|mobile|all) LANE="$1"; shift ;;
    --changed) CHANGED_ONLY=1; shift ;;
    --signed) SIGNED_MOBILE=1; shift ;;
    --workers) WORKERS="$2"; shift 2 ;;
    --jobs) JOBS="$2"; shift 2 ;;
    *) echo "Usage: scripts/test.sh [mac|mobile|all] [--changed] [--signed] [--workers N] [--jobs N]" >&2; exit 2 ;;
  esac
done

if [[ -n "$JOBS" && ! "$JOBS" =~ ^[1-9][0-9]*$ ]]; then
  echo "Invalid --jobs / TOKENROOM_JOBS value '$JOBS' (expected positive integer)" >&2
  exit 2
fi
if [[ -n "$WORKERS" && ! "$WORKERS" =~ ^[1-9][0-9]*$ ]]; then
  echo "Invalid --workers / TOKENROOM_TEST_WORKERS value '$WORKERS' (expected positive integer)" >&2
  exit 2
fi

ncpu="$(sysctl -n hw.ncpu 2>/dev/null || echo 4)"
WORKERS_EXPLICIT=0
if [[ -n "$WORKERS" ]]; then
  WORKERS_EXPLICIT=1
fi

DMG_DIR=""
DMG_MOUNT=""
MOBILE_TMP=""
BOOT_PID=""
LEASED_SIM_UDID=""
LEASED_SIM_FD=""
DD_LOCK_FD=""
MAC_SLOT_FD=""

cleanup() {
  if [[ -n "$BOOT_PID" ]]; then
    wait "$BOOT_PID" >/dev/null 2>&1 || true
    BOOT_PID=""
  fi
  if [[ -n "$LEASED_SIM_UDID" && -n "$MOBILE_TMP" && -f "$MOBILE_TMP/boot-owned" ]]; then
    xcrun simctl shutdown "$LEASED_SIM_UDID" >/dev/null 2>&1 || true
  fi
  if [[ -n "$LEASED_SIM_FD" ]]; then
    zsystem flock -u "$LEASED_SIM_FD" 2>/dev/null || true
    LEASED_SIM_FD=""
  fi
  if [[ -n "$MAC_SLOT_FD" ]]; then
    zsystem flock -u "$MAC_SLOT_FD" 2>/dev/null || true
    MAC_SLOT_FD=""
  fi
  if [[ -n "$DMG_MOUNT" ]]; then
    hdiutil detach "$DMG_MOUNT" -force >/dev/null 2>&1 || true
  fi
  if [[ -n "$DMG_DIR" ]]; then
    rm -rf "$DMG_DIR"
  fi
  if [[ -n "$MOBILE_TMP" ]]; then
    rm -rf "$MOBILE_TMP"
  fi
  if [[ -n "$DD_LOCK_FD" ]]; then
    zsystem flock -u "$DD_LOCK_FD" 2>/dev/null || true
    DD_LOCK_FD=""
  fi
}
trap cleanup EXIT

acquire_mac_slot_and_workers() {
  local slot_dir="$HOME/Library/Caches/Tokenroom/mac-test-slots"
  mkdir -p "$slot_dir"
  local i fd busy=0
  for i in 1 2 3 4 5 6; do
    : >> "$slot_dir/slot-$i.lock"
    if zsystem flock -t 0 -f fd "$slot_dir/slot-$i.lock" 2>/dev/null; then
      if [[ -z "$MAC_SLOT_FD" ]]; then
        MAC_SLOT_FD="$fd"
        (( busy += 1 ))
      else
        zsystem flock -u "$fd" 2>/dev/null || true
      fi
    else
      (( busy += 1 ))
    fi
  done
  if (( WORKERS_EXPLICIT == 0 )); then
    local target=$(( ncpu / (busy > 1 ? busy * 2 : 2) ))
    if (( busy <= 1 )); then
      target=$(( ncpu > 4 ? 4 : (ncpu < 2 ? 2 : ncpu) ))
    elif (( target < 2 )); then
      target=2
    elif (( target > 4 )); then
      target=4
    fi
    WORKERS="$target"
  fi
}

acquire_derived_lock() {
  mkdir -p "$DERIVED"
  : >> "$DERIVED/.tokenroom-build.lock"
  zsystem flock -f DD_LOCK_FD "$DERIVED/.tokenroom-build.lock"
}

resolve_changed_lanes() {
  python3 -B - "$ROOT" <<'PY'
import importlib.util
from pathlib import Path
import subprocess
import sys

root = Path(sys.argv[1])
spec = importlib.util.spec_from_file_location("ci_changes", root / "scripts" / "ci-changes.py")
ci_changes = importlib.util.module_from_spec(spec)
spec.loader.exec_module(ci_changes)

def git_bytes(*args):
    return subprocess.check_output(["git", "-C", str(root), *args], stderr=subprocess.DEVNULL)

base_probe = subprocess.run(["git", "-C", str(root), "merge-base", "origin/main", "HEAD"], capture_output=True, text=True)
if base_probe.returncode != 0 or not base_probe.stdout.strip():
    print("mac mobile")
    raise SystemExit(0)

merge_base = base_probe.stdout.strip()
files = set()
for cmd in (
    ("diff", "--no-ext-diff", "--no-renames", "--name-only", "-z", merge_base, "HEAD", "--"),
    ("diff", "--no-ext-diff", "--no-renames", "--name-only", "-z", "--cached", "--"),
    ("diff", "--no-ext-diff", "--no-renames", "--name-only", "-z", "--"),
    ("ls-files", "--others", "--exclude-standard", "-z"),
):
    raw = git_bytes(*cmd)
    for item in raw.split(b"\0"):
        if item:
            files.add(item.decode("utf-8"))

if not files:
    print("")
    raise SystemExit(0)

lanes = ci_changes.affected_lanes(sorted(files))
print(" ".join(lanes))
PY
}

resolve_local_xcconfig() {
  if [[ -f "$ROOT/Config/Local.xcconfig" ]]; then
    echo "$ROOT/Config/Local.xcconfig"
    return
  fi
  if [[ -f "$ROOT/.git" ]]; then
    local common_git primary_root
    common_git="$(git -C "$ROOT" rev-parse --path-format=absolute --git-common-dir 2>/dev/null || true)"
    if [[ -n "$common_git" ]]; then
      primary_root="$(dirname "$common_git")"
      if [[ -f "$primary_root/Config/Local.xcconfig" ]]; then
        echo "$primary_root/Config/Local.xcconfig"
        return
      fi
    fi
  fi
}

lease_pool_simulator() {
  local pool_dir="$HOME/Library/Caches/Tokenroom/sim-pool"
  mkdir -p "$pool_dir"
  local slot=1 fd udid
  while (( slot <= POOL_SIZE )); do
    local lockfile="$pool_dir/slot-$slot.lock"
    : >> "$lockfile"
    if zsystem flock -t 0 -f fd "$lockfile" 2>/dev/null; then
      if udid="$(ensure_pool_simulator "$pool_dir/slot-$slot.udid" "Tokenroom-Local-Pool-$slot" 0)"; then
        LEASED_SIM_FD="$fd"
        LEASED_SIM_UDID="$udid"
        return 0
      fi
      zsystem flock -u "$fd" 2>/dev/null || true
    fi
    (( slot += 1 ))
  done

  local fallback_lock="$pool_dir/slot-1.lock"
  : >> "$fallback_lock"
  echo "Waiting for a free Tokenroom local simulator pool slot..."
  zsystem flock -f fd "$fallback_lock"
  LEASED_SIM_FD="$fd"
  LEASED_SIM_UDID="$(ensure_pool_simulator "$pool_dir/slot-1.udid" "Tokenroom-Local-Pool-1" 1)"
}

ensure_pool_simulator() {
  local udid_file="$1" sim_prefix="$2" allow_replace="${3:-0}"
  python3 -B - "$udid_file" "$sim_prefix" "$allow_replace" <<'PY'
import json
from pathlib import Path
import re
import subprocess
import sys
import uuid

udid_file = Path(sys.argv[1])
sim_prefix = sys.argv[2]
allow_replace = sys.argv[3] == "1"
persisted = udid_file.read_text(encoding="utf-8").strip() if udid_file.is_file() else ""

data = json.loads(subprocess.check_output(["xcrun", "simctl", "list", "devices", "available", "-j"]))
if persisted:
    for runtime, devices in data.get("devices", {}).items():
        if "SimRuntime.iOS" not in runtime:
            continue
        for dev in devices:
            if dev.get("isAvailable") and dev.get("udid") == persisted:
                if dev.get("state") == "Shutdown":
                    print(persisted)
                    raise SystemExit(0)
                if not allow_replace:
                    raise SystemExit(10)
                raise SystemExit("Pool simulator is externally booted; refusing to adopt or overwrite it.")

runtimes = json.loads(subprocess.check_output(["xcrun", "simctl", "list", "runtimes", "-j"])).get("runtimes", [])
ios_runtimes = [r for r in runtimes if r.get("isAvailable") and "SimRuntime.iOS" in r.get("identifier", "")]
ios_runtimes.sort(key=lambda r: tuple(int(n) for n in re.findall(r"\d+", r.get("version", "0"))))
if not ios_runtimes:
    raise SystemExit("No available iOS simulator runtime found")
runtime_id = ios_runtimes[-1]["identifier"]

types = json.loads(subprocess.check_output(["xcrun", "simctl", "list", "devicetypes", "-j"])).get("devicetypes", [])
iphones = [t for t in types if "iPhone" in t.get("name", "")]
iphones.sort(key=lambda t: (tuple(int(n) for n in re.findall(r"\d+", t.get("name", ""))), 1 if "Pro" in t.get("name", "") and "Max" not in t.get("name", "") else 0))
if not iphones:
    raise SystemExit("No available iPhone simulator device type found")
device_type = iphones[-1]["identifier"]

unique_name = f"{sim_prefix}-{uuid.uuid4().hex[:8]}"
udid = subprocess.check_output(["xcrun", "simctl", "create", unique_name, device_type, runtime_id], text=True).strip()
tmp_file = udid_file.with_suffix(".tmp")
tmp_file.write_text(udid + "\n", encoding="utf-8")
tmp_file.replace(udid_file)
print(udid)
PY
}

run_mac_lane() {
  acquire_mac_slot_and_workers
  echo "Running Mac lane (workers=$WORKERS, derived=$DERIVED)"
  DMG_DIR="$(mktemp -d "${TMPDIR:-/tmp}/tokenroom-enospc.XXXXXX")"
  local dmg="$DMG_DIR/enospc.dmg"
  DMG_MOUNT="$(realpath "$DMG_DIR")/mnt"
  local result="$DMG_DIR/MacTests.xcresult"
  mkdir -p "$DMG_MOUNT"
  hdiutil create -size 16m -fs HFS+ -volname TokenroomENOSPC "$dmg" >/dev/null
  hdiutil attach -nobrowse -mountpoint "$DMG_MOUNT" "$dmg" >/dev/null

  local extra_args=()
  if [[ -n "$JOBS" ]]; then
    extra_args+=(-jobs "$JOBS")
  fi

  local test_rc=0
  TEST_RUNNER_TOKENROOM_ENOSPC_VOLUME="$DMG_MOUNT" xcodebuild test \
    -project "$ROOT/Tokenroom.xcodeproj" \
    -scheme Tokenroom \
    -destination 'platform=macOS' \
    -derivedDataPath "$DERIVED" \
    -parallel-testing-enabled YES \
    -parallel-testing-worker-count "$WORKERS" \
    -collect-test-diagnostics never \
    -test-timeouts-enabled YES \
    -default-test-execution-time-allowance 30 \
    -maximum-test-execution-time-allowance 60 \
    -resultBundlePath "$result" \
    "${extra_args[@]}" \
    ONLY_ACTIVE_ARCH=YES \
    SWIFT_COMPILATION_MODE=singlefile \
    COMPILER_INDEX_STORE_ENABLE=NO \
    ENABLE_PREVIEWS=NO \
    SWIFT_EMIT_LOC_STRINGS=NO \
    ENABLE_DEBUG_DYLIB=NO || test_rc=$?

  local summary_rc=0
  if [[ -d "$result" ]]; then
    python3 -B "$ROOT/scripts/ci-test-summary.py" "$result" \
      --title "Mac tests" \
      --min-tests 1344 \
      --require-passed "HistoryQueueFailureTests/testAFullVolumeReportsOutOfSpaceAndTheReadingIsQueuedOnceThereIsRoom()" || summary_rc=$?
  else
    echo "Mac tests produced no result bundle at $result" >&2
    summary_rc=1
  fi

  hdiutil detach "$DMG_MOUNT" -force >/dev/null 2>&1 || true
  DMG_MOUNT=""
  rm -rf "$DMG_DIR"
  DMG_DIR=""
  if [[ -n "$MAC_SLOT_FD" ]]; then
    zsystem flock -u "$MAC_SLOT_FD" 2>/dev/null || true
    MAC_SLOT_FD=""
  fi

  if (( test_rc != 0 )); then
    return "$test_rc"
  fi
  return "$summary_rc"
}

run_mobile_lane() {
  lease_pool_simulator
  MOBILE_TMP="$(mktemp -d "${TMPDIR:-/tmp}/tokenroom-mobile.XXXXXX")"
  local result="$MOBILE_TMP/MobileTests.xcresult"
  local sign_args=()
  local mode_label="unsigned"
  if (( SIGNED_MOBILE == 1 )); then
    local local_xcconfig
    local_xcconfig="$(resolve_local_xcconfig)"
    if [[ -z "$local_xcconfig" ]]; then
      echo "--signed requested but no Config/Local.xcconfig found; refusing unsigned fallback." >&2
      return 2
    fi
    mode_label="signed"
    if [[ "$local_xcconfig" != "$ROOT/Config/Local.xcconfig" ]]; then
      sign_args+=(-xcconfig "$local_xcconfig")
    fi
    sign_args+=(-allowProvisioningUpdates)
  fi
  if [[ "$mode_label" == "unsigned" ]]; then
    sign_args+=(
      CODE_SIGN_IDENTITY="-"
      CODE_SIGNING_REQUIRED=NO
      CODE_SIGN_ENTITLEMENTS=""
      TOKENROOM_CK_CONTAINER=""
    )
  fi
  if [[ -n "$JOBS" ]]; then
    sign_args+=(-jobs "$JOBS")
  fi

  echo "Running Mobile lane ($mode_label, sim=$LEASED_SIM_UDID, derived=$DERIVED)"
  (
    if xcrun simctl boot "$LEASED_SIM_UDID" >/dev/null 2>&1; then
      printf 'owned\n' > "$MOBILE_TMP/boot-owned"
    fi
  ) &
  BOOT_PID=$!

  xcodebuild build-for-testing \
    -project "$ROOT/Tokenroom.xcodeproj" \
    -scheme TokenroomMobile \
    -destination "id=$LEASED_SIM_UDID" \
    -derivedDataPath "$DERIVED" \
    "${sign_args[@]}" \
    ONLY_ACTIVE_ARCH=YES \
    SWIFT_COMPILATION_MODE=singlefile \
    COMPILER_INDEX_STORE_ENABLE=NO \
    ENABLE_PREVIEWS=NO \
    SWIFT_EMIT_LOC_STRINGS=NO \
    ENABLE_DEBUG_DYLIB=NO

  local product
  for product in \
    "$DERIVED/Build/Products/Debug-iphonesimulator/TokenroomMobile.app" \
    "$DERIVED/Build/Products/Debug-iphonesimulator/TokenroomMobile.app/PlugIns/TokenroomWidgets.appex" \
    "$DERIVED/Build/Products/Debug-iphonesimulator/TokenroomMobile.app/Watch/TokenroomWatch.app" \
    "$DERIVED/Build/Products/Debug-iphonesimulator/TokenroomMobile.app/Watch/TokenroomWatch.app/PlugIns/TokenroomWatchWidgets.appex" \
    "$DERIVED/Build/Products/Debug-iphonesimulator/TokenroomMobile.app/PlugIns/TokenroomMobileTests.xctest"; do
    if [[ ! -d "$product" ]]; then
      echo "Expected iPhone/Watch build product missing: $product" >&2
      return 1
    fi
  done

  wait "$BOOT_PID" >/dev/null 2>&1 || true
  BOOT_PID=""
  if [[ ! -f "$MOBILE_TMP/boot-owned" ]]; then
    echo "Failed to boot leased pool simulator $LEASED_SIM_UDID exclusively; refusing to use an externally booted device." >&2
    return 1
  fi
  xcrun simctl bootstatus "$LEASED_SIM_UDID" -b
  xcrun simctl spawn "$LEASED_SIM_UDID" defaults write com.apple.Accessibility ApplicationAccessibilityEnabled -bool true || true
  xcrun simctl spawn "$LEASED_SIM_UDID" defaults write com.apple.Accessibility AccessibilityEnabled -bool true || true

  local test_rc=0
  xcodebuild test-without-building \
    -project "$ROOT/Tokenroom.xcodeproj" \
    -scheme TokenroomMobile \
    -destination "id=$LEASED_SIM_UDID" \
    -derivedDataPath "$DERIVED" \
    -parallel-testing-enabled NO \
    -collect-test-diagnostics never \
    -test-timeouts-enabled YES \
    -default-test-execution-time-allowance 30 \
    -maximum-test-execution-time-allowance 60 \
    -destination-timeout 120 \
    -resultBundlePath "$result" || test_rc=$?

  local summary_rc=0
  if [[ -d "$result" ]]; then
    python3 -B "$ROOT/scripts/ci-test-summary.py" "$result" \
      --title "iPhone tests" \
      --min-tests 77 \
      --require-passed "UsageCloseToLimitTests/testShowMoreMovesTheFifthRunOutFromItsTileToItsRowInTheAccessibilityTree()" \
      --require-passed "MobileStoreTests/testSilentPushSkipsHistoryAndPreferencesWhileKeepingCachedHistoryIntact()" || summary_rc=$?
  else
    echo "iPhone tests produced no result bundle at $result" >&2
    summary_rc=1
  fi

  if [[ -f "$MOBILE_TMP/boot-owned" ]]; then
    xcrun simctl shutdown "$LEASED_SIM_UDID" >/dev/null 2>&1 || true
  fi
  LEASED_SIM_UDID=""
  if [[ -n "$LEASED_SIM_FD" ]]; then
    zsystem flock -u "$LEASED_SIM_FD" 2>/dev/null || true
    LEASED_SIM_FD=""
  fi
  rm -rf "$MOBILE_TMP"
  MOBILE_TMP=""

  if (( test_rc != 0 )); then
    return "$test_rc"
  fi
  return "$summary_rc"
}

lanes=()
if (( CHANGED_ONLY == 1 )); then
  changed_str="$(resolve_changed_lanes)"
  if [[ -z "$changed_str" ]]; then
    echo "No code changes affecting Mac or Mobile lanes; no tests run."
    exit 0
  fi
  lanes=(${=changed_str})
  if [[ "$LANE" != "all" ]]; then
    filtered=()
    for l in "${lanes[@]}"; do
      [[ "$l" == "$LANE" ]] && filtered+=("$l")
    done
    lanes=("${filtered[@]}")
    if (( ${#lanes[@]} == 0 )); then
      echo "No code changes affecting requested lane '$LANE'; no tests run."
      exit 0
    fi
  fi
elif [[ "$LANE" == "all" ]]; then
  lanes=(mac mobile)
else
  lanes=("$LANE")
fi

acquire_derived_lock
for l in "${lanes[@]}"; do
  if [[ "$l" == "mac" ]]; then
    run_mac_lane
  elif [[ "$l" == "mobile" ]]; then
    run_mobile_lane
  fi
done
