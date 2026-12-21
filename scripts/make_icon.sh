#!/usr/bin/env bash
# Build assets/AppIcon.icns from assets/app_icon.svg.
#
#   scripts/make_icon.sh
#
# The source is a 1024x1024 SVG macOS tile with a transparent margin. The
# pipeline:
#   1. rasterise the SVG with WebKit (SVG filters included) at 2x,
#   2. find the opaque tile and scale it to the macOS grid: an 824x824 body
#      centred on a 1024x1024 canvas,
#   3. write the master to build/icon/AppIcon-1024.png for inspection, plus
#      assets/app_icon.png (1024) and docs/images/app-icon.png (512),
#   4. render every iconset slot (16-512 @1x/@2x) with CoreGraphics high
#      interpolation and pack with iconutil.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
src="$root/assets/app_icon.svg"
png="$root/assets/app_icon.png"
readme="$root/docs/images/app-icon.png"
out="$root/assets/AppIcon.icns"
master="$root/build/icon/AppIcon-1024.png"
raster="$root/build/icon/AppIcon-svg-2048.png"
iconset="$root/build/icon/AppIcon.iconset"

[[ -f "$src" ]] || { echo "missing source: $src" >&2; exit 1; }

rm -rf "$iconset"
mkdir -p "$(dirname "$master")" "$iconset" "$(dirname "$readme")"

swift - "$src" "$raster" <<'SWIFT'
import AppKit
import Foundation
import WebKit

let srcPath = CommandLine.arguments[1]
let outPath = CommandLine.arguments[2]
let side: CGFloat = 2048

final class Renderer: NSObject, WKNavigationDelegate {
	let webView: WKWebView
	let outPath: String

	init(outPath: String) {
		self.outPath = outPath
		let config = WKWebViewConfiguration()
		self.webView = WKWebView(
			frame: NSRect(x: 0, y: 0, width: side, height: side),
			configuration: config)
		super.init()
		webView.navigationDelegate = self
		webView.setValue(false, forKey: "drawsBackground")
	}

	func start(svgPath: String) {
		let svg = try! String(contentsOfFile: svgPath, encoding: .utf8)
		let html = """
		<!doctype html>
		<html>
		<head>
		<meta charset="utf-8">
		<style>
		  html, body { margin: 0; padding: 0; background: transparent; width: \(Int(side))px; height: \(Int(side))px; overflow: hidden; }
		  svg { display: block; width: \(Int(side))px; height: \(Int(side))px; }
		</style>
		</head>
		<body>
		\(svg)
		</body>
		</html>
		"""
		webView.loadHTMLString(html, baseURL: URL(fileURLWithPath: svgPath).deletingLastPathComponent())
	}

	func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
		let snap = WKSnapshotConfiguration()
		snap.rect = CGRect(x: 0, y: 0, width: side, height: side)
		snap.snapshotWidth = NSNumber(value: Double(side))
		webView.takeSnapshot(with: snap) { image, error in
			if let error {
				fputs("svg snapshot failed: \(error)\n", stderr)
				exit(1)
			}
			guard let image,
				  let tiff = image.tiffRepresentation,
				  let rep = NSBitmapImageRep(data: tiff),
				  let png = rep.representation(using: .png, properties: [:])
			else {
				fputs("svg png encode failed\n", stderr)
				exit(1)
			}
			do {
				try png.write(to: URL(fileURLWithPath: self.outPath))
				print("raster \(rep.pixelsWide)x\(rep.pixelsHigh)")
			} catch {
				fputs("svg png write failed: \(error)\n", stderr)
				exit(1)
			}
			exit(0)
		}
	}

	func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
		fputs("svg navigation failed: \(error)\n", stderr)
		exit(1)
	}

	func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
		fputs("svg load failed: \(error)\n", stderr)
		exit(1)
	}
}

let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
let renderer = Renderer(outPath: outPath)
renderer.start(svgPath: srcPath)
DispatchQueue.main.asyncAfter(deadline: .now() + 15) {
	fputs("svg raster timed out\n", stderr)
	exit(1)
}
app.run()
SWIFT

swift - "$raster" "$master" "$png" "$readme" "$iconset" <<'SWIFT'
import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

