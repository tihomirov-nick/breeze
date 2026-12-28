import AppKit
import SwiftUI
import BreezeCore

// Breeze's look: native surfaces after the macOS design guide Nikita sent (github.com/ceorkm/macos-design-skill).
// Light and dark are designed separately rather than inverted: light keeps its levels close (white cards on #F5F5F7),
// dark spreads them apart (#1C1C1E, #2C2C2E) and doubles the shadows. The panel and the sidebars are vibrant, the
// content is opaque. Cards are told apart by layered shadows and a 0.5 pt edge, not by frames. The family stays in the
// black and white: the brand color is near-black in light and near-white in dark, the icons are flat.

extension Color {
    /// A color with its own value for light and for dark.
    init(light: NSColor, dark: NSColor) {
        self.init(nsColor: NSColor(name: nil) { appearance in
            appearance.isDark ? dark : light
        })
    }

    init(light: UInt32, dark: UInt32) {
        self.init(light: NSColor(hex: light), dark: NSColor(hex: dark))
    }
}

extension NSAppearance {
    var isDark: Bool {
        [.darkAqua, .vibrantDark, .accessibilityHighContrastDarkAqua, .accessibilityHighContrastVibrantDark]
            .contains(bestMatch(from: [.aqua, .darkAqua, .vibrantLight, .vibrantDark,
                                       .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua,
                                       .accessibilityHighContrastVibrantLight, .accessibilityHighContrastVibrantDark]) ?? .aqua)
    }
}

extension NSColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }
}

/// The brand color: near-black in light, near-white in dark, as the black and white icons of the family.
enum Brand {
    static let color = Color(light: 0x1D1D1F, dark: 0xF5F5F7)
    /// Text and symbols on the brand color.
    static let ink = Color(light: 0xFFFFFF, dark: 0x1C1C1E)
}

enum Palette {
    static let text = Color(light: 0x1D1D1F, dark: 0xF5F5F7)
    static let secondary = Color(light: 0x6E6E73, dark: 0x98989D)
    static let tertiary = Color(light: 0xAEAEB2, dark: 0x636366)
    /// The opaque content of a window, under the cards.
    static let content = Color(light: 0xF5F5F7, dark: 0x1C1C1E)
    /// A card: white on light gray, a lighter gray on dark.
    static let card = Color(light: .white, dark: NSColor(hex: 0xFFFFFF, alpha: 0.07))
    /// A card on the vibrant panel: lets a little of the material through.
    static let panelCard = Color(light: NSColor(hex: 0xFFFFFF, alpha: 0.72), dark: NSColor(hex: 0xFFFFFF, alpha: 0.07))
    /// The line between the rows of a card.
    static let separator = Color(light: NSColor(hex: 0x000000, alpha: 0.07), dark: NSColor(hex: 0xFFFFFF, alpha: 0.08))
    /// Capsules, tracks, fields.
    static let control = Color(light: NSColor(hex: 0x000000, alpha: 0.06), dark: NSColor(hex: 0xFFFFFF, alpha: 0.12))
    static let controlHover = Color(light: NSColor(hex: 0x000000, alpha: 0.1), dark: NSColor(hex: 0xFFFFFF, alpha: 0.18))
    static let controlPressed = Color(light: NSColor(hex: 0x000000, alpha: 0.14), dark: NSColor(hex: 0xFFFFFF, alpha: 0.24))
    /// Under a row or a sidebar item the pointer is on.
    static let hover = Color(light: NSColor(hex: 0x000000, alpha: 0.04), dark: NSColor(hex: 0xFFFFFF, alpha: 0.06))
    /// The chosen item of a sidebar: quiet, not the accent.
    static let selection = Color(light: NSColor(hex: 0x000000, alpha: 0.08), dark: NSColor(hex: 0xFFFFFF, alpha: 0.1))
    static let switchOff = Color(light: NSColor(hex: 0x000000, alpha: 0.12), dark: NSColor(hex: 0xFFFFFF, alpha: 0.22))
    /// The 0.5 pt edge that defines a card without a frame.
    static let edge = Color(light: NSColor(hex: 0x000000, alpha: 0.06), dark: NSColor(hex: 0xFFFFFF, alpha: 0.07))
    /// The close and the soft shadow of a card, twice as strong in dark.
    static let shadowNear = Color(light: NSColor(hex: 0x000000, alpha: 0.06), dark: NSColor(hex: 0x000000, alpha: 0.24))
    static let shadowFar = Color(light: NSColor(hex: 0x000000, alpha: 0.05), dark: NSColor(hex: 0x000000, alpha: 0.2))
}

