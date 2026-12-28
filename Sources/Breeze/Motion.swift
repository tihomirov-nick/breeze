import AppKit
import SwiftUI

// How everything in Breeze moves: one set of curves for all the screens. Springs without a bounce for what a person
// changes: they answer at once, and a new change takes over from wherever the last one has got to, with its speed, so
// a quick second click never makes a jump. What changes by itself every second (numbers, graphs, gauges) is moved by
// Core Animation in the system's renderer instead (LiveText.swift, SparkView, GaugeView): SwiftUI would draw each
// frame of it in Breeze.

@MainActor
enum Motion {
    /// «Уменьшить движение» of System Settings, asked every time: it can change while Breeze runs.
    static var reduced: Bool {
        #if MOTION_CHECK
        if CommandLine.arguments.contains("--reduced") { return true }
        #endif
        return NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    /// Under the pointer.
    static let hover = Animation.smooth(duration: 0.18)
    /// A button going down, and coming back up.
    static let press = Animation.smooth(duration: 0.14)
    static let release = Animation.smooth(duration: 0.32)
    /// A control or a color changing its state: a switch, a chosen pill, a caption. The same curve as `layout`: a
    /// caption that changes while its row moves must not run ahead of the row.
    static var state: Animation { layout }
    /// Rows coming, going and changing places, cards and windows changing their height.
    static var layout: Animation { reduced ? fade : .smooth(duration: layoutDuration) }
    static let layoutDuration = 0.38
    /// Rows that change places by themselves every few seconds («Датчики»). SwiftUI draws every frame of it in Breeze,
    /// and a spring goes on for as long again after the eye has stopped seeing it: this one ends on time.
    static let order = Animation.easeInOut(duration: 0.28)
    /// What follows a finger that moves in steps: a slider or a point of the curve rounded to a degree.
    static let follow = Animation.interactiveSpring(response: 0.16, dampingFraction: 0.95)
    /// With «Уменьшить движение» nothing travels: things fade, briefly.
    static let fade = Animation.easeInOut(duration: 0.2)

    /// The time of the changes Core Animation draws.
    static let number: CFTimeInterval = 0.34
    /// Long enough for the changes of a fan speeding up, five a second, to melt into one even movement.
    static let gauge: CFTimeInterval = 0.7
    static let theme: CFTimeInterval = 0.35
}

extension AnyTransition {
    /// One page or state instead of another: the old one is gone before it muddles the new one.
    static var page: AnyTransition {
        // The new page starts a moment later: building it (charts, long lists) takes some frames, and the fade would lose
        // its beginning to them.
        .asymmetric(insertion: .opacity.animation(.easeOut(duration: 0.26).delay(0.06)), removal: .opacity.animation(.easeOut(duration: 0.16)))
    }

    /// A row that comes or goes while the ones below it make room.
    @MainActor static var row: AnyTransition {
        Motion.reduced ? .opacity : .opacity.combined(with: .offset(y: -8))
    }

    /// A dot or a small button.
    @MainActor static var pop: AnyTransition {
        Motion.reduced ? .opacity : .opacity.combined(with: .scale(scale: 0.6))
    }
}

extension View {
    /// A text that changes now and then (a title, a caption, the name in a capsule) fades into the new one, and what
    /// is around it makes room. Not for numbers that change by themselves: those are `LiveText`.
    func fadesText<V: Equatable>(_ value: V) -> some View {
        contentTransition(.opacity).animation(Motion.state, value: value)
    }
}

// MARK: - Core Animation

extension CALayer {
    /// Moves a number of the layer to a new value from wherever it is on screen now. Additive: the value is set at
    /// once and the difference melts away, so several changes in a row add up to one continuous movement instead of
    /// each starting from a standstill.
    func glide(_ keyPath: String, to value: CGFloat, duration: CFTimeInterval, timing: CAMediaTimingFunctionName = .easeInEaseOut) {
        let old = (self.value(forKeyPath: keyPath) as? CGFloat) ?? value
        guard old != value else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        setValue(value, forKeyPath: keyPath)
        CATransaction.commit()
        guard duration > 0 else { return }
        let move = CABasicAnimation(keyPath: keyPath)
        move.fromValue = old - value
        move.toValue = 0
        move.duration = duration
        move.isAdditive = true
        move.timingFunction = CAMediaTimingFunction(name: timing)
        move.fillMode = .backwards
        // No key: each runs to its end beside the others.
        add(move, forKey: nil)
    }

