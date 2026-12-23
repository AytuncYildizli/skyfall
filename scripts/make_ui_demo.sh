#!/usr/bin/env bash
# Draw docs/images/ui-demo.gif, the animation in the README, from the app's own
# views (swift/Sources/SkyfallApp/ReadmeDemo.swift). Run it when the UI changes.
#
#   scripts/make_ui_demo.sh
#
# Needs a build of SkyfallApp (the release build, or the debug build when there
# is none) and ffmpeg.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
out="$root/docs/images/ui-demo.gif"
app="$root/swift/.build/release/SkyfallApp"
[[ -x "$app" ]] || app="$root/swift/.build/debug/SkyfallApp"
[[ -x "$app" ]] || { echo "build first: cd swift && swift build -c release" >&2; exit 1; }
command -v ffmpeg >/dev/null || { echo "ffmpeg is missing" >&2; exit 1; }

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
"$app" --readme-frames "$work" >/dev/null

# One palette for all frames, or the backdrop flickers.
ffmpeg -v error -y -f concat -i "$work/demo.ffconcat" -fps_mode passthrough \
	-vf "scale=1200:-1:flags=lanczos,split[a][b];[a]palettegen=stats_mode=full[p];[b][p]paletteuse=dither=bayer:bayer_scale=5:diff_mode=rectangle" \
	-loop 0 "$out"
echo "wrote $out ($(du -h "$out" | cut -f1 | tr -d ' '))"
