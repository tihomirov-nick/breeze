import AppKit
import BreezeCore
import BreezeHelperCore
import SwiftUI

// The pieces of the panel under the menu bar icon: big numbers, sparklines, fan gauges, preset pills, parts.

/// The last three minutes of a sensor as a smooth line, scaled to its own range (at least 4 °C, so noise stays flat).
/// Drawn by Core Animation (`SparkView`): the line glides left with time at the rate of the screen and eases into a
/// new scale, and all of that runs in the system's renderer, not in Breeze, which only hands over a new path once a
/// second.
struct Sparkline: NSViewRepresentable {
    let history: SensorHistory?
    var lineWidth: CGFloat = 1.5
    var color: Color = Palette.text.opacity(0.85)

    func makeNSView(context: Context) -> SparkView {
        SparkView()
    }

    func updateNSView(_ view: SparkView, context: Context) {
        view.style(lineWidth: lineWidth, color: NSColor(color))
        view.show(history)
    }
}

/// See `Sparkline`. Time runs along x at a fixed rate (the newest sample at the right edge), the values along y between
/// the lowest and highest shown. A new sample slides in from the right over the time until the next one is due; a new
/// scale morphs the same points from the old place to the new one.
final class SparkView: NSView {
    private let line = CAShapeLayer()
    private var color = NSColor.labelColor
    private var history: SensorHistory?
    /// The middle and the span of the values on the scale now, °C.
    private var scale: (mid: Double, span: Double)?

    static let seconds = Double(SensorHistory.capacity - 1)
    static let rescaleDuration: CFTimeInterval = 0.6

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        line.fillColor = nil
        line.lineCap = .round
        line.lineJoin = .round
        layer?.addSublayer(line)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { false }

    func style(lineWidth: CGFloat, color: NSColor) {
        if line.lineWidth != lineWidth { line.lineWidth = lineWidth }
        guard color != self.color else { return }
        self.color = color
        applyColor()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColor()
    }

    private func applyColor() {
        var cg: CGColor?
        effectiveAppearance.performAsCurrentDrawingAppearance { cg = color.cgColor }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        line.strokeColor = cg
        CATransaction.commit()
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        line.frame = bounds
        line.removeAllAnimations()
        if let history { line.path = path(history, scale: Self.scale(of: history, in: bounds.width)) }
        CATransaction.commit()
    }

    func show(_ new: SensorHistory?) {
        guard new != history else { return }
        let old = history
        history = new
        guard let new, bounds.width > 0 else {
            line.path = nil
            return
        }
        let newScale = Self.scale(of: new, in: bounds.width)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let target = path(new, scale: newScale)
        // The new points as they would sit on the old scale: the same pieces, so Core Animation can morph them.
        if let oldScale = scale, oldScale != newScale, !Motion.reduced {
            let morph = CABasicAnimation(keyPath: "path")
            morph.fromValue = path(new, scale: oldScale)
            morph.toValue = target
            morph.duration = Self.rescaleDuration
            morph.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            morph.fillMode = .backwards
            line.add(morph, forKey: "rescale")
        }
        line.path = target
        scale = newScale
        // Time moved on by whole seconds: the line slides that far left over as long, starting from wherever the last
        // slide has got to, so it never jumps.
        if let was = old?.lastSecond, let now = new.lastSecond, now > was, !Motion.reduced {
            let pixels = CGFloat(now - was) * bounds.width / Self.seconds
            let left = (line.presentation()?.value(forKeyPath: "transform.translation.x") as? CGFloat) ?? 0
            let slide = CABasicAnimation(keyPath: "transform.translation.x")
            slide.fromValue = left + pixels
            slide.toValue = 0
            slide.duration = min(Double(now - was), 3)
            slide.timingFunction = CAMediaTimingFunction(name: .linear)
            slide.fillMode = .backwards
            line.add(slide, forKey: "slide")
        }
        CATransaction.commit()
    }

    /// The samples that show (and one past the left edge), on the scale of the ones in view.
    private static func scale(of history: SensorHistory, in width: CGFloat) -> (mid: Double, span: Double) {
        let shown = history.samples.suffix(Int(seconds) + 1)
        let low = shown.min() ?? 0, high = shown.max() ?? 0
        // Rounded to a tenth of a degree, so the scale (and the morph) changes only when the range really does.
        let span = (max(high - low, 4) * 10).rounded(.up) / 10
        return (((low + high) / 2 * 10).rounded() / 10, span)
    }