    /// A color or another value that cannot be added up, from what is on screen now.
    func ease(_ keyPath: String, to value: Any?, duration: CFTimeInterval) {
        let now = presentation()?.value(forKeyPath: keyPath) ?? self.value(forKeyPath: keyPath)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        setValue(value, forKeyPath: keyPath)
        CATransaction.commit()
        guard duration > 0, let now else { return }
        let move = CABasicAnimation(keyPath: keyPath)
        move.fromValue = now
        move.toValue = value
        move.duration = duration
        move.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        move.fillMode = .backwards
        add(move, forKey: keyPath)
    }
}

/// Behind the content of a window: when the Mac goes from light to dark or back, the whole window fades into its new
/// colors instead of switching them in one frame. The window keeps an appearance of its own, equal to the app's, so
/// that Breeze changes it itself: the fade and all the new colors go to the screen in one transaction. Left to AppKit,
/// the new colors could show for a frame before the fade began.
struct ThemeFade: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { Watcher() }
    func updateNSView(_ view: NSView, context: Context) {}

    private final class Watcher: NSView {
        private var watching: NSKeyValueObservation?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            watching = nil
            guard let window else { return }
            if window.appearance == nil { window.appearance = NSApp.effectiveAppearance }
            watching = NSApp.observe(\.effectiveAppearance) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.follow() }
            }
        }

        private func follow() {
            guard let window, window.appearance?.name != NSApp.effectiveAppearance.name else { return }
            // The frame of the window with its title and buttons, not only the content.
            guard window.isVisible, let content = window.contentView, let frame = content.superview, let layer = frame.layer else {
                window.appearance = NSApp.effectiveAppearance
                return
            }
            CATransaction.begin()
            let fade = CATransition()
            fade.type = .fade
            fade.duration = Motion.theme
            fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            fade.fillMode = .backwards
            layer.add(fade, forKey: "theme")
            window.appearance = NSApp.effectiveAppearance
            frame.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            CATransaction.commit()
            CATransaction.flush()
        }
    }
}

// MARK: - The height of a window

/// Keeps a window as tall as its content with the top edge in place. A new height is reached by the same spring as
/// the rows inside (`Motion.layout`), so the edge travels with them; a change on the way takes over with the speed.
@MainActor
final class WindowGlide: NSObject {
    private weak var window: NSWindow?
    private var link: CADisplayLink?
    private var target: CGFloat = 0
    private var height: CGFloat = 0
    private var speed: CGFloat = 0
    private var last: CFTimeInterval = 0

    init(_ window: NSWindow) {
        self.window = window
    }

    /// The height of the content.
    func set(_ new: CGFloat) {
        guard let window, new > 0, new != target else { return }
        target = new
        // On screen it travels; before that it is simply the right size.
        guard window.isVisible, !Motion.reduced else { return finish() }
        guard link == nil else { return }
        height = window.contentRect(forFrameRect: window.frame).height
        speed = 0
        last = CACurrentMediaTime()
        link = window.contentView?.displayLink(target: self, selector: #selector(step))
        link?.add(to: .main, forMode: .common)
        if link == nil { finish() }
    }

    func finish() {
        link?.invalidate()
        link = nil
        if target > 0 { apply(target) }
    }

    @objc private func step(_ link: CADisplayLink) {
        let now = CACurrentMediaTime(), t = CGFloat(min(now - last, 0.05))
        last = now
        // A critically damped spring, solved exactly over the frame: what SwiftUI calls `.smooth`.
        let omega = 2 * .pi / CGFloat(Motion.layoutDuration)
        let x = height - target, c = speed + omega * x, e = exp(-omega * t)
        height = target + (x + c * t) * e
        speed = (speed - omega * c * t) * e
        if abs(height - target) < 0.25, abs(speed) < 5 { return finish() }
        apply(height)
    }

    private func apply(_ height: CGFloat) {
        guard let window else { return }
        let scale = window.backingScaleFactor
        let rounded = (height * scale).rounded() / scale
        var frame = window.frame
        let size = window.frameRect(forContentRect: NSRect(x: 0, y: 0, width: frame.width, height: rounded)).height
        guard size != frame.height else { return }
        frame.origin.y = frame.maxY - size
        frame.size.height = size
        window.setFrame(frame, display: true)
    }
}

/// The content of a window that `WindowGlide` sizes: at its own height from the top, whatever the window has reached.
struct TopPinned<Content: View>: View {
    let measured: @MainActor (CGFloat) -> Void
    @ViewBuilder var content: Content

    var body: some View {
        content
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in measured(height) }
            .frame(minHeight: 0, maxHeight: .infinity, alignment: .top)
    }
}
