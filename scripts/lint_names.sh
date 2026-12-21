#!/usr/bin/env bash
# Lint the tree for strings that must not ship in the public repository.
#
#   scripts/lint_names.sh [path ...]
#
# Two families of patterns:
#
#   - Scrub patterns (committed in this script): absolute personal paths,
#     /private/tmp paths and email addresses. These never change.
#   - Product-name patterns: the competitor/legacy names the code and docs
#     must not mention. Read from config/denylist.local (gitignored, one
#     pattern per line, local development) or from $NAME_DENYLIST (the CI
#     secret; skipped when unset). Case-insensitive, one pattern per line.
#
# Runs over the working tree with `git grep --untracked`, excluding this
# script and the denylist file themselves (they contain the patterns). Any
# match is a failure; the output is part of the release verification.
set -uo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"

patterns=(
	'/Users/[A-Za-z0-9._-]+/'
	'/private/tmp/'
	'[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}'
)

if [[ -n "${NAME_DENYLIST:-}" ]]; then
	while IFS= read -r line; do
		[[ -n "$line" && "$line" != '#'* ]] && patterns+=("$line")
	done <<<"$NAME_DENYLIST"
elif [[ -f "$root/config/denylist.local" ]]; then
	while IFS= read -r line; do
		[[ -n "$line" && "$line" != '#'* ]] && patterns+=("$line")
	done <"$root/config/denylist.local"
fi

excludes=(
	':(exclude)scripts/lint_names.sh'
	':(exclude)config/denylist.local'
)
if [[ $# -gt 0 ]]; then
	excludes+=("$@")
fi

# An array, not a quoted string: word splitting keeps the backslashes that
# printf %q adds, and an escaped pattern never matches.
args=()
out="$(mktemp)"
trap 'rm -f "$out"' EXIT
for p in "${patterns[@]}"; do args+=(-e "$p"); done

git grep -i -n -E "${args[@]}" \
	--untracked \
	-- "${excludes[@]}" . >"$out"
status=$?
if [[ $status -gt 1 ]]; then
	exit "$status"
fi
# Not addresses: the docs' placeholder and the @2x icon file names.
sed -E 's/you@example\.com//g; s/icon_[0-9x]+@2x\.png//g' "$out" |
	grep -i -E "${args[@]}" && status=0 || status=1
if [[ $status -eq 0 ]]; then
	echo "lint_names: matches above" >&2
	exit 1
fi
echo "lint_names: clean (${#patterns[@]} patterns, tree clean)"