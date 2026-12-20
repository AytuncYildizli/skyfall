import CoreGraphics
import Foundation

// ---------------------------------------------------------------------------
// Screen capture, display geometry, and 0-1000 grid -> points conversion.
// (Mirror of `screen.rs`: screencapture + sips, exactly like the reference.)
// ---------------------------------------------------------------------------

let sipsPath = "/usr/bin/sips"
let screencapturePath = "/usr/sbin/screencapture"

/// Convert a model grounding point (0-1000 grid, y first) to screen points.
public func gridToPoints(y: Int64, x: Int64, width: Double, height: Double) -> (x: Double, y: Double) {
    (Double(x) / 1000.0 * width, Double(y) / 1000.0 * height)
}

/// Main display size in points (CoreGraphics `CGDisplayBounds(CGMainDisplayID())`).
public func mainDisplayPoints() throws -> (Double, Double) {
    let bounds = CGDisplayBounds(CGMainDisplayID())
    guard bounds.size.width > 0.0, bounds.size.height > 0.0 else {
        throw SkyfallError("CoreGraphics reported a zero-sized main display")
    }
    return (bounds.size.width, bounds.size.height)
}

/// Pixel size of an image file, via `sips`.
public func imagePixelSize(_ path: URL) throws -> (Double, Double) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: sipsPath)
    process.arguments = ["-g", "pixelWidth", "-g", "pixelHeight", path.path]
    let pipe = Pipe()
    process.standardOutput = pipe
    try process.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
        throw SkyfallError("sips failed on \(path.path)")
    }
    var width: Double?
    var height: Double?
    let text = String(decoding: data, as: UTF8.self)
    for line in text.split(separator: "\n") {
        guard let colon = line.firstIndex(of: ":") else { continue }
        let key = line[line.startIndex..<colon].trimmingCharacters(in: .whitespaces)
        let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        if key == "pixelWidth" { width = Double(value) }
        if key == "pixelHeight" { height = Double(value) }
    }
    guard let width, let height else {
        throw SkyfallError("sips reported no pixel size for \(path.path)")
    }
    return (width, height)
}

@discardableResult
private func runTool(_ executable: String, _ arguments: [String]) throws -> Int32 {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    try process.run()
    process.waitUntilExit()
    return process.terminationStatus
}

private func temporaryDirectory() throws -> URL {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("skyfall-screen-\(UUID().uuidString.prefix(8))")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
}

/// Capture the main display as JPEG and downscale to `maxWidth` pixels wide.
/// Returns the image path and the temporary directory keeping it alive.
public func captureJPEG(maxWidth: UInt32, tempDir: URL? = nil) throws -> (path: URL, dir: URL) {
    let directory = try tempDir ?? temporaryDirectory()
    let path = directory.appendingPathComponent("screen.jpg")
    let status = try runTool(screencapturePath, ["-x", "-t", "jpg", path.path])
    guard status == 0 else {
        throw SkyfallError("macOS screen capture failed; check Screen Recording permission for this terminal")
    }
    let (width, _) = try imagePixelSize(path)
    if width > Double(maxWidth) {
        let downscale = try runTool(sipsPath, ["--resampleWidth", String(maxWidth), path.path])
        guard downscale == 0 else {
            throw SkyfallError("sips downscale failed on \(path.path)")
        }
    }
    return (path, directory)
}

/// PNG screenshot with no downscale (doctor/plan capture path).
public func captureScreenPNG(tempDir: URL? = nil) throws -> URL {
    let directory = try tempDir ?? temporaryDirectory()
    let png = directory.appendingPathComponent("screen.png")
    let status = try runTool(screencapturePath, ["-x", "-t", "png", png.path])
    guard status == 0 else {
        throw SkyfallError("macOS screen capture failed; check Screen Recording permission for this terminal")
    }
    return png
}