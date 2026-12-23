#!/usr/bin/env bash
# Draw docs/images/social-preview.png (1280x640), the repository's social card:
# the app icon and tagline over the app's own rendered card and bar.
#
#   scripts/make_social_preview.sh
#
# Needs a release build of SkyfallApp and rsvg-convert. Upload the result by
# hand under Settings > General > Social preview; GitHub has no API for it.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
app="$root/swift/.build/release/SkyfallApp"
out="$root/docs/images/social-preview.png"
[[ -x "$app" ]] || { echo "build first: cd swift && swift build -c release" >&2; exit 1; }

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
"$app" --readme-frames "$work" >/dev/null
ui="$(base64 -i "$work/frame-03.png" | tr -d '\n')"
icon="$(base64 -i "$root/docs/images/app-icon.png" | tr -d '\n')"

# The frame is 1720x776 px: the card and the bar are cut out of its backdrop
# along their own rounded edges, then scaled down together.
cat >"$work/card.svg" <<SVG
<svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink"
     width="1280" height="640" viewBox="0 0 1280 640"
     font-family="Helvetica Neue, Helvetica, Arial, sans-serif">
  <defs>
    <linearGradient id="bg" x1="0" y1="0" x2="1" y2="1">
      <stop offset="0" stop-color="#04122e"/>
      <stop offset="0.55" stop-color="#0a1140"/>
      <stop offset="1" stop-color="#250f57"/>
    </linearGradient>
    <radialGradient id="glow" cx="640" cy="430" r="560" gradientUnits="userSpaceOnUse">
      <stop offset="0" stop-color="#526cff" stop-opacity="0.42"/>
      <stop offset="1" stop-color="#526cff" stop-opacity="0"/>
    </radialGradient>
    <clipPath id="panels">
      <rect x="262" y="116" width="1196" height="431" rx="44"/>
      <rect x="267" y="590" width="1187" height="129" rx="44"/>
    </clipPath>
  </defs>
  <rect width="1280" height="640" fill="url(#bg)"/>
  <rect width="1280" height="640" fill="url(#glow)"/>
  <image x="214" y="28" width="184" height="184" xlink:href="data:image/png;base64,$icon"/>
  <text x="410" y="122" font-size="84" font-weight="700" letter-spacing="-1.5" fill="#ffffff">Skyfall</text>
  <text x="413" y="172" font-size="32" fill="#c9d5ff">A local-first computer-use agent for macOS</text>
  <g transform="translate(640 0) scale(0.6167) translate(-860 252)">
    <image width="1720" height="776" clip-path="url(#panels)" xlink:href="data:image/png;base64,$ui"/>
  </g>
</svg>
SVG
rsvg-convert --unlimited -o "$out" "$work/card.svg"
echo "wrote $out"
