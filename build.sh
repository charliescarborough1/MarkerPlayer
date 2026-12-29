#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")"
project_dir="$PWD"

if [[ "$(uname -s)" != Darwin ]]; then
    printf '%s\n' "MarkerPlayer requires macOS and the Apple Command Line Tools." >&2
    exit 1
fi

mode=native
if [[ "${1:-}" == --universal ]]; then
    mode=universal
    shift
fi
if [[ $# -ne 0 ]]; then
    printf '%s\n' "Usage: ./build.sh [--universal]" >&2
    exit 2
fi

mkdir -p .build/local-tmp .build/module-cache dist
export TMPDIR="$project_dir/.build/local-tmp"
export CLANG_MODULE_CACHE_PATH="$project_dir/.build/module-cache"
export SWIFTPM_MODULECACHE_OVERRIDE="$project_dir/.build/module-cache"

sdk="$(xcrun --sdk macosx --show-sdk-path)"
swift="$(xcrun --find swift)"
stage="$(mktemp -d "$project_dir/.build/bundle.XXXXXX")"
trap 'rm -rf "$stage"' EXIT

bundle="$stage/MarkerPlayer.app"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
install -m 644 Resources/Info.plist "$bundle/Contents/Info.plist"
install -m 644 Resources/MarkerPlayer.icns "$bundle/Contents/Resources/MarkerPlayer.icns"
printf '%s' 'APPL????' > "$bundle/Contents/PkgInfo"

compile() {
    local architecture="$1"
    local scratch="$project_dir/.build/release-$architecture"
    local options=(
        --configuration release
        --scratch-path "$scratch"
        --cache-path "$project_dir/.build/swiftpm-cache"
        --config-path "$project_dir/.build/swiftpm-config"
        --security-path "$project_dir/.build/swiftpm-security"
        --sdk "$sdk"
        --triple "$architecture-apple-macosx14.0"
        --jobs 2
        --product MarkerPlayer
    )
    "$swift" build "${options[@]}" >&2
    "$swift" build "${options[@]}" --show-bin-path
}

binary="$bundle/Contents/MacOS/MarkerPlayer"
if [[ "$mode" == universal ]]; then
    intel="$(compile x86_64)"
    arm="$(compile arm64)"
    xcrun lipo -create "$intel/MarkerPlayer" "$arm/MarkerPlayer" -output "$binary"
    xcrun lipo "$binary" -verify_arch x86_64 arm64
    chmod 755 "$binary"
else
    native="$(compile "$(uname -m)")"
    install -m 755 "$native/MarkerPlayer" "$binary"
fi

/usr/bin/plutil -lint "$bundle/Contents/Info.plist"
/usr/bin/codesign --force --sign - "$bundle"
/usr/bin/codesign --verify --strict "$bundle"

# Publish only after verification. Keep the previous app during the move.
destination="$project_dir/dist/MarkerPlayer.app"
if [[ -e "$destination" ]]; then
    mv "$destination" "$stage/Previous.app"
fi
if ! mv "$bundle" "$destination"; then
    if [[ -e "$stage/Previous.app" ]]; then mv "$stage/Previous.app" "$destination"; fi
    exit 1
fi
printf '\nBuilt %s\n' "$destination"
