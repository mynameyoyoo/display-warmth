// Draws the app icon and writes AppIcon.icns next to this file.
// Run it with: swift icon/make-icon.swift
import AppKit
import SwiftUI

let space = CGColorSpace(name: CGColorSpace.sRGB)!
func color(_ hex: Int, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: space, components: [CGFloat(hex >> 16 & 255) / 255, CGFloat(hex >> 8 & 255) / 255, CGFloat(hex & 255) / 255, alpha])!
}
func rounded(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ radius: CGFloat) -> CGPath {
    RoundedRectangle(cornerRadius: radius, style: .continuous).path(in: CGRect(x: x, y: y, width: w, height: h)).cgPath
}

/// Draws in a 1024-point space, scaled to `size` pixels.
func icon(_ size: Int) -> CGImage {
    let g = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let scale = CGFloat(size) / 1024
    g.scaleBy(x: scale, y: scale)
    func solid(_ path: CGPath, _ fill: CGColor) { g.addPath(path); g.setFillColor(fill); g.fillPath() }
    func gradient(_ path: CGPath, _ colors: [CGColor], _ start: CGPoint, _ end: CGPoint) {
        g.saveGState(); g.addPath(path); g.clip()
        g.drawLinearGradient(CGGradient(colorsSpace: space, colors: colors as CFArray, locations: nil)!, start: start, end: end,
                             options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        g.restoreGState()
    }
    // Shadow offset and blur ignore the context's scale, so scale them here.
    func shadowed(_ path: CGPath, _ fill: CGColor, blur: CGFloat, down: CGFloat, alpha: CGFloat) {
        g.saveGState()
        g.setShadow(offset: CGSize(width: 0, height: -down * scale), blur: blur * scale, color: color(0, alpha))
        solid(path, fill)
        g.restoreGState()
    }

    let plate = rounded(100, 100, 824, 824, 186)
    shadowed(plate, color(0x151A2B), blur: 24, down: 10, alpha: 0.3)
    gradient(plate, [color(0x3B4663), color(0x151A2B)], CGPoint(x: 512, y: 924), CGPoint(x: 512, y: 100))
    solid(CGPath(rect: CGRect(x: 456, y: 250, width: 112, height: 130), transform: nil), color(0xAEB7CB))
    solid(rounded(372, 232, 280, 48, 24), color(0xE9EDF6))
    shadowed(rounded(192, 356, 640, 436, 58), color(0xF4F6FB), blur: 30, down: 12, alpha: 0.4)
    gradient(rounded(224, 388, 576, 372, 32), [color(0xCFE6FF), color(0xFFF0CF), color(0xFFB347), color(0xF2622B)],
             CGPoint(x: 240, y: 720), CGPoint(x: 780, y: 430))
    return g.makeImage()!
}

let set = FileManager.default.temporaryDirectory.appendingPathComponent("AppIcon-\(UUID().uuidString).iconset")
try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
// Nothing below 64 pixels: macOS 26 and later put a grey frame around pictures that small. It scales a larger one down instead.
for points in [32, 128, 256, 512] {
    for (scale, suffix) in [(1, ""), (2, "@2x")] where points * scale >= 64 {
        let png = NSBitmapImageRep(cgImage: icon(points * scale)).representation(using: .png, properties: [:])!
        try png.write(to: set.appendingPathComponent("icon_\(points)x\(points)\(suffix).png"))
    }
}
let tool = Process()
tool.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
tool.arguments = ["-c", "icns", set.path, "-o", URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("AppIcon.icns").path]
try tool.run()
tool.waitUntilExit()
try FileManager.default.removeItem(at: set)
exit(tool.terminationStatus)
