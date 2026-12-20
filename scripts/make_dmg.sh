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

ls -lh "$dmg"