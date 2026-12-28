// Draws the ThinkU icon into the PNG path given as the first argument.
import AppKit

let size = 1024
let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
    samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
let box = NSRect(x: 100, y: 100, width: 824, height: 824)
NSGradient(starting: NSColor(srgbRed: 0.05, green: 0.46, blue: 0.43, alpha: 1),
           ending: NSColor(srgbRed: 0.18, green: 0.83, blue: 0.75, alpha: 1))!
    .draw(in: NSBezierPath(roundedRect: box, xRadius: 186, yRadius: 186), angle: 60)
let text = NSAttributedString(string: "TU", attributes: [
    .font: NSFont.systemFont(ofSize: 380, weight: .heavy), .foregroundColor: NSColor.white])
let measured = text.size()
text.draw(at: NSPoint(x: (1024 - measured.width) / 2, y: (1024 - measured.height) / 2))
try! bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
