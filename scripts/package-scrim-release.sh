#!/bin/zsh
set -euo pipefail

cd "$(dirname "$0")/.."
app="build/Scrim.app"
version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")"
archive="build/Scrim-$version.zip"
checksum="build/SHA256SUMS-$version.txt"

# Check the final, stapled app before creating the distribution archive.
codesign --verify --deep --strict "$app"
xcrun stapler validate "$app"
spctl --assess --type execute "$app"

# Extended attributes generate AppleDouble (._*) entries in a ditto ZIP. A
# quarantined extraction of those entries was rejected on macOS 27.2.1.
ditto --noextattr --norsrc -c -k --keepParent "$app" "$archive"
if unzip -Z1 "$archive" | grep -Eq '(^|/)\._'; then
    echo "Archive contains AppleDouble metadata: $archive" >&2
    exit 1
fi

verify_dir="$(mktemp -d "${TMPDIR:-/tmp/}scrim-release-verify.XXXXXX")"
trap 'rm -rf "$verify_dir"' EXIT
ditto -x -k "$archive" "$verify_dir"
codesign --verify --deep --strict "$verify_dir/Scrim.app"
xcrun stapler validate "$verify_dir/Scrim.app"
spctl --assess --type execute "$verify_dir/Scrim.app"

(cd build && shasum -a 256 "Scrim-$version.zip" > "SHA256SUMS-$version.txt")
(cd build && shasum -a 256 -c "SHA256SUMS-$version.txt")
echo "Packaged $archive and $checksum"
