import AppKit
import SwiftUI

/// A short text with numbers that change by themselves: temperatures, fan speeds, targets. A digit that changes rolls
/// a little and fades into the new one, up when the number grows, down when it falls; the others stay still. Drawn by
/// Core Animation: each digit is a ready picture in a layer of its own, and the system's renderer moves them, so a
/// changing number costs Breeze next to nothing (SwiftUI's `numericText` drew every frame of it here and took a third
/// of a core).
struct LiveText: NSViewRepresentable {
    struct Piece: Equatable {
        var text: String
        var font: NSFont
        var color: Color
    }

    enum Alignment { case leading, center, trailing }

    var pieces: [Piece]
    /// Leading: as wide as the text. Center and trailing: as wide as it is allowed, so the text keeps its place while
    /// its width changes; give those a frame.
    var alignment: Alignment

    init(_ pieces: [Piece], alignment: Alignment = .leading) {
        self.pieces = pieces
        self.alignment = alignment
    }

    init(_ text: String, size: CGFloat, weight: NSFont.Weight = .regular, design: NSFontDescriptor.SystemDesign = .default,
         color: Color = Palette.text, alignment: Alignment = .leading) {
        self.init([Piece(text: text, font: Self.font(size, weight, design), color: color)], alignment: alignment)
    }

    func makeNSView(context: Context) -> LiveTextView { LiveTextView() }

    func updateNSView(_ view: LiveTextView, context: Context) {
        view.show(pieces, alignment: alignment)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: LiveTextView, context: Context) -> CGSize? {
        nsView.show(pieces, alignment: alignment)
        let size = nsView.textSize
        guard alignment != .leading, let width = proposal.width, width.isFinite else { return size }
        return CGSize(width: max(width, 0), height: size.height)
    }

    private struct FontKey: Hashable {
        let size: CGFloat, weight: CGFloat, design: NSFontDescriptor.SystemDesign
    }

    @MainActor private static var fonts: [FontKey: NSFont] = [:]

    /// The system font with digits of one width.
    @MainActor static func font(_ size: CGFloat, _ weight: NSFont.Weight, _ design: NSFontDescriptor.SystemDesign = .default) -> NSFont {
        let key = FontKey(size: size, weight: weight.rawValue, design: design)
        if let font = fonts[key] { return font }
        var descriptor = NSFont.systemFont(ofSize: size, weight: weight).fontDescriptor
        descriptor = descriptor.withDesign(design) ?? descriptor
        descriptor = descriptor.addingAttributes([.featureSettings: [[
            NSFontDescriptor.FeatureKey.typeIdentifier: kNumberSpacingType,
            NSFontDescriptor.FeatureKey.selectorIdentifier: kMonospacedNumbersSelector,
        ]]])
        let font = NSFont(descriptor: descriptor, size: size) ?? .monospacedDigitSystemFont(ofSize: size, weight: weight)
        fonts[key] = font
        return font
    }
}

class LiveTextView: NSView {
    /// A digit, or a run of other characters.
    private struct Token: Equatable {
        var text: String
        var font: NSFont
        var color: Color
        var isDigit: Bool
    }

    private struct Slot {
        var token: Token
        var layer: CALayer
    }