    private func path(_ history: SensorHistory, scale: (mid: Double, span: Double)) -> CGPath {
        let samples = history.samples.suffix(Int(Self.seconds) + 2)
        let width = Double(bounds.width), height = Double(bounds.height)
        let step = width / Self.seconds
        let count = samples.count
        let points = samples.enumerated().map { i, value in
            MonotoneCurve.Point(width - Double(count - 1 - i) * step,
                                height * (0.5 + (value - scale.mid) / scale.span * 0.9))
        }
        let path = CGMutablePath()
        guard let first = points.first else { return path }
        path.move(to: CGPoint(x: first.x, y: first.y))
        for piece in MonotoneCurve.segments(points) {
            path.addCurve(to: CGPoint(x: piece.end.x, y: piece.end.y),
                          control1: CGPoint(x: piece.control1.x, y: piece.control1.y),
                          control2: CGPoint(x: piece.control2.x, y: piece.control2.y))
        }
        return path
    }
}

/// A temperature in large digits with its name above and its sparkline below.
struct BigTemperature: View {
    let title: String
    let history: SensorHistory?
    var size: CGFloat = 30
    var warning = false

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Text(title)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Palette.secondary)
                    .lineLimit(1)
                if warning { Circle().fill(Warning.color).frame(width: 5, height: 5).transition(.pop) }
            }
            .animation(Motion.state, value: warning)
            LiveText([.init(text: history.map { "\(Int($0.current.rounded()))" } ?? "—", font: LiveText.font(size, .light, .rounded),
                            color: warning ? Warning.color : Palette.text),
                      .init(text: "°", font: LiveText.font(size * 0.6, .light, .rounded), color: Palette.secondary)])
            Sparkline(history: history, lineWidth: 1.2, color: Palette.text.opacity(0.6))
                .frame(height: 14)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A fan as a ring: the speed now fills the arc over the fan's range from 0, the target is a tick, the number sits
/// inside.
struct FanGauge: View {
    let fan: FanState
    /// The speed shown, smoothed (`FanSpeeds`).
    let rpm: Double
    let target: Double?
    let simulated: Bool

    var body: some View {
        VStack(spacing: 6) {
            ZStack {
                GaugeRing(value: fraction(rpm), target: target.map(fraction))
                VStack(spacing: 0) {
                    LiveCounter(value: rpm, size: 19)
                        .frame(width: 64)
                    Text(L("об/мин"))
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(Palette.secondary)
                }
            }
            .frame(width: GaugeRing.size, height: GaugeRing.size)
            Text(Names.fan(fan.index))
                .font(.system(size: 12, weight: .semibold))
            LiveText(caption, size: 10.5, color: Palette.secondary, alignment: .center)
        }
        .frame(maxWidth: .infinity)
        .help(target == nil && fan.forced
              ? L("Пока второй вентилятор на ручных оборотах, macOS не управляет и этим. Breeze держит его не ниже оборотов, что были до переключения")
              : L("Диапазон %@–%@", "\(Int(fan.minimum))", Names.rpm(fan.maximum)))
    }

    private func fraction(_ rpm: Double) -> Double {
        min(max(rpm / max(fan.maximum, 1), 0), 1)
    }

    private var caption: String {
        // Forced although Breeze left it to the system: the helper holds it while the other fan is forced, because on
        // Apple silicon the system lets go of both at once (Guard.holdSystemFans).
        guard let target else { return fan.forced ? L("Удерживается") : L("Система") }
        return simulated ? L("Цель %@ · симуляция", "\(Int(target))") : L("Цель %@", "\(Int(target))")
    }
}

/// The fans with their speeds ten times a second: only this redraws at that pace, not the whole panel.
struct LiveFanGauges: View {
    @ObservedObject var controller: FanController
    @ObservedObject var speeds: FanSpeeds

    var body: some View {
        HStack(spacing: 0) {
            ForEach(controller.fans, id: \.index) { fan in
                FanGauge(fan: fan, rpm: speeds.rpm(fan.index, or: fan.rpm), target: controller.target(fan.index),
                         simulated: controller.status != .controlling)
            }
        }
    }
}

/// The presets as pills: one click switches. The built-in ones always, the user's in a menu after them.
struct PresetPills: View {
    @ObservedObject var controller: FanController
    @Namespace private var pills
    /// The pill the highlight rests on: stays there while it fades, when a preset of the user's is chosen.
    @State private var resting = Preset.systemID

