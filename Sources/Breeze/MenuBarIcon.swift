import AppKit

/// The menu bar icon: the app's glyph as a template image, so macOS tints it for the menu bar and its selection. The
/// canvas is 22 pt high, as much as the 24 pt menu bar leaves, and the glyph in its middle is as big as the system's own
/// icons (Wi-Fi, Control Center): 16 pt tall and, if its proportions ask for more width, up to 20 pt wide (widen the
/// canvas and the box together, a point of room on each side). The status item is `variableLength`, as wide as the image
/// plus the menu bar's own margins, so the gaps between the family's icons are the same. The glyph itself is the app's:
/// `drawGlyph` in AppParts.swift.
enum MenuBarIcon {
    static let canvas = NSSize(width: 18, height: 22)
    /// The square the glyph is drawn into, in the middle of the canvas.
    static let box = CGRect(x: 1, y: 3, width: 16, height: 16)
    /// The line of line glyphs: Breeze draws its glyph with 1.5 pt lines.
    static let lineWidth: CGFloat = 1.5
    /// The dot of a new version waiting for the user, in the top right corner, and the gap round it.
    static let badge = CGRect(x: canvas.width - 6.5, y: 0.5, width: 6, height: 6)
    static let badgeGap: CGFloat = 1.6

    /// The icon; `badge` adds the dot of an update the user has not answered yet.
    static func image(badge: Bool = false) -> NSImage {
        image(dot: badge ? 1 : 0)
    }

    /// The icon with the dot at a part of its size, from 0 (none) to 1.
    static func image(dot badge: CGFloat) -> NSImage {
        let image = NSImage(size: canvas, flipped: true) { _ in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            ctx.setStrokeColor(.black)
            ctx.setFillColor(.black)
            ctx.setLineWidth(lineWidth)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            drawGlyph(in: ctx, box: box)
            if badge > 0 {
                // A gap round the dot, so it stays apart from the glyph under it.
                ctx.setBlendMode(.clear)
                let inset = Self.badge.width / 2 * (1 - badge)
                let dot = Self.badge.insetBy(dx: inset, dy: inset), gap = badgeGap * badge
                ctx.fillEllipse(in: dot.insetBy(dx: -gap, dy: -gap))
                ctx.setBlendMode(.normal)
                ctx.fillEllipse(in: dot)
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Breeze"
        return image
    }
}