let srcPath = CommandLine.arguments[1]
let masterPath = CommandLine.arguments[2]
let pngPath = CommandLine.arguments[3]
let readmePath = CommandLine.arguments[4]
let iconsetDir = CommandLine.arguments[5]

guard let source = CGImageSourceCreateWithURL(
		URL(fileURLWithPath: srcPath) as CFURL, nil),
	let srcImage = CGImageSourceCreateImageAtIndex(source, 0, nil)
else { fatalError("cannot read \(srcPath)") }
let w = srcImage.width, h = srcImage.height
guard w == h else { fatalError("raster is not square: \(w)x\(h)") }

func context(_ w: Int, _ h: Int) -> CGContext {
	let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
		bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
		bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
	ctx.interpolationQuality = .high
	return ctx
}

let ctx = context(w, h)
ctx.draw(srcImage, in: CGRect(x: 0, y: 0, width: w, height: h))
let px = ctx.data!.bindMemory(to: UInt8.self, capacity: w * h * 4)

func alpha(_ i: Int) -> UInt8 { px[i * 4 + 3] }

var minX = w, minY = h, maxX = 0, maxY = 0
for y in 0..<h {
	for x in 0..<w where alpha(y * w + x) >= 128 {
		minX = Swift.min(minX, x); maxX = Swift.max(maxX, x)
		minY = Swift.min(minY, y); maxY = Swift.max(maxY, y)
	}
}
guard maxX > minX, maxY > minY else { fatalError("empty body") }
let bw = maxX - minX + 1, bh = maxY - minY + 1
print("body \(bw)x\(bh) at (\(minX), \(minY)) of \(w)x\(h)")

let provider = CGDataProvider(data: Data(bytes: px, count: w * h * 4) as CFData)!
let raster = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32,
	bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
	bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
	provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!

// Master canvas: the tile scaled to 824x824 and centred on 1024x1024.
let canvas = 1024, bodySide = 824
let scale = Double(bodySide) / Double(Swift.max(bw, bh))
let bodyCX = Double(minX) + Double(bw) / 2, bodyCY = Double(minY) + Double(bh) / 2
// CoreGraphics origin is bottom-left; pixel rows are top-down.
let originX = Double(canvas) / 2 - bodyCX * scale
let originY = Double(canvas) / 2 - (Double(h) - bodyCY) * scale
let masterCtx = context(canvas, canvas)
masterCtx.draw(raster, in: CGRect(x: originX, y: originY, width: Double(w) * scale, height: Double(h) * scale))
let masterImage = masterCtx.makeImage()!

func writePNG(_ image: CGImage, _ path: String) {
	let dest = CGImageDestinationCreateWithURL(
		URL(fileURLWithPath: path) as CFURL, UTType.png.identifier as CFString, 1, nil)!
	CGImageDestinationAddImage(dest, image, nil)
	guard CGImageDestinationFinalize(dest) else { fatalError("write failed: \(path)") }
}

func scaled(_ image: CGImage, _ size: Int) -> CGImage {
	let sctx = context(size, size)
	sctx.interpolationQuality = .high
	sctx.draw(image, in: CGRect(x: 0, y: 0, width: size, height: size))
	return sctx.makeImage()!
}

writePNG(masterImage, masterPath)
writePNG(masterImage, pngPath)
writePNG(scaled(masterImage, 512), readmePath)

let slots: [(String, Int)] = [
	("icon_16x16.png", 16), ("icon_16x16@2x.png", 32),
	("icon_32x32.png", 32), ("icon_32x32@2x.png", 64),
	("icon_128x128.png", 128), ("icon_128x128@2x.png", 256),
	("icon_256x256.png", 256), ("icon_256x256@2x.png", 512),
	("icon_512x512.png", 512), ("icon_512x512@2x.png", 1024),
]
for (name, size) in slots {
	writePNG(scaled(masterImage, size), "\(iconsetDir)/\(name)")
}
print("wrote \(masterPath) + \(slots.count) iconset slots")
SWIFT

iconutil -c icns "$iconset" -o "$out"
echo "==> wrote $master (body 824x824 on 1024x1024)"
echo "==> wrote $png"
echo "==> wrote $readme"
echo "==> wrote $out ($(du -h "$out" | cut -f1))"
