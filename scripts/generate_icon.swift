import AppKit
import CoreGraphics
import Foundation

// Packages Resources/AppIconSource.jpg (selected A3 hanging warm bulb icon) into a
// native 1024x1024 macOS rounded-square app icon with HIG padding, subtle drop shadow,
// and delicate inner specular glass rim.
let size = 1024
let outputPath = CommandLine.arguments.dropFirst().first ?? "AppIcon.png"
let scriptDir = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
let sourceURL = scriptDir
    .deletingLastPathComponent()
    .appendingPathComponent("Resources/AppIconSource.jpg")

guard let sourceImage = NSImage(contentsOf: sourceURL) else {
    fputs("Failed to load icon source at \(sourceURL.path)\n", stderr)
    exit(1)
}

let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil,
    pixelsWide: size,
    pixelsHigh: size,
    bitsPerSample: 8,
    samplesPerPixel: 4,
    hasAlpha: true,
    isPlanar: false,
    colorSpaceName: .deviceRGB,
    bytesPerRow: 0,
    bitsPerPixel: 0
)!

NSGraphicsContext.saveGraphicsState()
let gctx = NSGraphicsContext(bitmapImageRep: rep)!
NSGraphicsContext.current = gctx
let cg = gctx.cgContext
cg.interpolationQuality = .high

let canvas = CGRect(x: 0, y: 0, width: size, height: size)
let pad: CGFloat = 92
let iconRect = canvas.insetBy(dx: pad, dy: pad)
let corner: CGFloat = 188
let squircle = CGPath(roundedRect: iconRect, cornerWidth: corner, cornerHeight: corner, transform: nil)

// Outer subtle Dock shadow matching Apple HIG proportions
cg.saveGState()
cg.setShadow(offset: CGSize(width: 0, height: -20), blur: 44, color: NSColor.black.withAlphaComponent(0.42).cgColor)
cg.addPath(squircle)
cg.setFillColor(NSColor(calibratedRed: 0.05, green: 0.05, blue: 0.06, alpha: 1).cgColor)
cg.fillPath()
cg.restoreGState()

// Clip and draw selected A3 bulb artwork edge-to-edge inside squircle
cg.saveGState()
cg.addPath(squircle)
cg.clip()
sourceImage.draw(in: iconRect, from: .zero, operation: .sourceOver, fraction: 1.0)

// Hairline specular rim for liquid-glass definition on dark wallpapers
let rimPath = CGPath(roundedRect: iconRect.insetBy(dx: 1.5, dy: 1.5), cornerWidth: corner - 1.5, cornerHeight: corner - 1.5, transform: nil)
cg.addPath(rimPath)
cg.setStrokeColor(NSColor.white.withAlphaComponent(0.16).cgColor)
cg.setLineWidth(3)
cg.strokePath()
cg.restoreGState()

NSGraphicsContext.restoreGraphicsState()

guard let pngData = rep.representation(using: .png, properties: [:]) else {
    fputs("Failed to encode PNG\n", stderr)
    exit(1)
}
try pngData.write(to: URL(fileURLWithPath: outputPath))
print("Generated icon from A3 source at \(outputPath)")
