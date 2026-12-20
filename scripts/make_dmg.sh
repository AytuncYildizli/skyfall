#!/usr/bin/env bash
# Build build/Skyfall-<version>.dmg: the signed app plus an Applications
# symlink for drag-install, using hdiutil only.
#
# scripts/make_dmg.sh
#
# Sign first (scripts/sign_app.sh) so the DMG carries the signed bundle;
# notarize after (scripts/notarize.sh) so the image - and the stapled ticket
# on it - survive in one downloadable artifact.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"

# shellcheck source=config/app.env
source "$root/config/app.env"

app="$root/build/$APP_NAME.app"
dmg="$root/build/$APP_NAME-$APP_VERSION.dmg"

[[ -d "$app" ]] || {
	echo "missing $app - run scripts/build_app.sh --release first" >&2
	exit 1
}

staging="$(mktemp -d)"
trap 'rm -rf "$staging"' EXIT

echo "==> staging"
cp -R "$app" "$staging/$APP_NAME.app"
ln -s /Applications "$staging/Applications"

echo "==> hdiutil create $dmg"
hdiutil create -volname "$APP_NAME" -srcfolder "$staging" -ov -format UDZO "$dmg"

# Sign the disk image itself with the same Developer ID (notarization of the
# DMG and Gatekeeper's check of a downloaded DMG both expect a signed image).
identity="${SIGN_IDENTITY:-}"
if [[ -z "$identity" ]]; then
	identity="$(security find-identity -v -p codesigning 2>/dev/null |
		awk -F'"' '/Developer ID Application/ {print $2; exit}')"
fi
if [[ -n "$identity" ]]; then
	echo "==> codesign $dmg"
	codesign --force --sign "$identity" --timestamp "$dmg"
else
	echo "==> no Developer ID identity found; DMG left unsigned" >&2
fi

ls -lh "$dmg"