    private var pieces: [LiveText.Piece] = []
    private var alignment = LiveText.Alignment.leading
    private var slots: [Slot] = []
    /// Holds the letters; its origin is the edge (or the middle) the text keeps to.
    private let line = CALayer()
    private(set) var textSize = CGSize.zero
    private var ascent: CGFloat = 0
    private var changedAt: CFTimeInterval = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.addSublayer(line)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Clicks go to the button or the row the text is in.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        still { line.position = anchor }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        redraw()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        redraw()
    }

    private var anchor: CGPoint {
        // On the pixels, or the digits would blur.
        let x: CGFloat = switch alignment {
        case .leading: 0
        case .center: bounds.midX
        case .trailing: bounds.maxX
        }
        return CGPoint(x: (x * scale).rounded() / scale, y: ((bounds.height - textSize.height) / 2 * scale).rounded() / scale)
    }

    private var scale: CGFloat { window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2 }

    private func still(_ change: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        change()
        CATransaction.commit()
    }

    func show(_ new: [LiveText.Piece], alignment: LiveText.Alignment) {
        guard new != pieces || alignment != self.alignment else { return }
        let old = pieces
        let animated = !old.isEmpty && alignment == self.alignment && window?.isVisible == true
        pieces = new
        self.alignment = alignment
        let text = new.map(\.text).joined()
        setAccessibilityValue(text)

        let tokens = Self.tokens(new)
        let fonts = Set(new.map(\.font))
        ascent = fonts.map(\.ascender).max() ?? 0
        let widths = tokens.map { Glyphs.width($0.text, $0.font) }
        let total = widths.reduce(0, +)
        textSize = CGSize(width: total.rounded(.up),
                          height: (ascent + (fonts.map { -$0.descender }.max() ?? 0)).rounded(.up))
        var x: CGFloat = switch alignment {
        case .leading: 0
        case .center: -total / 2
        case .trailing: -total
        }
        let places = widths.map { width -> CGFloat in
            defer { x += width }
            return (x * scale).rounded() / scale - Glyphs.pad
        }

        // Fast changes (the speeds, ten times a second) take less time each, so they do not pile up.
        let now = CACurrentMediaTime()
        // Faster than eight a second it is a counter running: a fade would only blur it.
        let pause = now - changedAt
        let duration = animated && pause > 0.12 ? min(pause * 0.9, Motion.number) : 0
        changedAt = now
        let up = (Self.number(text) ?? 0) >= (Self.number(old.map(\.text).joined()) ?? 0)

        // Numbers grow to the left when they keep to the right edge: the places are counted from the edge that stays.
        let fromEnd = alignment == .trailing
        let left = fromEnd ? Array(slots.reversed()) : slots
        var result: [Slot] = []
        for i in tokens.indices {
            let index = fromEnd ? tokens.count - 1 - i : i
            let token = tokens[index], place = places[index]
            if i < left.count, left[i].token == token {
                result.append(left[i])
                left[i].layer.glide("position.x", to: place, duration: duration)
                continue
            }
            let was = i < left.count ? left[i] : nil
            let roll = was.map { $0.token.isDigit && token.isDigit && $0.token.text != token.text } ?? false
            let shift = roll && !Motion.reduced ? (up ? -1 : 1) * token.font.pointSize * 0.35 : 0
            if let was { dismiss(was.layer, shift: -shift, duration: duration) }
            let layer = CALayer()
            layer.anchorPoint = .zero
            layer.actions = ["contents": NSNull(), "position": NSNull(), "bounds": NSNull(), "opacity": NSNull()]
            draw(token, in: layer)
            layer.position = CGPoint(x: place, y: 0)
            still { line.addSublayer(layer) }
            if duration > 0 {
                add("opacity", from: 0, to: 1, on: layer, duration)
                if shift != 0 { add("transform.translation.y", from: shift, to: 0, on: layer, duration) }
            }
            result.append(Slot(token: token, layer: layer))
        }
        for slot in left.dropFirst(tokens.count) { dismiss(slot.layer, shift: 0, duration: duration) }
        slots = fromEnd ? result.reversed() : result
        still { line.position = anchor }
    }

    private func add(_ keyPath: String, from: CGFloat, to: CGFloat, on layer: CALayer, _ duration: CFTimeInterval) {
        let animation = CABasicAnimation(keyPath: keyPath)
        animation.fromValue = from
        animation.toValue = to
        animation.duration = duration
        animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
        animation.fillMode = .backwards
        layer.add(animation, forKey: keyPath)
    }

    /// The old digit leaves from wherever it has got to.
    private func dismiss(_ layer: CALayer, shift: CGFloat, duration: CFTimeInterval) {
        guard duration > 0 else { return still { layer.removeFromSuperlayer() } }
        CATransaction.begin()
        CATransaction.setCompletionBlock { layer.removeFromSuperlayer() }
        layer.ease("opacity", to: Float(0), duration: duration)
        if shift != 0 { layer.ease("transform.translation.y", to: shift, duration: duration) }
        CATransaction.commit()
    }

    /// The same text in the colors or the pixels of now; the window fades as a whole (`ThemeFade`).
    private func redraw() {
        still { for slot in slots { draw(slot.token, in: slot.layer) } }
    }

    private func draw(_ token: Token, in layer: CALayer) {
        var color = CGColor.black
        effectiveAppearance.performAsCurrentDrawingAppearance {
            color = (NSColor(token.color).usingColorSpace(.sRGB) ?? .black).cgColor
        }
        let image = Glyphs.image(token.text, token.font, color, ascent: ascent, height: textSize.height, scale: scale)
        layer.contentsScale = scale
        layer.contents = image
        layer.bounds = CGRect(x: 0, y: 0, width: CGFloat(image?.width ?? 0) / scale, height: CGFloat(image?.height ?? 0) / scale)
    }

    private static func tokens(_ pieces: [LiveText.Piece]) -> [Token] {
        var tokens: [Token] = []
        for piece in pieces {
            var run = ""
            func flush() {
                if !run.isEmpty { tokens.append(Token(text: run, font: piece.font, color: piece.color, isDigit: false)) }
                run = ""
            }
            for character in piece.text {
                if character.isASCII, character.isNumber {
                    flush()
                    tokens.append(Token(text: String(character), font: piece.font, color: piece.color, isDigit: true))
                } else {
                    run.append(character)
                }
            }
            flush()
        }
        return tokens
    }

    /// The first number in the text, to tell up from down.
    private static func number(_ text: String) -> Double? {
        Double(text.drop { !$0.isNumber }.prefix { $0.isNumber || $0 == "." })
    }
}

