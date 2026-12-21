#!/usr/bin/env bash
# Rasterise the backgroundless app-icon mark (assets/app_icon_mark.svg) to a
# PNG used by the onboarding welcome screen.
#
#   scripts/make_mark.sh
#
# Same WebKit snapshot pipeline as scripts/make_icon.sh, minus the tile
# cropping: the mark SVG already has a transparent background and a cropped
# viewBox, so the raster is written as-is to the SkyfallOnboarding target's
# resources.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
src="$root/assets/app_icon_mark.svg"
out="$root/swift/Sources/SkyfallOnboarding/Resources/app_icon_mark.png"
side=512

[[ -f "$src" ]] || { echo "missing source: $src" >&2; exit 1; }
mkdir -p "$(dirname "$out")"

swift - "$src" "$out" "$side" <<'SWIFT'
import AppKit
import Foundation
import WebKit

let srcPath = CommandLine.arguments[1]
let outPath = CommandLine.arguments[2]
let side = Int32(CommandLine.arguments[3])!

final class Renderer: NSObject, WKNavigationDelegate {
	let webView: WKWebView
	let outPath: String
	let side: Int32

	init(outPath: String, side: Int32) {
		self.outPath = outPath
		self.side = side
		let config = WKWebViewConfiguration()
		self.webView = WKWebView(
			frame: NSRect(x: 0, y: 0, width: CGFloat(side), height: CGFloat(side)),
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
		  html, body { margin: 0; padding: 0; background: transparent; width: \(side)px; height: \(side)px; overflow: hidden; }
		  svg { display: block; width: \(side)px; height: \(side)px; }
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
		snap.rect = CGRect(x: 0, y: 0, width: CGFloat(side), height: CGFloat(side))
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
				print("wrote \(self.outPath) (\(rep.pixelsWide)x\(rep.pixelsHigh))")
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
let renderer = Renderer(outPath: outPath, side: side)
renderer.start(svgPath: srcPath)
DispatchQueue.main.asyncAfter(deadline: .now() + 15) {
	fputs("svg raster timed out\n", stderr)
	exit(1)
}
app.run()
SWIFT

# The WebKit snapshot comes out at 2x; downscale to 256 (ample for the
# welcome screen's 40pt icon) to keep the resource small.
sips -z 256 256 "$out" --out "$out.tmp" > /dev/null
mv "$out.tmp" "$out"