    var body: some View {
        let builtIn = controller.presets.filter(\.builtIn)
        let custom = controller.presets.filter { !$0.builtIn }
        let active = controller.output?.presetID ?? controller.settings.presetID
        VStack(spacing: 6) {
            HStack(spacing: 2) {
                ForEach(Array(builtIn.enumerated()), id: \.element.id) { i, preset in
                    pill(preset.title, selected: preset.id == controller.settings.presetID, active: preset.id == active) {
                        controller.settings.presetID = preset.id
                        SoundEffects.play(.mark)
                    }
                    .matchedGeometryEffect(id: preset.id, in: pills)
                    .help(L("Клавиша %@", "\(i + 1)"))
                }
            }
            // One highlight that slides from pill to pill: the brand color under the chosen preset, a quiet one under
            // the preset a rule has put in its place.
            .background {
                highlight(active, among: builtIn, fill: Palette.controlHover)
                highlight(controller.settings.presetID, among: builtIn, fill: Brand.color, shadow: true)
            }
            .animation(Motion.state, value: [controller.settings.presetID, active])
            .onChange(of: controller.settings.presetID, initial: true) { _, id in
                if builtIn.contains(where: { $0.id == id }) { resting = id }
            }
            .padding(3)
            .background(Capsule().fill(Palette.control))
            if !custom.isEmpty {
                let chosen = custom.first { $0.id == controller.settings.presetID }
                HStack(spacing: 8) {
                    Text(L("Свои"))
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Palette.secondary)
                    Spacer(minLength: 4)
                    customCapsule(chosen: chosen, custom: custom)
                }
                .padding(.horizontal, 4)
            }
        }
    }

    private func highlight(_ id: String, among builtIn: [Preset], fill: Color, shadow: Bool = false) -> some View {
        let shown = builtIn.contains { $0.id == id }
        return Capsule()
            .fill(fill)
            .shadow(color: shadow ? Palette.shadowNear : .clear, radius: 1.5, y: 0.5)
            .matchedGeometryEffect(id: shown ? id : resting, in: pills, isSource: false)
            .opacity(shown ? 1 : 0)
    }

    private func customCapsule(chosen: Preset?, custom: [Preset]) -> some View {
        MenuCapsule(title: chosen?.title ?? L("Выбрать"), help: L("Свои пресеты")) {
            let menu = NSMenu()
            for preset in custom {
                menu.addItem(ClosureMenuItem(preset.title, checked: preset.id == controller.settings.presetID) {
                    FanController.shared.settings.presetID = preset.id
                    SoundEffects.play(.mark)
                })
            }
            return menu
        }
        .overlay(Capsule().strokeBorder(Brand.color, lineWidth: 1.5).opacity(chosen == nil ? 0 : 1).allowsHitTesting(false))
        .animation(Motion.state, value: chosen == nil)
    }

    private func pill(_ title: String, selected: Bool, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11.5, weight: .semibold))
                .lineLimit(1)
                .fixedSize()
                .foregroundStyle(selected ? Brand.ink : (active ? Palette.text : Palette.secondary))
                .padding(.horizontal, 7)
                .frame(maxWidth: .infinity, minHeight: 26)
                .contentShape(Capsule())
        }
        .buttonStyle(PressStyle())
    }
}

/// What Breeze does with the fans: only shows (the simulation) or controls them.
struct StatusBadge: View {
    @ObservedObject var controller: FanController

    var body: some View {
        let (text, help, strong) = describe()
        let emergency = controller.output?.emergency == true
        Text(text)
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(emergency ? .white : (strong ? Brand.ink : Palette.text))
            .padding(.horizontal, 8)
            .frame(height: 18)
            .background(Capsule().fill(emergency ? Warning.color : (strong ? Brand.color : Palette.control)))
            .fadesText(text)
            .help(help)
    }

    private func describe() -> (String, String, Bool) {
        if controller.output?.emergency == true {
            return (L("Авария"), L("Аварийный порог: оба вентилятора на максимуме"), true)
        }
        switch controller.status {
        case .noSMC:
            return (L("Нет доступа"), L("Breeze не может прочитать SMC этого Mac"), false)
        case .simulation:
            return (L("Симуляция"), L("Breeze считает обороты, но не пишет их: вентиляторами управляет система. Включить управление можно в настройках"), false)
        case .controlling:
            return (L("Управление"), L("Breeze управляет вентиляторами через помощника"), true)
        }
    }
}

/// A note under the preset when a rule chose another one, and the warnings.
struct PanelNotes: View {
    @ObservedObject var controller: FanController

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            if let output = controller.output, let ruleID = output.ruleID,
               let rule = controller.settings.rules.first(where: { $0.id == ruleID }) {
                note(L("Сейчас «%@»: %@", controller.preset(output.presetID)?.title ?? "—",
                       Names.condition(rule.condition).lowercasedFirst))
                    .transition(.row)
            }
            if let first = controller.warnings.first {
                let more = controller.warnings.count > 1 ? L(" и еще %@", "\(controller.warnings.count - 1)") : ""
                note(L("Горячо: %@ %@", Names.sensor(first.id), Names.temperature(controller.monitor.histories[first.id]?.current ?? 0)) + more,
                     strong: true)
                    .transition(.row)
            }
        }
        .padding(.horizontal, 4)
    }

    private func note(_ text: String, strong: Bool = false) -> some View {
        HStack(spacing: 5) {
            if strong { Circle().fill(Warning.color).frame(width: 5, height: 5) }
            Text(text)
                .font(.system(size: 11, weight: strong ? .semibold : .regular))
                .foregroundStyle(strong ? Warning.color : Palette.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .fadesText(text)
        }
    }
}

