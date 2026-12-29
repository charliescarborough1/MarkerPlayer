#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")"
project_dir="$PWD"

if [[ "$(uname -s)" != Darwin ]]; then
    printf '%s\n' "MarkerPlayer requires macOS to build a DMG installer." >&2
    exit 1
fi

rebuild=false
universal=false
while [[ $# -gt 0 ]]; do
    case "$1" in
        --build)
            rebuild=true
            ;;
        --universal)
            rebuild=true
            universal=true
            ;;
        *)
            printf '%s\n' "Usage: ./build-dmg.sh [--build] [--universal]" >&2
            exit 2
            ;;
    esac
    shift
done

app_path="$project_dir/dist/MarkerPlayer.app"
if [[ "$rebuild" == true || ! -d "$app_path" ]]; then
    if [[ "$universal" == true ]]; then
        ./build.sh --universal
    else
        ./build.sh
    fi
fi

/usr/bin/codesign --verify --strict "$app_path"

version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app_path/Contents/Info.plist")"
dmg_name="MarkerPlayer-${version}.dmg"
dmg_path="$project_dir/dist/$dmg_name"

mkdir -p .build/local-tmp dist
export TMPDIR="$project_dir/.build/local-tmp"

stage="$(mktemp -d "$project_dir/.build/dmg.XXXXXX")"
trap 'rm -rf "$stage"' EXIT

content="$stage/content"
mkdir -p "$content"
ditto "$app_path" "$content/MarkerPlayer.app"
ln -s /Applications "$content/Applications"

if [[ -f "$project_dir/Resources/MarkerPlayer.icns" ]]; then
    cp "$project_dir/Resources/MarkerPlayer.icns" "$content/.VolumeIcon.icns"
    if setfile="$(xcrun --find SetFile 2>/dev/null)"; then
        "$setfile" -a C "$content"
    fi
fi

tmp_dmg="$stage/$dmg_name"
/usr/bin/hdiutil create \
    -volname "MarkerPlayer" \
    -srcfolder "$content" \
    -ov \
    -format UDZO \
    -imagekey zlib-level=9 \
    "$tmp_dmg"

/usr/bin/hdiutil verify "$tmp_dmg"

mv -f "$tmp_dmg" "$dmg_path"
printf '\nBuilt %s\n' "$dmg_path"
