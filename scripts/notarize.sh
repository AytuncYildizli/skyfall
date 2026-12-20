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
		exit 1
	fi
fi

echo "==> notarytool submit $dmg (profile: $profile)"
run xcrun notarytool submit "$dmg" --keychain-profile "$profile" --wait

echo "==> stapler staple $dmg"
run xcrun stapler staple "$dmg"

echo "==> spctl --assess --type execute $dmg"
if [[ $dry -eq 1 ]]; then
	printf '    spctl --assess --type execute --verbose=2 %s\n' "$dmg"
else
	spctl --assess --type execute --verbose=2 "$dmg"
fi