enum Metrics {
    /// Cards 8 pt, as the guide says for macOS; continuous corners.
    static let cardRadius: CGFloat = 10
    /// The panel under the menu bar icon.
    static let panelRadius: CGFloat = 12
    /// Padding of the window and the panel.
    static let inset: CGFloat = 12
    /// Between the cards.
    static let gap: CGFloat = 8
    static let rowHeight: CGFloat = 34
    static let sidebarWidth: CGFloat = 216
    /// The top bar of a window: the drag zone, with the traffic lights in the sidebar beside it.
    static let topBar: CGFloat = 52
}

/// Vibrancy: an AppKit material behind SwiftUI. While previews are drawn (no window server compositing) a plain color
/// close to the material stands in.
struct Vibrancy: NSViewRepresentable {
    var material: NSVisualEffectView.Material
    var blending: NSVisualEffectView.BlendingMode = .behindWindow

    static var drawsFlat = false

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.state = .followsWindowActiveState
        view.isEmphasized = false
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        view.material = material
        view.blendingMode = blending
        view.state = material == .popover || material == .menu ? .active : .followsWindowActiveState
    }
}

/// The material, or its stand-in in previews.
struct MaterialBackground: View {
    var material: NSVisualEffectView.Material

    var body: some View {
        if Vibrancy.drawsFlat {
            switch material {
            case .sidebar: Color(light: NSColor(hex: 0xE9E8EC, alpha: 0.96), dark: NSColor(hex: 0x2A292D, alpha: 0.96))
            default: Color(light: NSColor(hex: 0xF0EFF3, alpha: 0.97), dark: NSColor(hex: 0x252428, alpha: 0.97))
            }
        } else {
            Vibrancy(material: material)
        }
    }
}

/// A tap on the trackpad, felt when a finger rests on it.
enum Haptics {
    static func tap() {
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
    }
}

// MARK: - Cards and rows

extension View {
    /// A card: its own surface, a 0.5 pt edge and two layered shadows, close and soft. No frame.
    func card(radius: CGFloat = Metrics.cardRadius, fill: Color = Palette.card) -> some View {
        background {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(fill)
                .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(Palette.edge, lineWidth: 0.5))
                .shadow(color: Palette.shadowNear, radius: 1, y: 0.5)
                .shadow(color: Palette.shadowFar, radius: 8, y: 3)
        }
    }

    /// A card on the vibrant panel.
    func panelCard() -> some View {
        card(fill: Palette.panelCard)
    }
}

/// A shortcut as a small key cap: «⌘1», «Esc».
struct KeyHint: View {
    let keys: String

    init(_ keys: String) {
        self.keys = keys
    }

    var body: some View {
        Text(verbatim: keys)
            .font(.system(size: 10.5, weight: .medium))
            .foregroundStyle(Palette.secondary)
            .padding(.horizontal, 5)
            .frame(minHeight: 16)
            .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Palette.control))
            .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(Palette.edge, lineWidth: 0.5))
            .accessibilityHidden(true)
    }
}

/// The line between the rows of a card.
struct Separator: View {
    var leading: CGFloat = 12

    var body: some View {
        Rectangle()
            .fill(Palette.separator)
            .frame(height: 1)
            .padding(.leading, leading)
    }
}

/// The name of a group of rows, above its card.
struct SectionTitle: View {
    let title: String

    init(_ title: String) {
        self.title = title
    }

    var body: some View {
        Text(title)
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundStyle(Palette.secondary)
            .lineLimit(1)
            .padding(.horizontal, 4)
            .frame(maxWidth: .infinity, minHeight: 22, alignment: .leading)
    }
}