/// One part of the computer in a line: its name, a sparkline of its hottest sensor and that temperature.
struct PartLine: View {
    let part: Part
    let history: SensorHistory?
    let warning: Bool

    var body: some View {
        HStack(spacing: 10) {
            Text(part.shortTitle)
                .font(.system(size: 12))
                .foregroundStyle(warning ? Warning.color : Palette.secondary)
                .lineLimit(1)
                .frame(width: 104, alignment: .leading)
            Sparkline(history: history, lineWidth: 1.2, color: Palette.text.opacity(0.5))
                .frame(height: 12)
            LiveText(history.map { Names.temperature($0.current) } ?? "—", size: 12.5, weight: warning ? .bold : .medium,
                     color: warning ? Warning.color : Palette.text, alignment: .trailing)
                .frame(width: 34)
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 27)
        .help(part.note)
    }
}

extension FanController {
    func target(_ index: Int) -> Double? {
        guard let targets = output?.targets, index < targets.count, index < fans.count,
              case .rpm(let rpm) = targets[index] else { return nil }
        return fans[index].clamp(Double(rpm))
    }

    func isWarning(_ part: Part) -> Bool {
        warnings.contains { $0.part == part }
    }

    /// The parts shown in the panel: the ones a person cares about first.
    var panelParts: [Part] {
        [.cpuPerformance, .cpuEfficiency, .gpu, .soc, .storage, .battery, .charging, .wireless, .surface]
            .filter { monitor.parts[$0] != nil }
    }
}

// MARK: - The panel

/// Three designs were drawn (big numbers with fan rings, a grid of part cards, one large number); the first won: the
/// main temperatures read at a glance, the fans as instruments, every part in one quiet list. The pictures are in
/// promo/ (not in git).
struct MainView: View {
    @ObservedObject private var controller = FanController.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("Breeze")
                    .font(.system(size: 13, weight: .semibold))
                Spacer(minLength: 6)
                StatusBadge(controller: controller)
            }
            .padding(.horizontal, 4)
            instruments
            HStack(spacing: 6) {
                Button { SensorsWindow.show() } label: { Text(L("Датчики")) + Text(verbatim: "  ⌘1").foregroundColor(Palette.secondary) }
                    .appButton(.secondary)
                    .controlSize(.small)
                    .help(L("Все датчики этого Mac"))
                Button { EditorWindow.show() } label: { Text(L("Пресеты")) + Text(verbatim: "  ⌘2").foregroundColor(Palette.secondary) }
                    .appButton(.secondary)
                    .controlSize(.small)
                    .help(L("Пресеты и условия"))
                Spacer(minLength: 0)
                BarButton(symbol: "chart.xyaxis.line", help: L("Аналитика  ⌘3")) { AnalyticsWindow.show() }
                BarButton(symbol: "gearshape", help: L("Настройки  ⌘,")) { SettingsWindow.show() }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(Motion.layout, value: rows)
    }

    /// What decides which rows the panel has: when it changes, everything below makes room.
    private var rows: [String] {
        [controller.output?.ruleID ?? "", controller.warnings.isEmpty ? "" : "hot",
         controller.presets.contains { !$0.builtIn } ? "own" : ""]
            + controller.panelParts.map { $0.rawValue + (controller.isWarning($0) ? "!" : "") }
    }

    private func group(_ id: String) -> SensorHistory? {
        controller.monitor.groups[id]
    }

    // MARK: 1. Instruments

    @ViewBuilder private var instruments: some View {
        HStack(alignment: .top, spacing: 12) {
            BigTemperature(title: "CPU", history: group(Sensor.cpu), warning: controller.isWarning(.cpuPerformance))
            BigTemperature(title: "GPU", history: group(Sensor.gpu), warning: controller.isWarning(.gpu))
            BigTemperature(title: "SSD", history: group(Sensor.ssd), warning: controller.isWarning(.storage))
        }
        .padding(12)
        .panelCard()

        LiveFanGauges(controller: controller, speeds: controller.speeds)
        .padding(.vertical, 12)
        .panelCard()

        PresetPills(controller: controller)
        if controller.output?.ruleID != nil || !controller.warnings.isEmpty {
            PanelNotes(controller: controller)
                .transition(.row)
        }

        VStack(spacing: 0) {
            ForEach(controller.panelParts, id: \.self) { part in
                PartLine(part: part, history: controller.monitor.parts[part], warning: controller.isWarning(part))
                    .transition(.opacity)
            }
        }
        .padding(.vertical, 5)
        .panelCard()
    }
}
