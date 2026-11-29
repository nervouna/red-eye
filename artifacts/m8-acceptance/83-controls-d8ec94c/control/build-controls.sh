#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "$0")" && pwd)"
repo="$(cd "$root/../.." && pwd)"

for variant in stock no-restore-bitmap; do
    bundle="$root/$variant/Editor Control.app"
    contents="$bundle/Contents"
    mkdir -p "$contents/MacOS" "$contents/Resources"
    cp "$repo/Resources/Info.plist" "$contents/Info.plist"
    cp "$repo/Resources/AppIcon.icns" "$contents/Resources/AppIcon.icns"
    /usr/libexec/PlistBuddy -c 'Set :CFBundleName Editor Control' "$contents/Info.plist"
    /usr/libexec/PlistBuddy -c 'Set :CFBundleIdentifier com.redeye.m8-editor-control' "$contents/Info.plist"
    flags=()
    if [[ "$variant" == no-restore-bitmap ]]; then
        flags=(-D OMIT_RESTORE_BITMAP)
    fi
    xcrun swiftc -swift-version 6 -warnings-as-errors -parse-as-library -target arm64-apple-macos15.0 -O \
        ${flags[@]+"${flags[@]}"} "$root/EditorControl.swift" -o "$contents/MacOS/RedEye"
    strip -x "$contents/MacOS/RedEye"
    codesign --force --sign - "$bundle"
    codesign --verify --deep --strict "$bundle"
    file "$contents/MacOS/RedEye"
done
