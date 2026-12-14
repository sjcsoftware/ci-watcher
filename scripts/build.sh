#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
version="$(cat VERSION)"
architecture="$(uname -m)"
if [[ ${1:-} == --universal ]]; then
    architectures=(arm64 x86_64)
elif [[ $# == 0 ]]; then
    architectures=("$architecture")
else
    echo "Usage: scripts/build.sh [--universal]" >&2
    exit 2
fi

binaries=()
for architecture in "${architectures[@]}"; do
    options=(-c release --triple "$architecture-apple-macosx14.0" --scratch-path ".build/release-$architecture")
    swift build "${options[@]}" --product CIWatcher
    binaries+=("$(swift build "${options[@]}" --show-bin-path)/CIWatcher")
done

mkdir -p dist
stage="$(mktemp -d "$PWD/dist/.build.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
app="$stage/CIWatcher.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp Resources/Info.plist "$app/Contents/Info.plist"
plutil -replace CFBundleShortVersionString -string "$version" "$app/Contents/Info.plist"
plutil -replace CFBundleVersion -string "$version" "$app/Contents/Info.plist"
if [[ ${#binaries[@]} == 1 ]]; then
    cp "${binaries[0]}" "$app/Contents/MacOS/CIWatcher"
else
    lipo -create "${binaries[@]}" -output "$app/Contents/MacOS/CIWatcher"
fi
install -m 755 install.sh "$app/Contents/Resources/ci-watcher"
codesign --force --sign - --entitlements Resources/CIWatcher.entitlements "$app"
codesign --verify --strict "$app"
ditto -c -k --keepParent "$app" "$stage/CIWatcher.zip"

rm -rf dist/CIWatcher.app
mv "$app" dist/CIWatcher.app
mv -f "$stage/CIWatcher.zip" dist/CIWatcher.zip
printf 'Built CIWatcher %s in dist/CIWatcher.app and dist/CIWatcher.zip\n' "$version"
