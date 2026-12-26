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
CONFIG="${1:-Release}"
ARCH="$(uname -m)"
APP_NAME="Tokenroom"
ASSETS="$ROOT/Tokenroom/Assets.xcassets"

if [[ -n "${TOKENROOM_JOBS:-}" ]]; then
  if [[ ! "$TOKENROOM_JOBS" =~ ^[1-9][0-9]*$ ]]; then
    echo "Invalid TOKENROOM_JOBS value '$TOKENROOM_JOBS' (expected positive integer)" >&2
    exit 2
  fi
fi

SWIFTC_BUILD_DIR=""
SWIFTC_BUILD_KEEP=0
DD_LOCK_FD=""
cleanup_build_tmp() {
  if [[ -n "$SWIFTC_BUILD_DIR" && "$SWIFTC_BUILD_KEEP" != "1" ]]; then
    rm -rf "$SWIFTC_BUILD_DIR"
  fi
  if [[ -n "$DD_LOCK_FD" ]]; then
    zsystem flock -u "$DD_LOCK_FD" 2>/dev/null || true
    DD_LOCK_FD=""
  fi
}
trap cleanup_build_tmp EXIT

xcconfig_value() {
  local file="$1" key="$2"
  [[ -f "$file" ]] || return 0
  sed -n -E "s/^[[:space:]]*${key}[[:space:]]*=[[:space:]]*([^/]*).*/\1/p" "$file" | tail -1 | sed -E 's/[[:space:]]+$//'
}