/// One line of a card: the name on the left, the control on the right. What it does is in the tooltip.
struct Row<Control: View>: View {
    let title: String
    var help: String?
    @ViewBuilder var control: Control

    var body: some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.system(size: 12.5, weight: .medium))
                .lineLimit(1)
            Spacer(minLength: 6)
            control
        }
        .padding(.horizontal, 12)
        .frame(minHeight: Metrics.rowHeight)
        .contentShape(Rectangle())
        .help(help ?? "")
    }
}

/// A quieter line under a row: a note on the left, a small button on the right.
struct NoteRow<Control: View>: View {
    let text: String
    var help: String?
    @ViewBuilder var control: Control

    var body: some View {
        HStack(spacing: 8) {
            Text(text)
                .font(.system(size: 11.5))
                .foregroundStyle(Palette.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .fadesText(text)
            Spacer(minLength: 6)
            control
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .frame(minHeight: Metrics.rowHeight)
        .contentShape(Rectangle())
        .help(help ?? "")
    }
}

/// A highlight under a row that reacts to clicks anywhere in it.
private struct RowHover: View {
    let hovering: Bool

    var body: some View {
        RoundedRectangle(cornerRadius: 9, style: .continuous)
            .fill(hovering ? Palette.hover : .clear)
            .padding(.horizontal, 4)
            .padding(.vertical, 2)
    }
}

/// A row with a switch: a click anywhere in the row flips it.
struct SwitchRow: View {
    let title: String
    var help: String?
    @Binding var isOn: Bool
    @State private var hovering = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Row(title: title, help: help) {
            Switch(isOn: $isOn)
        }
        // Unavailable (another switch turns it off): dimmed, and a click does nothing.
        .opacity(isEnabled ? 1 : 0.4)
        .background(RowHover(hovering: hovering && isEnabled))
        .onTapGesture {
            guard isEnabled else { return }
            isOn.toggle()
            Haptics.tap()
        }
        .onHover { hovering = $0 }
        .animation(Motion.hover, value: hovering)
        .animation(Motion.state, value: isEnabled)
        // VoiceOver: one switch named after the row.
        .accessibilityRepresentation {
            Toggle(title, isOn: $isOn)
                .accessibilityHint(help ?? "")
        }
    }
}

// MARK: - Controls

/// Sinks when pressed and comes back softly.
struct PressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        PressBody(configuration: configuration)
    }

    private struct PressBody: View {
        let configuration: ButtonStyleConfiguration
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            configuration.label
                .scaleEffect(configuration.isPressed && !reduceMotion ? 0.94 : 1)
                .brightness(configuration.isPressed ? -0.06 : 0)
                .animation(configuration.isPressed ? Motion.press : Motion.release, value: configuration.isPressed)
        }
    }
}

/// A switch as on iPhone: the brand color with a knob in its ink when on, the knob stretches while pressed and slides with
/// a spring.
struct Switch: View {
    @Binding var isOn: Bool

    var body: some View {
        Button {
            isOn.toggle()
            Haptics.tap()
        } label: {
            EmptyView()
        }
        .buttonStyle(SwitchStyle(isOn: isOn))
        .accessibilityValue(isOn ? L("Вкл") : L("Выкл"))
    }

    private struct SwitchStyle: ButtonStyle {
        let isOn: Bool

        func makeBody(configuration: Configuration) -> some View {
            let pressed = configuration.isPressed
            Capsule()
                .fill(isOn ? Brand.color : Palette.switchOff)
                .frame(width: 36, height: 21)
                .overlay(alignment: isOn ? .trailing : .leading) {
                    Capsule()
                        .fill(isOn ? Brand.ink : Color.white)
                        .frame(width: pressed ? 22 : 17, height: 17)
                        .padding(2)
                        .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
                }
                .contentShape(Capsule())
                .animation(Motion.state, value: isOn)
                .animation(pressed ? Motion.press : Motion.release, value: pressed)
        }
    }
}

