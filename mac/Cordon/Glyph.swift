import AppKit

/// The drawing of the icon: two plugs joined by a cable, on a 24 grid (stroke 2.1, round caps and
/// joins). The same as the Android icon (android/app/src/main/res/drawable/ic_fg.xml).
enum Glyph {
    /// Strokes the drawing in `rect`, the 24 grid scaled to fit, y going down.
    static func stroke(in rect: NSRect, color: NSColor, lineWidth: CGFloat) {
        let scale = rect.width / 24
        func point(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: rect.minX + x * scale, y: rect.maxY - y * scale) }
        func plug(_ x: CGFloat, _ y: CGFloat) -> NSBezierPath {
            let box = NSRect(x: rect.minX + x * scale, y: rect.maxY - (y + 5) * scale, width: 4.5 * scale, height: 5 * scale)
            return NSBezierPath(roundedRect: box, xRadius: 1.4 * scale, yRadius: 1.4 * scale)
        }
        let cable = NSBezierPath()
        cable.move(to: point(8, 8))
        cable.line(to: point(10, 8))
        cable.appendArc(from: point(13, 8), to: point(13, 11), radius: 3 * scale)
        cable.line(to: point(13, 13))
        cable.appendArc(from: point(13, 16), to: point(16, 16), radius: 3 * scale)

        color.setStroke()
        for path in [plug(3.5, 5.5), cable, plug(16, 13.5)] {
            path.lineWidth = lineWidth
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            path.stroke()
        }
    }

    /// The menu bar icon, as a template image so macOS tints it. Dimmed when nothing is shared.
    static func statusIcon(dimmed: Bool, label: String) -> NSImage {
        let side = Tokens.Size.statusIcon
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            stroke(in: rect, color: NSColor.black.withAlphaComponent(dimmed ? Tokens.Size.dimmed : 1), lineWidth: Tokens.Size.glyphStroke * side / 24 * 1.1)
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = label
        return image
    }
}