/// The pictures of digits and short runs, drawn once for each font and color.
@MainActor
private enum Glyphs {
    /// Room on each side of a picture: a glyph may reach past its advance.
    static let pad: CGFloat = 2

    private struct Key: Hashable {
        let text: String, font: NSFont, color: CGColor, ascent: CGFloat, height: CGFloat, scale: CGFloat
    }

    private struct WidthKey: Hashable { let text: String, font: NSFont }

    private static var images: [Key: CGImage] = [:]
    private static var widths: [WidthKey: CGFloat] = [:]

    private static func line(_ text: String, _ font: NSFont, _ color: CGColor) -> CTLine {
        CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
            .font: font, NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
        ]))
    }

    static func width(_ text: String, _ font: NSFont) -> CGFloat {
        let key = WidthKey(text: text, font: font)
        if let width = widths[key] { return width }
        let width = CGFloat(CTLineGetTypographicBounds(line(text, font, .black), nil, nil, nil))
        if widths.count > 800 { widths = [:] }
        widths[key] = width
        return width
    }

    static func image(_ text: String, _ font: NSFont, _ color: CGColor, ascent: CGFloat, height: CGFloat, scale: CGFloat) -> CGImage? {
        let key = Key(text: text, font: font, color: color, ascent: ascent, height: height, scale: scale)
        if let image = images[key] { return image }
        let size = CGSize(width: ((width(text, font) + 2 * pad) * scale).rounded(.up), height: (height * scale).rounded(.up))
        guard let ctx = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        ctx.scaleBy(x: scale, y: scale)
        // The baseline on a pixel, as text on screen has it.
        ctx.textPosition = CGPoint(x: pad, y: ((height - ascent) * scale).rounded() / scale)
        CTLineDraw(line(text, font, color), ctx)
        let image = ctx.makeImage()
        if images.count > 800 { images = [:] }
        images[key] = image
        return image
    }
}

// MARK: - A number that counts

/// The speed of a fan in its gauge: it counts through the tens to a new value instead of leaping over them, by the
/// same law as the arc round it (`CALayer.glide`), so the two arrive together. It counts only while there is
/// something to count, thirty steps a second; a lone change of a digit rolls, as in `LiveText`.
struct LiveCounter: NSViewRepresentable {
    let value: Double
    let size: CGFloat

    func makeNSView(context: Context) -> CounterView { CounterView() }

    func updateNSView(_ view: CounterView, context: Context) {
        view.count(to: value, font: LiveText.font(size, .regular, .rounded))
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: CounterView, context: Context) -> CGSize? {
        nsView.count(to: value, font: LiveText.font(size, .regular, .rounded))
        return CGSize(width: proposal.width ?? nsView.textSize.width, height: nsView.textSize.height)
    }
}

final class CounterView: LiveTextView {
    private var value: Double?
    private var font: NSFont?
    /// The changes still melting away: how much each was and when it came.
    private var steps: [(by: Double, at: CFTimeInterval)] = []
    private var timer: Timer?

