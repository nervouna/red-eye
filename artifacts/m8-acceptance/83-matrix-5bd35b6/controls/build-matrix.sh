#!/usr/bin/env bash
set -euo pipefail

matrix="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
repo="$(git -C "$matrix" rev-parse --show-toplevel)"
base=5bd35b61d3561e99dabe39d1c0bc4f4216935f1b
stock="$matrix/stock-scenes.patch"
editor="$matrix/editor-only.patch"
app_source=Sources/RedEye/RedEyeApp.swift
workspace_source=Sources/RedEyeKit/UI/ConversationWorkspaceView.swift

run="$(mktemp -d "$matrix/run.XXXXXX")"
printf 'Matrix: %s\nBase: %s\n' "$run" "$base"
pristine="$run/source/pristine"
mkdir -p "$pristine" "$run/home" "$run/tmp" "$run/artifacts" "$run/verification"
git -C "$repo" archive "$base" | tar -xf - -C "$pristine"

apply_patch() {
    local source="$1"
    shift
    GIT_CEILING_DIRECTORIES="$run/source" git -C "$source" apply "$@"
}

prepare_cell() {
    local cell="$1"
    shift
    local source="$run/source/$cell"
    cp -Rp "$pristine" "$source"
    apply_patch "$source" --check --whitespace=error-all "$@"
    apply_patch "$source" --whitespace=error-all "$@"
    apply_patch "$source" --reverse --check "$@"
    cmp "$pristine/scripts/build-app.sh" "$source/scripts/build-app.sh"
}

verify_source() {
    local cell="$1"
    shift
    local source="$run/source/$cell"
    local log="$run/verification/$cell-source.txt"
    local status=0
    LC_ALL=C diff -qr "$pristine" "$source" > "$log" || status=$?
    [[ "$status" -eq 1 ]]
    for path in "$@"; do
        printf 'Files %s/%s and %s/%s differ\n' "$pristine" "$path" "$source" "$path"
    done | diff -u - "$log"
}

prepare_cell full-stock "$stock"
prepare_cell editor-full "$editor"
prepare_cell editor-stock "$stock" "$editor"
verify_source full-stock "$app_source"
verify_source editor-full "$workspace_source"
verify_source editor-stock "$app_source" "$workspace_source"
cmp "$run/source/full-stock/$app_source" "$run/source/editor-stock/$app_source"
cmp "$run/source/editor-full/$workspace_source" "$run/source/editor-stock/$workspace_source"
cmp <(awk '/^enum ComposerEditorLayout / { show = 1 } show' "$pristine/$workspace_source") \
    <(awk '/^enum ComposerEditorLayout / { show = 1 } show' "$run/source/editor-full/$workspace_source")

export HOME="$run/home"
export CFFIXED_USER_HOME="$HOME"
export TMPDIR="$run/tmp/"

summary="$run/bundles.tsv"
printf 'Cell\tBundle bytes\tExecutable SHA256\tArchitecture\tBundle\n' > "$summary"

build_cell() {
    local cell="$1"
    local output="$run/artifacts/$cell"
    local app="$output/Red Eye.app"
    local exe="$app/Contents/MacOS/RedEye"
    local log="$run/verification/$cell-bundle.txt"
    local bytes sha arch

    printf 'Building %s\n' "$cell"
    (
        cd "$run/source/$cell"
        ./scripts/build-app.sh --configuration release --output "$output"
    ) 2>&1 | tee "$run/verification/$cell-build.txt"

    codesign --verify --deep --strict --verbose=2 "$app" 2>&1 | tee "$log"
    file "$exe" | tee -a "$log"
    arch="$(lipo -archs "$exe")"
    [[ "$arch" == arm64 ]]
    bytes="$(find "$app" -type f -exec stat -f %z {} + | awk '{sum += $1} END {print sum + 0}')"
    sha="$(shasum -a 256 "$exe" | awk '{print $1}')"
    printf '%s\t%s\t%s\t%s\t%s\n' "$cell" "$bytes" "$sha" "$arch" "$app" | tee -a "$summary"
}

build_cell full-stock
build_cell editor-full
build_cell editor-stock
[[ "$(awk -F '\t' 'NR > 1 { hashes[$3] = 1 } END { print length(hashes) }' "$summary")" == 3 ]]
printf 'Verified three distinct signed arm64 bundles: %s\n' "$summary"