resolve_local_xcconfig() {
  if [[ -f "$ROOT/Config/Local.xcconfig" ]]; then
    echo "$ROOT/Config/Local.xcconfig"
    return
  fi
  if [[ -f "$ROOT/.git" ]] && [[ "${TOKENROOM_SKIP_INSTALL:-0}" != "1" || "${TOKENROOM_INHERIT_LOCAL_XCCONFIG:-0}" == "1" ]]; then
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

install_app() {
  local app="$1"
  if [[ "${TOKENROOM_SKIP_INSTALL:-0}" == "1" ]]; then
    echo "Built $app (installation skipped)"
    return
  fi
  local user_dest="$HOME/Applications/$APP_NAME.app"
  local system_dest="/Applications/$APP_NAME.app"

  mkdir -p "$HOME/Applications"
  rm -rf "$user_dest"
  cp -R "$app" "$user_dest"
  echo "Installed $user_dest"

  if rm -rf "$system_dest" 2>/dev/null && cp -R "$app" "$system_dest" 2>/dev/null; then
    echo "Installed $system_dest"
  else
    echo "Couldn't write $system_dest (needs permission). Using $user_dest."
  fi
}

xcode_developer_dir() {
  local developer="${DEVELOPER_DIR:-}"
  if [[ -n "$developer" && -d "$developer" ]]; then
    echo "$developer"
  elif [[ -d /Applications/Xcode.app/Contents/Developer ]]; then
    echo /Applications/Xcode.app/Contents/Developer
  elif [[ -d /Applications/Xcode-beta.app/Contents/Developer ]]; then
    echo /Applications/Xcode-beta.app/Contents/Developer
  fi
}

build_with_xcode() {
  export DEVELOPER_DIR="$1"
  local project="$ROOT/$APP_NAME.xcodeproj"
  local local_xcconfig signing
  local_xcconfig="$(resolve_local_xcconfig)"
  signing=""
  if [[ -n "$local_xcconfig" ]]; then
    signing="$(xcconfig_value "$local_xcconfig" TOKENROOM_MAC_SIGNING)"
  fi
  if [[ -z "$signing" ]]; then
    signing="$(xcconfig_value "$ROOT/Config/MacSigning.xcconfig" TOKENROOM_MAC_SIGNING)"
  fi
  signing="${signing:-adhoc}"
  echo "Building with Xcode ($CONFIG, $signing signing)"

  local extra_args=()
  [[ "$signing" == "adhoc" ]] || extra_args+=(-allowProvisioningUpdates)
  if [[ -n "$local_xcconfig" && "$local_xcconfig" != "$ROOT/Config/Local.xcconfig" ]]; then
    extra_args+=(-xcconfig "$local_xcconfig")
  fi
  if [[ -n "${TOKENROOM_JOBS:-}" ]]; then
    extra_args+=(-jobs "$TOKENROOM_JOBS")
  fi

  local fast_flags=(
    COMPILER_INDEX_STORE_ENABLE=NO
    ENABLE_PREVIEWS=NO
    SWIFT_EMIT_LOC_STRINGS=NO
  )
  if [[ "$CONFIG" == "Debug" ]]; then
    fast_flags+=(ENABLE_DEBUG_DYLIB=NO)
  fi

  mkdir -p "$DERIVED"
  : >> "$DERIVED/.tokenroom-build.lock"
  zsystem flock -f DD_LOCK_FD "$DERIVED/.tokenroom-build.lock"
  xcodebuild \
    -project "$project" \
    -scheme "$APP_NAME" \
    -configuration "$CONFIG" \
    -derivedDataPath "$DERIVED" \
    -destination "platform=macOS,arch=$ARCH" \
    "${extra_args[@]}" \
    "${fast_flags[@]}" \
    build

  local app="$DERIVED/Build/Products/$CONFIG/$APP_NAME.app"
  codesign --verify --strict "$app"
  local authority
  authority="$(codesign -dvv "$app" 2>&1 | awk -F= '/^Authority/ && !found { print $2; found = 1 }')"
  echo "Signature OK (${authority:-ad-hoc})"
  install_app "$app"
}

copy_loose_images() {
  local res="$1" set name suffix
  for set in "$ASSETS"/*.imageset(N) "$ROOT/Shared/UI/ProviderIcons.xcassets"/*.imageset(N); do
    name="${set:t:r}"
    [[ -f "$set/$name.svg" ]] && cp "$set/$name.svg" "$res/$name.svg"
    for suffix in "" "@2x" "@3x"; do
      [[ -f "$set/$name$suffix.png" ]] && cp "$set/$name$suffix.png" "$res/$name$suffix.png"
    done
    [[ -f "$set/$name-32.png" ]] && cp "$set/$name-32.png" "$res/$name.png"
    [[ -f "$set/$name-64.png" ]] && cp "$set/$name-64.png" "$res/$name@2x.png"
  done
  return 0
}

write_info_plist() {
  local plist="$1" bundle_id="$2" version="$3" build="$4"
  cat > "$plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleDevelopmentRegion</key>
	<string>en</string>
	<key>CFBundleDisplayName</key>
	<string>$APP_NAME</string>
	<key>CFBundleExecutable</key>
	<string>$APP_NAME</string>
	<key>CFBundleIconFile</key>
	<string>AppIcon</string>
	<key>CFBundleIdentifier</key>
	<string>$bundle_id</string>
	<key>CFBundleInfoDictionaryVersion</key>
	<string>6.0</string>
	<key>CFBundleName</key>
	<string>$APP_NAME</string>
	<key>CFBundlePackageType</key>
	<string>APPL</string>
	<key>CFBundleShortVersionString</key>
	<string>$version</string>
	<key>CFBundleVersion</key>
	<string>$build</string>
	<key>LSApplicationCategoryType</key>
	<string>public.app-category.utilities</string>
	<key>LSMinimumSystemVersion</key>
	<string>15.0</string>
	<key>LSUIElement</key>
	<true/>
	<key>NSHumanReadableCopyright</key>
	<string>$APP_NAME contributors</string>
	<key>NSPrincipalClass</key>
	<string>NSApplication</string>
</dict>
</plist>
PLIST
}

build_with_swiftc() {
  local sdk app res
  sdk="$(xcrun --sdk macosx --show-sdk-path)"
  SWIFTC_BUILD_DIR="$(mktemp -d "${TMPDIR:-/tmp}/tokenroom-build.XXXXXX")"
  app="$SWIFTC_BUILD_DIR/$APP_NAME.app"
  res="$app/Contents/Resources"
  mkdir -p "$app/Contents/MacOS" "$res"

  local version build_number prefix
  version="$(xcconfig_value "$ROOT/Config/Version.xcconfig" TOKENROOM_MAC_VERSION)"
  build_number="$(xcconfig_value "$ROOT/Config/Version.xcconfig" TOKENROOM_MAC_BUILD)"
  prefix="$(xcconfig_value "$ROOT/Config/Base.xcconfig" TOKENROOM_BUNDLE_PREFIX)"

  local dirs=() dir
  for dir in Tokenroom Shared/Core Shared/Relay Shared/UI Shared/APIKeys; do
    [[ -d "$ROOT/$dir" ]] && dirs+=("$ROOT/$dir")
  done
  local sources=("${(@f)$(find "${dirs[@]}" -name '*.swift' | sort)}")

  local host_cpus jobs
  host_cpus="$(sysctl -n hw.ncpu 2>/dev/null || echo 4)"
  jobs="${TOKENROOM_JOBS:-$host_cpus}"

  local opt_flags=()
  if [[ "$CONFIG" == "Debug" ]]; then
    opt_flags=(-Onone -j "$jobs")
  elif (( host_cpus >= 8 )); then
    opt_flags=(-O -j "$jobs")
  else
    opt_flags=(-O -whole-module-optimization -num-threads "$jobs")
  fi

  echo "Building with swiftc ($CONFIG, ${opt_flags[*]}) and $sdk (no Xcode needed)"
  swiftc \
    -sdk "$sdk" \
    -target "${ARCH}-apple-macosx15.0" \
    -parse-as-library \
    "${opt_flags[@]}" \
    -swift-version 6 \
    -lsqlite3 \
    -o "$app/Contents/MacOS/$APP_NAME" \
    "${sources[@]}"

  echo -n 'APPL????' > "$app/Contents/PkgInfo"
  write_info_plist "$app/Contents/Info.plist" "${prefix:-app.tokenroom}.mac" "${version:-0.0.0}" "${build_number:-1}"

  local icon_tmp iconset
  icon_tmp="$(mktemp -d "${TMPDIR:-/tmp}/TokenroomIcon.XXXXXX")"
  iconset="$icon_tmp/AppIcon.iconset"
  mkdir -p "$iconset"
  cp "$ASSETS/AppIcon.appiconset/"*.png "$iconset/"
  iconutil -c icns "$iconset" -o "$res/AppIcon.icns"
  rm -rf "$icon_tmp"
  copy_loose_images "$res"

  codesign --force --sign - --entitlements "$ROOT/Tokenroom/Tokenroom.entitlements" --options runtime "$app"
  codesign --verify --strict "$app"
  install_app "$app"
  if [[ "${TOKENROOM_SKIP_INSTALL:-0}" == "1" ]]; then
    SWIFTC_BUILD_KEEP=1
  fi
}

developer="$(xcode_developer_dir)"
if [[ "${TOKENROOM_FORCE_SWIFTC:-0}" != "1" && -n "$developer" ]] && DEVELOPER_DIR="$developer" command -v xcodebuild >/dev/null 2>&1; then
  build_with_xcode "$developer"
else
  build_with_swiftc
fi
