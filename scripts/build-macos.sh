#!/bin/bash
set -euo pipefail

project="$(cd "$(dirname "$0")/.." && pwd)"
target_dir="${CARGO_TARGET_DIR:-$project/target}"
output="${1:-$project/dist/Archive Desk.app}"
stage="$(mktemp -d "${TMPDIR:-/tmp}/archive-desk-build.XXXXXXXX")"
trap 'rm -rf "$stage"' EXIT

bundle="$stage/Archive Desk.app"
extension="$bundle/Contents/PlugIns/ArchiveDeskFinder.appex"
extension_sources="$project/macos/FinderExtension"
mkdir -p "$bundle/Contents/MacOS" "$extension/Contents/MacOS" "$(dirname "$output")"

cargo build --release --locked --manifest-path "$project/Cargo.toml" --target-dir "$target_dir"
cp "$target_dir/release/archive-core" "$bundle/Contents/MacOS/archive-core"

export MACOSX_DEPLOYMENT_TARGET=12.0
xcrun swiftc -swift-version 5 -O "$project/macos/ArchiveDesk.swift" -o "$bundle/Contents/MacOS/ArchiveDesk"
xcrun swiftc -swift-version 5 -O -parse-as-library -module-name ArchiveDeskFinder \
    -framework FinderSync -Xlinker -e -Xlinker _NSExtensionMain \
    "$extension_sources/FinderExtension.swift" -o "$extension/Contents/MacOS/ArchiveDeskFinder"
cp "$project/macos/Info.plist" "$bundle/Contents/Info.plist"
cp "$extension_sources/Info.plist" "$extension/Contents/Info.plist"

plutil -lint "$bundle/Contents/Info.plist" "$extension/Contents/Info.plist"
codesign --force --sign - "$bundle/Contents/MacOS/archive-core"
codesign --force --sign - --entitlements "$extension_sources/Sandbox.entitlements" "$extension"
codesign --force --sign - "$bundle"
codesign --verify --deep --strict "$bundle"
ditto "$bundle" "$output"
printf '%s\n' "$output"
