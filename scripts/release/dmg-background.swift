// Draws the background of the .dmg window: notebook paper like the app icon, an arrow from Escriba to Applications,
// and a line of instructions. Writes background.png (640 × 400) and background@2x.png into the given folder.
// Usage: swift scripts/release/dmg-background.swift <output-folder>
// The icon positions must match scripts/release/dmg-settings.py.
import AppKit

let size = CGSize(width: 640, height: 400)
let appCenter = CGPoint(x: 170, y: 190)
let applicationsCenter = CGPoint(x: 470, y: 190)

let paperTop = NSColor(srgbRed: 1.0, green: 0.996, blue: 0.98, alpha: 1)
let paperBottom = NSColor(srgbRed: 0.945, green: 0.918, blue: 0.863, alpha: 1)
let rule = NSColor(srgbRed: 0.737, green: 0.816, blue: 0.91, alpha: 0.38)
let margin = NSColor(srgbRed: 0.914, green: 0.604, blue: 0.545, alpha: 0.7)
let ink = NSColor(srgbRed: 0.114, green: 0.165, blue: 0.278, alpha: 1)

func draw() {
    // Finder places icons from the top left; AppKit draws from the bottom left.
    func flipped(_ point: CGPoint) -> CGPoint { CGPoint(x: point.x, y: size.height - point.y) }

    NSGradient(starting: paperTop, ending: paperBottom)!.draw(in: CGRect(origin: .zero, size: size), angle: -90)

    rule.setStroke()
    for y in stride(from: size.height - 56, to: 0, by: -28) {
        let line = NSBezierPath()
        line.move(to: CGPoint(x: 0, y: y))
        line.line(to: CGPoint(x: size.width, y: y))
        line.lineWidth = 1
        line.stroke()
    }

    margin.setStroke()
    let marginLine = NSBezierPath()
    marginLine.move(to: CGPoint(x: 56, y: 0))
    marginLine.line(to: CGPoint(x: 56, y: size.height))
    marginLine.lineWidth = 1.5
    marginLine.stroke()

    let start = flipped(CGPoint(x: appCenter.x + 92, y: appCenter.y - 8))
    let end = flipped(CGPoint(x: applicationsCenter.x - 92, y: applicationsCenter.y - 8))
    let arrow = NSBezierPath()
    arrow.move(to: start)
    arrow.curve(to: end,
                controlPoint1: CGPoint(x: start.x + 40, y: start.y + 34),
                controlPoint2: CGPoint(x: end.x - 40, y: end.y + 34))
    arrow.lineWidth = 3.5
    arrow.lineCapStyle = .round
    ink.withAlphaComponent(0.85).setStroke()
    arrow.stroke()

    // The head points along the curve's last tangent, from its second control point to the end.
    let angle = atan2(-34.0, 40.0)
    func barb(_ turn: CGFloat) -> CGPoint {
        CGPoint(x: end.x - 15 * cos(angle + turn), y: end.y - 15 * sin(angle + turn))
    }
    let head = NSBezierPath()
    head.move(to: barb(0.5))
    head.line(to: end)
    head.line(to: barb(-0.5))
    head.lineWidth = 3.5
    head.lineCapStyle = .round
    head.lineJoinStyle = .round
    head.stroke()

    let text = "Drag Escriba to Applications to install it"
    let font = NSFont(descriptor: NSFont.systemFont(ofSize: 15, weight: .medium).fontDescriptor.withDesign(.serif)!, size: 15)!
    let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: ink.withAlphaComponent(0.8)]
    let textSize = text.size(withAttributes: attributes)
    text.draw(at: CGPoint(x: (size.width - textSize.width) / 2, y: 52), withAttributes: attributes)
}

func render(scale: CGFloat, to url: URL) throws {
    let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    )!
    bitmap.size = size
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    draw()
    NSGraphicsContext.restoreGraphicsState()
    try bitmap.representation(using: .png, properties: [:])!.write(to: url)
}

let folder = URL(filePath: CommandLine.arguments[1], directoryHint: .isDirectory)
try render(scale: 1, to: folder.appending(path: "background.png"))
try render(scale: 2, to: folder.appending(path: "background@2x.png"))
