#!/usr/bin/env bash
# Notarize build/Skyfall-<version>.dmg with notarytool, staple the ticket and
# re-assess with spctl.
#
# scripts/notarize.sh [--dry-run]
#
# Credentials live in a notarytool keychain profile, stored once by the
# release owner:
#
#   xcrun notarytool store-credentials "$NOTARY_PROFILE" \
#     --apple-id you@example.com --team-id TEAMID \
#     --password <app-specific-password>
#
# NOTARY_PROFILE defaults to "skyfall-notary". With --dry-run every command
# is printed without contacting Apple - the verification build runs only the
# dry run; the real submission is a release-time step (docs/RELEASING.md).
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"

# shellcheck source=config/app.env
source "$root/config/app.env"

dmg="$root/build/$APP_NAME-$APP_VERSION.dmg"
profile="${NOTARY_PROFILE:-skyfall-notary}"
dry=0
for arg in "$@"; do
	case "$arg" in
	--dry-run) dry=1 ;;
	*) echo "usage: scripts/notarize.sh [--dry-run]" >&2; exit 2 ;;
	esac
done

[[ -f "$dmg" ]] || {
	echo "missing $dmg - run scripts/make_dmg.sh first" >&2
	exit 1
}

run() {
	if [[ $dry -eq 1 ]]; then
		printf '    %q ' "$@"
		printf '\n'
	else
		printf '==> %s\n' "$*"
		"$@"
	fi
}

if [[ $dry -eq 0 ]]; then
	if ! xcrun notarytool history --keychain-profile "$profile" >/dev/null 2>&1; then
		echo "no notarytool keychain profile named '$profile'." >&2
		echo "Store the owner's credentials once:" >&2
		echo "  xcrun notarytool store-credentials '$profile' \\" >&2
		echo "    --apple-id you@example.com --team-id TEAMID \\" >&2
		echo "    --password <app-specific-password>" >&2
		echo "or with an App Store Connect API team key:" >&2
		echo "  xcrun notarytool store-credentials '$profile' --key <AuthKey.p8> --key-id <KEYID> --issuer <issuer-uuid>" >&2
		exit 1
	fi
fi

app="$root/build/$APP_NAME.app"
zip="$root/build/$APP_NAME-app.zip"
[[ -d "$app" ]] || { echo "missing $app - run scripts/build_app.sh --release and scripts/sign_app.sh first" >&2; exit 1; }

# 1. Notarize the app itself and staple its ticket, so the app passes
#    Gatekeeper offline wherever it is copied (not only inside the DMG).
echo "==> notarize the app ($zip, profile: $profile)"
run rm -f "$zip"
run ditto -c -k --keepParent "$app" "$zip"
run xcrun notarytool submit "$zip" --keychain-profile "$profile" --wait --timeout 30m
run xcrun stapler staple "$app"
run rm -f "$zip"

# 2. Rebuild the DMG around the stapled app (make_dmg.sh signs the image),
#    notarize the DMG and staple it.
echo "==> rebuild, notarize and staple $dmg"
run "$root/scripts/make_dmg.sh"
run xcrun notarytool submit "$dmg" --keychain-profile "$profile" --wait --timeout 30m
run xcrun stapler staple "$dmg"

# 3. Gatekeeper: the DMG is assessed as a signed disk image, the app as code.
echo "==> spctl"
run spctl --assess --type open --context context:primary-signature --verbose=2 "$dmg"
run spctl --assess --type execute --verbose=2 "$app"
