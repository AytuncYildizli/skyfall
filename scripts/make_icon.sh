#!/usr/bin/env bash
# Build assets/AppIcon.icns from assets/app_icon.png.
#
#   scripts/make_icon.sh
#
# The source is one square PNG (1254x1254) WITHOUT alpha: a rounded-square
# icon body on a white background. The pipeline:
#   1. flood-fill the light, grey background from the borders (white page and
#      soft drop shadow) into black-with-alpha, so the shadow stays a shadow,
#   2. find the opaque body's box and scale it to the macOS grid:
#      an 824x824 body centred on a 1024x1024 canvas (the margin keeps the
#      body's own shadow/glow inside the canvas),
#   3. write the master to build/icon/AppIcon-1024.png for inspection,
#   4. render every iconset slot (16-512 @1x/@2x) with sips-quality rendering
#      (CoreGraphics high interpolation) and pack with iconutil.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
src="$root/assets/app_icon.png"
out="$root/assets/AppIcon.icns"
master="$root/build/icon/AppIcon-1024.png"
iconset="$root/build/icon/AppIcon.iconset"

[[ -f "$src" ]] || { echo "missing source: $src" >&2; exit 1; }

width="$(sips -g pixelWidth "$src" | awk '/pixelWidth/ {print $2}')"
height="$(sips -g pixelHeight "$src" | awk '/pixelHeight/ {print $2}')"
if [[ "$width" != "$height" ]]; then
	echo "source is not square: ${width}x${height}" >&2
	exit 1
fi

rm -rf "$iconset"
mkdir -p "$(dirname "$master")" "$iconset"

swift - "$src" "$master" "$iconset" <<'SWIFT'
import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

let srcPath = CommandLine.arguments[1]
let masterPath = CommandLine.arguments[2]
let iconsetDir = CommandLine.arguments[3]

guard let source = CGImageSourceCreateWithURL(
		URL(fileURLWithPath: srcPath) as CFURL, nil),
	let srcImage = CGImageSourceCreateImageAtIndex(source, 0, nil)
else { fatalError("cannot read \(srcPath)") }
let w = srcImage.width, h = srcImage.height

func context(_ w: Int, _ h: Int) -> CGContext {
	let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
		bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
		bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
	ctx.interpolationQuality = .high
	return ctx
}

// 1. Rasterise the source into RGBA.
let ctx = context(w, h)
ctx.draw(srcImage, in: CGRect(x: 0, y: 0, width: w, height: h))
var px = [UInt8](UnsafeBufferPointer(start: ctx.data!.bindMemory(
	to: UInt8.self, capacity: w * h * 4), count: w * h * 4))

// Background = pixels connected to the border that are light and nearly grey:
// the white page plus the soft drop shadow the source paints on it. Each such
// pixel becomes black with alpha = its darkness, so the shadow survives as a
// real transparent shadow and the white goes away entirely.
func lum(_ i: Int) -> Int { (Int(px[i * 4]) * 3 + Int(px[i * 4 + 1]) * 6 + Int(px[i * 4 + 2])) / 10 }
func chroma(_ i: Int) -> Int {
	let r = Int(px[i * 4]), g = Int(px[i * 4 + 1]), b = Int(px[i * 4 + 2])
	return Swift.max(r, g, b) - Swift.min(r, g, b)
}
func isBackground(_ i: Int) -> Bool { lum(i) >= 150 && chroma(i) <= 24 }

var stack = [Int]()
var seen = [Bool](repeating: false, count: w * h)
func push(_ i: Int) {
	if !seen[i] && isBackground(i) { seen[i] = true; stack.append(i) }
}
for x in 0..<w { push(x); push((h - 1) * w + x) }
for y in 0..<h { push(y * w); push(y * w + w - 1) }
while let i = stack.popLast() {
	let a = UInt8(Swift.max(0, Swift.min(255, (255 - lum(i)) * 255 / 105)))
	px[i * 4] = 0; px[i * 4 + 1] = 0; px[i * 4 + 2] = 0; px[i * 4 + 3] = a
	let x = i % w, y = i / w
	if x > 0 { push(i - 1) }
	if x < w - 1 { push(i + 1) }
	if y > 0 { push(i - w) }
	if y < h - 1 { push(i + w) }
}
func alpha(_ i: Int) -> UInt8 { px[i * 4 + 3] }

// Body box = fully opaque pixels (not the shadow).
var minX = w, minY = h, maxX = 0, maxY = 0
for y in 0..<h {
	for x in 0..<w where alpha(y * w + x) == 255 && !seen[y * w + x] {
		minX = Swift.min(minX, x); maxX = Swift.max(maxX, x)
		minY = Swift.min(minY, y); maxY = Swift.max(maxY, y)
	}
}
guard maxX > minX, maxY > minY else { fatalError("empty body") }
let bw = maxX - minX + 1, bh = maxY - minY + 1
print("body \(bw)x\(bh) at (\(minX), \(minY)) of \(w)x\(h)")

let provider = CGDataProvider(data: Data(px) as CFData)!
let bodyFull = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32,
	bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
	bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
	provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
// Master canvas: the body scaled to 824x824 and centred on 1024x1024; the
// whole source (shadow included) is drawn with the same transform, so the
// shadow falls into the margin.
let canvas = 1024, bodySide = 824
let scale = Double(bodySide) / Double(Swift.max(bw, bh))
let bodyCX = Double(minX) + Double(bw) / 2, bodyCY = Double(minY) + Double(bh) / 2
// CoreGraphics origin is bottom-left; pixel rows are top-down.
let originX = Double(canvas) / 2 - bodyCX * scale
let originY = Double(canvas) / 2 - (Double(h) - bodyCY) * scale
let masterCtx = context(canvas, canvas)
masterCtx.draw(bodyFull, in: CGRect(x: originX, y: originY, width: Double(w) * scale, height: Double(h) * scale))
let masterImage = masterCtx.makeImage()!

func writePNG(_ image: CGImage, _ path: String) {
	let dest = CGImageDestinationCreateWithURL(
		URL(fileURLWithPath: path) as CFURL, UTType.png.identifier as CFString, 1, nil)!
	CGImageDestinationAddImage(dest, image, nil)
	guard CGImageDestinationFinalize(dest) else { fatalError("write failed: \(path)") }
}
writePNG(masterImage, masterPath)

// 6. iconset slots.
let slots: [(String, Int)] = [
	("icon_16x16.png", 16), ("icon_16x16@2x.png", 32),
	("icon_32x32.png", 32), ("icon_32x32@2x.png", 64),
	("icon_128x128.png", 128), ("icon_128x128@2x.png", 256),
	("icon_256x256.png", 256), ("icon_256x256@2x.png", 512),
	("icon_512x512.png", 512), ("icon_512x512@2x.png", 1024),
]
for (name, size) in slots {
	let sctx = context(size, size)
	sctx.interpolationQuality = .high
	sctx.draw(masterImage, in: CGRect(x: 0, y: 0, width: size, height: size))
	writePNG(sctx.makeImage()!, "\(iconsetDir)/\(name)")
}
print("wrote \(masterPath) + \(slots.count) iconset slots")
SWIFT

iconutil -c icns "$iconset" -o "$out"
echo "==> wrote $master (body 824x824 on 1024x1024)"
echo "==> wrote $out ($(du -h "$out" | cut -f1))"