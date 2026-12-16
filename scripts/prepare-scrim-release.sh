#!/bin/zsh
set -euo pipefail

cd "$(dirname "$0")/.."

if [[ "${SIGNING_IDENTITY:-}" != "Developer ID Application:"* ]]; then
    echo 'Set SIGNING_IDENTITY to an installed Developer ID Application certificate.' >&2
    exit 1
fi
if [[ -z "${NOTARY_PROFILE:-}" ]]; then
    echo 'Set NOTARY_PROFILE to a stored notarytool Keychain profile.' >&2
    exit 1
fi

version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Scrim/Info.plist)"
notary_zip="build/Scrim-notarization-$version.zip"
notary_result="build/notary-$version.json"

swift test
./scripts/build-scrim.sh

# Keep both the notarization input and the final download free of AppleDouble
# metadata. The signed application itself is unchanged by this packaging.
ditto --noextattr --norsrc -c -k --keepParent build/Scrim.app "$notary_zip"
xcrun notarytool submit "$notary_zip" --keychain-profile "$NOTARY_PROFILE" \
    --wait --output-format json > "$notary_result"
python3 - "$notary_result" <<'PY'
import json
import sys

with open(sys.argv[1], encoding="utf-8") as result_file:
    result = json.load(result_file)
print(f"Notarization {result.get('id')}: {result.get('status')}")
if result.get("status") != "Accepted":
    raise SystemExit("Apple did not accept the notarization submission")
PY

xcrun stapler staple build/Scrim.app
./scripts/package-scrim-release.sh
