// Puts the drawing (first argument, blue on white) on a white macOS icon tile (second argument).
import AppKit

let args = CommandLine.arguments
let source = NSBitmapImageRep(data: try! Data(contentsOf: URL(fileURLWithPath: args[1])))!

// Bounding box of everything that is not background, in pixels from the top left.
var (minX, minY, maxX, maxY) = (source.pixelsWide, source.pixelsHigh, 0, 0)
for y in 0..<source.pixelsHigh {
    for x in 0..<source.pixelsWide {
        let c = source.colorAt(x: x, y: y)!
        guard c.alphaComponent > 0.5, c.blueComponent - c.redComponent > 0.2 else { continue }
        (minX, minY, maxX, maxY) = (min(minX, x), min(minY, y), max(maxX, x), max(maxY, y))
    }
}
let crop = source.cgImage!.cropping(to: CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1))!

let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1024, pixelsHigh: 1024, bitsPerSample: 8,
    samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
let context = NSGraphicsContext(bitmapImageRep: bitmap)!
NSGraphicsContext.current = context
let tile = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 186, yRadius: 186)
NSColor.white.setFill()
tile.fill()
tile.addClip()

let scale = 560 / CGFloat(max(crop.width, crop.height))
let (width, height) = (CGFloat(crop.width) * scale, CGFloat(crop.height) * scale)
context.cgContext.interpolationQuality = .high
context.cgContext.setBlendMode(.multiply)  // the drawing's white paper disappears into the tile
context.cgContext.draw(crop, in: CGRect(x: (1024 - width) / 2, y: (1024 - height) / 2, width: width, height: height))
try! bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: args[2]))
