#!/usr/bin/env bash
# Sign build/Skyfall.app in place: the nested runtime dylibs first, then the
# app itself, both with the hardened runtime and a secure timestamp.
#
# scripts/sign_app.sh
#
# The identity comes from config/app.env (SIGN_IDENTITY). Empty means "the
# first Developer ID Application identity in the keychain"; a machine with no
# Developer ID identity falls back to an ad-hoc signature so the bundle still
# verifies locally (Gatekeeper assessment then fails by design until the
# bundle is signed with a Developer ID and notarized - see docs/RELEASING.md).
#
# The dylibs are re-signed with the app's own identity, which is why the
# entitlements need no disable-library-validation exception.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"

# shellcheck source=config/app.env
source "$root/config/app.env"

app="$root/build/$APP_NAME.app"
frameworks="$app/Contents/Frameworks"
entitlements="$root/config/Skyfall.entitlements"

[[ -d "$app" ]] || {
	echo "missing $app - run scripts/build_app.sh --release first" >&2
	exit 1
}
[[ -f "$entitlements" ]] || {
	echo "missing $entitlements" >&2
	exit 1
}

identity="${SIGN_IDENTITY:-}"
if [[ -z "$identity" ]]; then
	identity="$(security find-identity -v -p codesigning 2>/dev/null |
		sed -n 's/^[[:space:]]*[0-9)]*[[:space:]]*[0-9A-Fa-f]\{40\}[[:space:]]*"\(Developer ID Application[^"]*\)".*/\1/p' |
		head -1)"
fi
if [[ -z "$identity" ]]; then
	echo "==> no Developer ID Application identity in the keychain; signing ad-hoc"
	identity="-"
fi
echo "==> signing with: $identity"

echo "==> signing nested dylibs"
for dylib in "$frameworks"/*.dylib; do
	echo "    codesign $(basename "$dylib")"
	codesign --force --sign "$identity" --options runtime --timestamp "$dylib"
done

echo "==> signing $app"
codesign --force --sign "$identity" --options runtime --timestamp \
	--entitlements "$entitlements" "$app"

echo "==> codesign --verify --deep --strict"
codesign --verify --deep --strict --verbose=2 "$app"

echo "==> spctl --assess --type execute (expected to fail before notarization)"
if spctl --assess --type execute --verbose=2 "$app" 2>&1; then
	echo "    spctl: accepted"
else
	echo "    spctl: rejected (expected until the bundle is notarized and the ticket stapled)"
fi