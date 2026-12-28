// Renders the app icon: Resources/AppIcon.icon (the Icon Composer format, built into the app by scripts/build_app.sh
// with actool) and Resources/AppIcon-1024.png (a preview of the whole icon for the README).
// Usage: swift scripts/make_icon.swift
//
// Flat, black and white, like every icon of the family: a pure black body with the app's mark drawn on it in white.
// No gradients, glass, highlights or shadows. The body (a squircle with exponent 5, 100 px from the edges of 1024) is
// shared by the icons of all the family's apps. Only `drawMark` is the app's own.
import AppKit

let bodyColor: (red: CGFloat, green: CGFloat, blue: CGFloat) = (0, 0, 0)

/// The mark, drawn with the current (white) colours in the flat drawing's coordinates: a 1024 square whose body is the
/// squircle at 100...924, y growing upwards. The family's marks are about 632 px across (196...828) and sit in the
/// middle of the body; the menu bar icon draws the same mark as lines (`MenuBarIcon.glyphPath` in AppParts.swift, the
/// same path in a 16 pt box, y going down). Breeze's mark: three lines of air, the top one curling up, the bottom one
/// curling down.
func drawMark(_ ctx: CGContext) {
    let s: CGFloat = 632 / 16
    ctx.saveGState()
    // The glyph's box (y down) onto 196...828.
    ctx.translateBy(x: 196, y: 828)
    ctx.scaleBy(x: s, y: -s)
    let path = CGMutablePath()
    path.move(to: CGPoint(x: 1.2, y: 6))
    path.addLine(to: CGPoint(x: 10.5, y: 6))
    path.addArc(center: CGPoint(x: 10.5, y: 3.6), radius: 2.4, startAngle: .pi / 2, endAngle: -.pi * 0.95, clockwise: true)
    path.move(to: CGPoint(x: 3.2, y: 9.4))
    path.addLine(to: CGPoint(x: 14.8, y: 9.4))
    path.move(to: CGPoint(x: 1.2, y: 12.8))
    path.addLine(to: CGPoint(x: 8.6, y: 12.8))
    path.addArc(center: CGPoint(x: 8.6, y: 14.6), radius: 1.8, startAngle: -.pi / 2, endAngle: .pi * 0.95, clockwise: false)
    ctx.addPath(path)
    ctx.setLineWidth(64 / s)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    ctx.strokePath()
    ctx.restoreGState()
}

// MARK: - The icon files (the same in every app of the family)

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let space = CGColorSpace(name: CGColorSpace.sRGB)!
let white = CGColor(colorSpace: space, components: [1, 1, 1, 1])!

/// Apple-style continuous corners (superellipse).
func squircle(_ rect: CGRect, exponent: CGFloat = 5) -> CGPath {
    let path = CGMutablePath()
    let a = rect.width / 2, b = rect.height / 2
    let steps = 720
    for i in 0...steps {
        let t = CGFloat(i) / CGFloat(steps) * 2 * .pi
        let c = cos(t), s = sin(t)
        let x = rect.midX + a * (c < 0 ? -1 : 1) * pow(abs(c), 2 / exponent)
        let y = rect.midY + b * (s < 0 ? -1 : 1) * pow(abs(s), 2 / exponent)
        if i == 0 { path.move(to: CGPoint(x: x, y: y)) } else { path.addLine(to: CGPoint(x: x, y: y)) }
    }
    path.closeSubpath()
    return path
}

/// A transparent 1024 × 1024 image, drawn into with white as the colour.
func image(_ draw: (CGContext) -> Void) -> CGImage {
    let ctx = CGContext(data: nil, width: 1024, height: 1024, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.setFillColor(white)
    ctx.setStrokeColor(white)
    draw(ctx)
    return ctx.makeImage()!
}

func writePNG(_ image: CGImage, to url: URL) throws {
    try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!.write(to: url)
}

// Resources/AppIcon.icon. In the Icon Composer format the 1024 canvas is the whole tile: the system cuts the squircle and
// leaves the margins itself. So the mark, laid out on the body of the flat drawing (824 of 1024 from 100), is scaled by
// 1024 / 824 to take the same part of the tile. One layer, the white mark on transparent; a solid fill in the body's
// colour; no glass, shadow, translucency or specular highlights, so the icon stays flat. On macOS 26 such an icon shows
// without the grey plate that the system puts around plain .icns icons.
let package = root.appendingPathComponent("Resources/AppIcon.icon")
try? FileManager.default.removeItem(at: package)
try FileManager.default.createDirectory(at: package.appendingPathComponent("Assets"), withIntermediateDirectories: true)
try writePNG(image { ctx in
    ctx.scaleBy(x: 1024 / 824, y: 1024 / 824)
    ctx.translateBy(x: -100, y: -100)
    drawMark(ctx)
}, to: package.appendingPathComponent("Assets/mark.png"))
let fill = String(format: "srgb:%.5f,%.5f,%.5f,1.00000", bodyColor.red, bodyColor.green, bodyColor.blue)
try Data("""
{
  "fill" : {
    "solid" : "\(fill)"
  },
  "groups" : [
    {
      "layers" : [
        {
          "glass" : false,
          "image-name" : "mark.png",
          "name" : "mark"
        }
      ],
      "shadow" : {
        "kind" : "none",
        "opacity" : 0
      },
      "specular" : false,
      "translucency" : {
        "enabled" : false,
        "value" : 0
      }
    }
  ],
  "supported-platforms" : {
    "squares" : [
      "macOS"
    ]
  }
}

""".utf8).write(to: package.appendingPathComponent("icon.json"))

// Resources/AppIcon-1024.png: the whole icon, the body in the squircle with the mark, for the README.
try writePNG(image { ctx in
    ctx.addPath(squircle(CGRect(x: 100, y: 100, width: 824, height: 824)))
    ctx.setFillColor(CGColor(colorSpace: space, components: [bodyColor.red, bodyColor.green, bodyColor.blue, 1])!)
    ctx.fillPath()
    ctx.setFillColor(white)
    drawMark(ctx)
}, to: root.appendingPathComponent("Resources/AppIcon-1024.png"))
print("Resources/AppIcon.icon and Resources/AppIcon-1024.png written")