    func count(to new: Double, font: NSFont) {
        self.font = font
        guard let old = value, window?.isVisible == true, !Motion.reduced else {
            value = new
            steps = []
            return write(new)
        }
        guard new != old else { return }
        value = new
        steps.append((new - old, CACurrentMediaTime()))
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 1 / 30, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { return timer.invalidate() }
                self.step()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func step() {
        guard let value else { return }
        let now = CACurrentMediaTime()
        steps.removeAll { now - $0.at >= Motion.gauge }
        let left = steps.reduce(0) { sum, step in
            let t = (now - step.at) / Motion.gauge
            // What is left of the step under an even ease in and out.
            return sum + step.by * (1 - t * t * (3 - 2 * t))
        }
        write(value - left)
        guard steps.isEmpty || window?.isVisible != true else { return }
        steps = []
        write(value)
        timer?.invalidate()
        timer = nil
    }

    /// In tens, as the speeds come (`FanSpeeds`); the value itself once it is reached.
    private func write(_ number: Double) {
        guard let font else { return }
        let shown = number == value ? number.rounded() : (number / 10).rounded() * 10
        show([.init(text: "\(Int(shown))", font: font, color: Palette.text)], alignment: .center)
    }
}

// MARK: - The gauge of a fan

/// The ring of `FanGauge`: the track, the arc of the speed and the tick of the target. The arc and the tick glide to
/// each new value in the system's renderer.
struct GaugeRing: NSViewRepresentable {
    /// From 0 to 1 of the ring.
    let value: Double
    let target: Double?

    /// The ring's own size and the room round it for the ends of the lines.
    static let size: CGFloat = 84
    static let room: CGFloat = 4

    func makeNSView(context: Context) -> GaugeView { GaugeView() }

    func updateNSView(_ view: GaugeView, context: Context) {
        view.show(value: value, target: target)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: GaugeView, context: Context) -> CGSize? {
        CGSize(width: Self.size + 2 * Self.room, height: Self.size + 2 * Self.room)
    }
}

final class GaugeView: NSView {
    private let track = CAShapeLayer(), arc = CAShapeLayer(), tick = CALayer(), needle = CALayer()
    private var value: Double?
    private var target: Double?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        let side = GaugeRing.size + 2 * GaugeRing.room
        let box = CGRect(x: 0, y: 0, width: side, height: side)
        let path = CGMutablePath()
        // Three quarters of a circle, from the lower left over the top to the lower right.
        path.addArc(center: CGPoint(x: side / 2, y: side / 2), radius: GaugeRing.size / 2,
                    startAngle: .pi * 1.25, endAngle: -.pi * 0.25, clockwise: true)
        for ring in [track, arc] {
            ring.frame = box
            ring.path = path
            ring.fillColor = nil
            ring.lineWidth = 6
            ring.lineCap = .round
            layer?.addSublayer(ring)
        }
        arc.strokeEnd = 0
        arc.opacity = 0
        needle.frame = box
        needle.opacity = 0
        tick.frame = CGRect(x: side / 2 - 1, y: side / 2 + 38 - 5.5, width: 2, height: 11)
        needle.addSublayer(tick)
        layer?.addSublayer(needle)
        color()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        color()
    }

    private func color() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            track.strokeColor = NSColor(Palette.control).cgColor
            arc.strokeColor = NSColor(Brand.color).cgColor
            tick.backgroundColor = NSColor(Palette.text).cgColor
        }
        CATransaction.commit()
    }

    func show(value: Double, target: Double?) {
        let duration = self.value != nil && window?.isVisible == true ? Motion.gauge : 0
        if value != self.value {
            self.value = value
            arc.glide("strokeEnd", to: value, duration: duration)
            // A round end would leave a dot at zero.
            let shown: Float = value > 0.002 ? 1 : 0
            if arc.opacity != shown { arc.ease("opacity", to: shown, duration: duration) }
        }
        guard target != self.target else { return }
        if let target {
            let angle = -(-0.75 + 1.5 * target) * .pi
            // A tick that was not there appears in its place, it does not travel to it.
            needle.glide("transform.rotation.z", to: angle, duration: self.target == nil ? 0 : duration)
        }
        if (target == nil) != (self.target == nil) { needle.ease("opacity", to: Float(target == nil ? 0 : 1), duration: duration) }
        self.target = target
    }
}
