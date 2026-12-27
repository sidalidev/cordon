// Draws the app icon from the charter: Cordon's color, Encre (#1F2A22), flat (no gradient, no
// shine), and two cream plugs (#FBF7EF) joined by a green cable, drawn on a 24 grid with a 2.1 stroke,
// round caps and round joins: the same drawing as the Android adaptive icon (res/drawable/ic_fg.xml).
// Vector paths only (no symbol font), so the icon is ours to publish.
// Usage, from mac/: swift tools/make-icon.swift Cordon/Assets.xcassets/AppIcon.appiconset
import AppKit

let out = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

let ink = NSColor(srgbRed: 0x1F / 255.0, green: 0x2A / 255.0, blue: 0x22 / 255.0, alpha: 1)
// The cable: the green of a live cable, as it shows on a dark ground.
let live = NSColor(srgbRed: 0x5F / 255.0, green: 0xE3 / 255.0, blue: 0x9A / 255.0, alpha: 1)
let cream = NSColor(srgbRed: 0xFB / 255.0, green: 0xF7 / 255.0, blue: 0xEF / 255.0, alpha: 1)

func draw(_ size: CGFloat) -> Data {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size), bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = size / 1024
    // macOS icon grid: an 824 pt rounded square centered in 1024, macOS corners. Flat.
    let tile = NSRect(x: 100 * s, y: 100 * s, width: 824 * s, height: 824 * s)
    ink.setFill()
    NSBezierPath(roundedRect: tile, xRadius: 185 * s, yRadius: 185 * s).fill()
    // The 24 grid becomes 600 pt, centered: the drawing is 44 % of the tile, like on Android.
    let grid: CGFloat = 600 * s
    let unit = grid / 24
    let left = 512 * s - grid / 2
    let top = 512 * s + grid / 2
    func point(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: left + x * unit, y: top - y * unit) }
    func plug(_ x: CGFloat, _ y: CGFloat) -> NSBezierPath {
        let box = NSRect(x: left + x * unit, y: top - (y + 5) * unit, width: 4.5 * unit, height: 5 * unit)
        return NSBezierPath(roundedRect: box, xRadius: 1.4 * unit, yRadius: 1.4 * unit)
    }
    let cable = NSBezierPath()
    cable.move(to: point(8, 8))
    cable.line(to: point(10, 8))
    cable.appendArc(from: point(13, 8), to: point(13, 11), radius: 3 * unit)
    cable.line(to: point(13, 13))
    cable.appendArc(from: point(13, 16), to: point(16, 16), radius: 3 * unit)
    for (path, color) in [(cable, live), (plug(3.5, 5.5), cream), (plug(16, 13.5), cream)] {
        color.setStroke()
        path.lineWidth = 2.1 * unit
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        path.stroke()
    }
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

var images: [[String: String]] = []
for (points, scales) in [(16, [1, 2]), (32, [1, 2]), (128, [1, 2]), (256, [1, 2]), (512, [1, 2])] {
    for scale in scales {
        let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
        try draw(CGFloat(points * scale)).write(to: out.appendingPathComponent(name))
        images.append(["idiom": "mac", "size": "\(points)x\(points)", "scale": "\(scale)x", "filename": name])
    }
}
let contents: [String: Any] = ["images": images, "info": ["version": 1, "author": "xcode"]]
try JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys])
    .write(to: out.appendingPathComponent("Contents.json"))
let catalog = out.deletingLastPathComponent().appendingPathComponent("Contents.json")
try Data("{\n  \"info\" : {\n    \"author\" : \"xcode\",\n    \"version\" : 1\n  }\n}\n".utf8).write(to: catalog)
print("icon written to \(out.path)")
