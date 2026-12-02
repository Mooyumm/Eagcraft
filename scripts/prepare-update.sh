#!/bin/bash
# Prepare a signed update locally. This script never publishes or edits the live feed.
set -euo pipefail
if [[ $# -ne 3 || -z "${SPARKLE_BIN:-}" ]]; then
  echo 'Usage: SPARKLE_BIN=/path/to/Sparkle/bin scripts/prepare-update.sh App.app release-tag output-directory' >&2
  exit 2
fi
app_path="$1"
release_tag="$2"
output_dir="$3"
if [[ ! "$release_tag" =~ ^[A-Za-z0-9._-]+$ ]]; then
  echo 'Release tag must contain only letters, numbers, dots, underscores or hyphens.' >&2
  exit 2
fi
repo_root="$(cd "$(dirname "$0")/.." && pwd)"
info_plist="$app_path/Contents/Info.plist"
bundle_id="$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$info_plist")"
build_version="$(/usr/libexec/PlistBuddy -c 'Print CFBundleVersion' "$info_plist")"
if [[ "$bundle_id" != 'com.mooyumm.InspirationLibrary' || ! "$build_version" =~ ^[0-9]+$ ]]; then
  echo 'Expected an InspirationLibrary app with an integer build number.' >&2
  exit 1
fi
public_key="$("$SPARKLE_BIN/generate_keys" --account com.mooyumm.Eagcraft.sparkle -p)"
embedded_key="$(/usr/libexec/PlistBuddy -c 'Print SUPublicEDKey' "$info_plist")"
if [[ "$public_key" != "$embedded_key" ]]; then
  echo 'The signing key does not match the public key embedded in this app.' >&2
  exit 1
fi
codesign --verify --deep --strict "$app_path"
if [[ -e "$output_dir" ]]; then
  echo 'Use a new output directory to avoid replacing an existing release.' >&2
  exit 1
fi
mkdir -p "$output_dir"
archive_path="$output_dir/Eagcraft-build-$build_version.zip"
ditto -c -k --sequesterRsrc --keepParent "$app_path" "$archive_path"
cp "$repo_root/updates/appcast.xml" "$output_dir/appcast.xml"
"$SPARKLE_BIN/generate_appcast" \
  --account com.mooyumm.Eagcraft.sparkle \
  --download-url-prefix "https://github.com/Mooyumm/Eagcraft/releases/download/$release_tag/" \
  --link 'https://github.com/Mooyumm/Eagcraft/releases' \
  --maximum-deltas 0 "$output_dir"
shasum -a 256 "$archive_path" > "$output_dir/SHA256SUMS.txt"
echo "Prepared $archive_path and $output_dir/appcast.xml. Upload the archive to the matching GitHub Release before publishing the feed."