/// A value chosen from a menu, as a capsule with a chevron: a click opens a native menu under it.
struct MenuCapsule: View {
    let title: String
    let help: String
    let makeMenu: () -> NSMenu
    @State private var hovering = false
    @State private var anchor = ViewAnchor()

    var body: some View {
        Button {
            anchor.popUp(makeMenu())
        } label: {
            HStack(spacing: 5) {
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .contentTransition(.opacity)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(Palette.secondary)
            }
            .padding(.horizontal, 10)
            .frame(height: 24)
            .background(Capsule().fill(hovering ? Palette.controlHover : Palette.control))
            .contentShape(Capsule())
            .background(AnchorView(anchor: anchor))
        }
        .buttonStyle(PressStyle())
        .onHover { hovering = $0 }
        .animation(Motion.hover, value: hovering)
        .animation(Motion.state, value: title)
        .help(help)
        .accessibilityLabel(help)
        .accessibilityValue(title)
    }
}

/// Capsule buttons drawn by the app: the main action is filled with the brand color (the title in its ink), the others are
/// translucent. They sink when pressed, come back softly and grow a bit under the pointer.
struct AppButtonStyle: ButtonStyle {
    enum Kind {
        /// The main action: a filled capsule in the brand color.
        case primary
        /// Everything else: a translucent capsule.
        case secondary
    }

    var kind: Kind

    func makeBody(configuration: Configuration) -> some View {
        AppButtonBody(kind: kind, configuration: configuration)
    }
}

private struct AppButtonBody: View {
    let kind: AppButtonStyle.Kind
    let configuration: ButtonStyleConfiguration
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.controlSize) private var controlSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false

    var body: some View {
        let pressed = configuration.isPressed
        let small = controlSize == .small || controlSize == .mini
        configuration.label
            .font(.system(size: small ? 12 : 13, weight: kind == .primary ? .semibold : .medium))
            .foregroundStyle(kind == .primary ? Brand.ink : Palette.text)
            .lineLimit(1)
            .padding(.horizontal, small ? 12 : 16)
            .padding(.vertical, small ? 5 : 7)
            .background(Capsule().fill(background(pressed: pressed)))
            .contentShape(Capsule())
            .scaleEffect(pressed && !reduceMotion ? 0.92 : (hovering && !reduceMotion ? 1.03 : 1))
            .brightness(pressed && kind == .primary ? -0.06 : 0)
            .opacity(isEnabled ? 1 : 0.4)
            // In quickly, back out slower.
            .animation(pressed ? Motion.press : Motion.release, value: pressed)
            .animation(Motion.hover, value: hovering)
            .animation(Motion.state, value: isEnabled)
            .onHover { hovering = $0 }
    }

    private func background(pressed: Bool) -> Color {
        switch kind {
        case .primary: return Brand.color.opacity(pressed ? 0.75 : (hovering ? 0.92 : 1))
        case .secondary: return pressed ? Palette.controlPressed : (hovering ? Palette.controlHover : Palette.control)
        }
    }
}

extension View {
    func appButton(_ kind: AppButtonStyle.Kind = .secondary) -> some View {
        buttonStyle(AppButtonStyle(kind: kind))
    }
}

// MARK: - Menus

/// Weak reference to an AppKit view placed behind a SwiftUI control, to open native menus under it: SwiftUI's Menu on
/// macOS draws a pop-up button of its own.
final class ViewAnchor {
    weak var view: NSView?

    func popUp(_ menu: NSMenu) {
        guard let view else { return }
        let below = view.isFlipped ? view.bounds.maxY + 6 : view.bounds.minY - 6
        menu.popUp(positioning: nil, at: NSPoint(x: view.bounds.minX, y: below), in: view)
    }
}

struct AnchorView: NSViewRepresentable {
    let anchor: ViewAnchor

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        anchor.view = view
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        anchor.view = view
    }
}

/// A menu item that runs a closure.
final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(_ title: String, checked: Bool = false, keyEquivalent: String = "", handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: keyEquivalent)
        target = self
        state = checked ? .on : .off
    }

    required init(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    @objc private func run() {
        handler()
    }
}
