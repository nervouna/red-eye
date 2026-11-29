#!/usr/bin/env bash
set -euo pipefail

CONFIGURATION="release"
OUTPUT_DIR="build"
MAX_RELEASE_BYTES=8388608

while [[ $# -gt 0 ]]; do
    case "$1" in
        --configuration)
            if [[ $# -lt 2 ]]; then
                echo "Missing value for --configuration" >&2
                exit 1
            fi
            CONFIGURATION="$2"
            shift 2
            ;;
        --output)
            if [[ $# -lt 2 ]]; then
                echo "Missing value for --output" >&2
                exit 1
            fi
            OUTPUT_DIR="$2"
            shift 2
            ;;
        *)
            echo "Unknown argument: $1" >&2
            exit 1
            ;;
    esac
done

case "$CONFIGURATION" in
    debug|release) ;;
    *)
        echo "Invalid configuration: $CONFIGURATION (expected debug or release)" >&2
        exit 1
        ;;
esac

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
cd "$REPO_ROOT"

swift build -c "$CONFIGURATION"
BIN_DIR="$(swift build -c "$CONFIGURATION" --show-bin-path)"
EXECUTABLE_PATH="$BIN_DIR/RedEye"

if [[ ! -f "$EXECUTABLE_PATH" ]]; then
    echo "Built executable not found at $EXECUTABLE_PATH" >&2
    exit 1
fi

APP_BUNDLE="$OUTPUT_DIR/Red Eye.app"
CONTENTS_DIR="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"
cp "$EXECUTABLE_PATH" "$MACOS_DIR/RedEye"
cp "$REPO_ROOT/Resources/Info.plist" "$CONTENTS_DIR/Info.plist"
cp "$REPO_ROOT/Resources/AppIcon.icns" "$RESOURCES_DIR/AppIcon.icns"

if [[ "$CONFIGURATION" == "release" ]]; then
    strip -x "$MACOS_DIR/RedEye"
fi

codesign --force --sign - "$APP_BUNDLE"

BUNDLE_BYTES="$(find "$APP_BUNDLE" -type f -exec stat -f %z {} + | awk '{sum += $1} END {print sum + 0}')"
BUNDLE_KIB="$(awk -v b="$BUNDLE_BYTES" 'BEGIN {printf "%.1f", b / 1024}')"
BUNDLE_MIB="$(awk -v b="$BUNDLE_BYTES" 'BEGIN {printf "%.2f", b / 1048576}')"

echo "Bundle: $APP_BUNDLE"
echo "Size: $BUNDLE_BYTES bytes (${BUNDLE_KIB} KiB / ${BUNDLE_MIB} MiB)"

if [[ "$CONFIGURATION" == "release" && "$BUNDLE_BYTES" -gt "$MAX_RELEASE_BYTES" ]]; then
    echo "Release bundle exceeds 8 MiB limit ($BUNDLE_BYTES > $MAX_RELEASE_BYTES)" >&2
    exit 1
fi
