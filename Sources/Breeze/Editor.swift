import AppKit
import BreezeCore
import BreezeHelperCore
import SwiftUI
import UniformTypeIdentifiers

/// «Пресеты и условия»: the presets in the sidebar, the settings of each fan of the chosen one, and the rules that
/// switch them on a page of their own. Every change is saved and takes effect on the next step of the controller.
@MainActor
enum EditorWindow {
    private static var window: NSWindow?
    private static var keys: KeyRouter?

    static func show() {
        if window == nil {
            let window = makeWindow()
            window.center()
            keys = KeyRouter(window: window) { EditorState.shared.handle($0) }
            self.window = window
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }

    static func makeWindow() -> NSWindow {
        BreezeWindow.make(title: L("Пресеты и условия"), root: EditorView(), size: NSSize(width: 820, height: 720),
                          minSize: NSSize(width: 760, height: 480))
    }
}

/// The page of the sidebar: a preset or the rules.
@MainActor
final class EditorState: ObservableObject {
    static let shared = EditorState()

    enum Page: Hashable {
        case preset(String)
        case rules
    }

    @Published var page = Page.preset(FanController.shared.settings.presetID)

    var pages: [Page] {
        FanController.shared.presets.map { Page.preset($0.id) } + [.rules]
    }

    /// The preset of the page, or the main one on the rules page.
    var presetID: String {
        if case .preset(let id) = page, FanController.shared.preset(id) != nil { return id }
        return FanController.shared.settings.presetID
    }

    /// ↑ and ↓ walk the sidebar, Delete removes the user's preset, Return makes the preset the main one.
    func handle(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .option, .control])
        switch (event.keyCode, modifiers) {
        case (126, []), (125, []):
            let pages = pages
            let i = pages.firstIndex(of: page) ?? 0
            page = pages[event.keyCode == 126 ? max(i - 1, 0) : min(i + 1, pages.count - 1)]
            return true
        case (51, .command), (117, []):
            return delete()
        case (36, []):
            guard case .preset(let id) = page else { return false }
            FanController.shared.settings.presetID = id
            SoundEffects.play(.mark)
            return true
        default:
            return false
        }
    }

    /// A copy of the preset on the page (or of «Щадящий» on the rules page), chosen at once.
    func duplicate() {
        let controller = FanController.shared
        guard let source = controller.preset(presetID) ?? controller.preset(Preset.gentleID) else { return }
        let copy = Preset(name: L("%@, копия", source.title), fans: source.fans)
        controller.settings.customPresets.append(copy)
        page = .preset(copy.id)
        SoundEffects.play(.mark)
    }

    /// A new preset by temperature, from «Щадящий».
    func create() {
        let controller = FanController.shared
        let source = controller.preset(Preset.gentleID)
        let preset = Preset(name: L("Новый пресет"), fans: source?.fans ?? [.system])
        controller.settings.customPresets.append(preset)
        page = .preset(preset.id)
        SoundEffects.play(.mark)
    }

    @discardableResult
    func delete() -> Bool {
        let controller = FanController.shared
        guard case .preset(let id) = page, let index = controller.settings.customPresets.firstIndex(where: { $0.id == id })
        else { return false }
        var settings = controller.settings
        settings.customPresets.remove(at: index)
        if settings.presetID == id { settings.presetID = Preset.systemID }
        settings.rules.removeAll { $0.presetID == id }
        controller.settings = settings
        let custom = settings.customPresets
        page = .preset(custom.indices.contains(index) ? custom[index].id : (custom.last?.id ?? settings.presetID))
        SoundEffects.play(.delete)
        return true
    }
}

struct EditorView: View {
    @ObservedObject private var controller = FanController.shared
    @ObservedObject private var state = EditorState.shared

    static let keys = [
        KeyLine(keys: "↑ ↓", action: L("Пресеты и условия по очереди")),
        KeyLine(keys: "⌘N", action: L("Новый пресет")),
        KeyLine(keys: "⌘D", action: L("Копия пресета")),
        KeyLine(keys: "⌘⌫", action: L("Удалить свой пресет")),
        KeyLine(keys: "Return", action: L("Сделать пресет основным")),
        KeyLine(keys: "⌘W", action: L("Закрыть окно")),
    ]

    var body: some View {
        SidebarLayout {
            sidebar
        } bar: {
            bar
        } content: {
            content
        }
        .background {
            Button("") { state.create() }.keyboardShortcut("n", modifiers: .command).hidden()
            Button("") { state.duplicate() }.keyboardShortcut("d", modifiers: .command).hidden()
        }
        .frame(minWidth: 760, minHeight: 480)
    }

    // MARK: Sidebar

    private var sidebar: some View {
        let builtIn = controller.presets.filter(\.builtIn)
        let custom = controller.presets.filter { !$0.builtIn }
        return VStack(spacing: 0) {
            ScrollView {
                SidebarList(selected: state.page) {
                    SidebarHeader(L("Пресеты"))
                    ForEach(builtIn) { item($0) }
                    if !custom.isEmpty {
                        SidebarHeader(L("Свои")).transition(.opacity)
                        ForEach(custom) { item($0).transition(.row) }
                    }
                    SidebarHeader(L("Автоматика"))
                    SidebarItem(page: EditorState.Page.rules, symbol: "arrow.triangle.branch", title: L("Условия"), selected: state.page == .rules,
                                action: { state.page = .rules }) {
                        if controller.settings.rulesEnabled, !controller.settings.rules.isEmpty {
                            Text(verbatim: "\(controller.settings.rules.filter(\.enabled).count)")
                                .font(.system(size: 11.5).monospacedDigit())
                                .foregroundStyle(Palette.secondary)
                                .fadesText(controller.settings.rules.filter(\.enabled).count)
                                .transition(.opacity)
                        }
                    }
                }
                .padding(.bottom, 12)
                .animation(Motion.layout, value: custom.map(\.id))
            }
            .scrollIndicators(.never)
            Button { state.create() } label: {
                HStack(spacing: 6) {
                    Image(systemName: "plus").font(.system(size: 11, weight: .semibold))
                    Text(L("Новый пресет")).font(.system(size: 12.5))
                    Spacer(minLength: 4)
                    KeyHint("⌘N")
                }
                .foregroundStyle(Palette.secondary)
                .padding(.horizontal, 18)
                .frame(height: 40)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressStyle())
        }
    }

    private func item(_ preset: Preset) -> some View {
        let active = (controller.output?.presetID ?? controller.settings.presetID) == preset.id
        return SidebarItem(page: EditorState.Page.preset(preset.id), symbol: Self.symbol(preset), title: preset.title, selected: state.page == .preset(preset.id),
                           action: { state.page = .preset(preset.id) }) {
            HStack(spacing: 8) {
                if controller.settings.presetID == preset.id {
                    Text(L("основной"))
                        .font(.system(size: 10.5))
                        .foregroundStyle(Palette.secondary)
                        .transition(.opacity)
                }
                if active {
                    Circle().fill(Brand.color).frame(width: 6, height: 6).help(L("Действует сейчас")).transition(.pop)
                }
            }
            .animation(Motion.state, value: [active, controller.settings.presetID == preset.id])
        }
    }

    static func symbol(_ preset: Preset) -> String {
        switch preset.id {
        case Preset.systemID: return "gearshape"
        case Preset.quietID: return "moon"
        case Preset.gentleID: return "leaf"
        case Preset.fullID: return "wind"
        default: return "slider.horizontal.3"
        }
    }

    // MARK: Top bar

    private var bar: some View {
        HStack(spacing: 8) { tools }
            .animation(Motion.state, value: state.page)
    }

    @ViewBuilder private var tools: some View {
        switch state.page {
        case .rules:
            BarTitle(title: L("Условия"), detail: L("сверху вниз, срабатывает первое"))
                .transition(.page)
            Spacer(minLength: 8)
        case .preset:
            let preset = controller.preset(state.presetID)
            if let id = customID {
                // By the preset, not by its place: the field is still there for a moment after the preset is deleted.
                TextField(L("Название"), text: Binding(get: { controller.settings.customPresets.first { $0.id == id }?.name ?? "" }, set: { name in
                    guard let index = controller.settings.customPresets.firstIndex(where: { $0.id == id }) else { return }
                    controller.settings.customPresets[index].name = name
                }))
                    .textFieldStyle(.plain)
                    .font(.system(size: 15, weight: .semibold))
                    .frame(maxWidth: 260)
                    .help(L("Название пресета"))
                    .id(id)
                    .transition(.page)
            } else {
                BarTitle(title: preset?.title ?? "—", detail: L("встроенный"))
                    .transition(.page)
            }
            Spacer(minLength: 8)
            mainSwitch.transition(.opacity)
            Button { state.duplicate() } label: { Text(L("Копия")) + Text(verbatim: "  ⌘D").foregroundColor(Palette.secondary) }
                .appButton(.secondary).controlSize(.small).fixedSize()
                .help(L("Сделать копию пресета"))
                .transition(.opacity)
            if customID != nil {
                BarButton(symbol: "trash", help: L("Удалить пресет  ⌘⌫")) { state.delete() }
                    .transition(.pop)
            }
        }
        KeysButton(title: L("Клавиши окна «Пресеты и условия»"), lines: Self.keys)
    }

    private var mainSwitch: some View {
        let main = controller.settings.presetID == state.presetID
        return HStack(spacing: 8) {
            Text(L("Основной"))
                .font(.system(size: 12.5))
                .foregroundStyle(Palette.secondary)
            Switch(isOn: Binding(get: { main }, set: { if $0 { controller.settings.presetID = state.presetID } }))
        }
        .help(L("Основной пресет действует, когда ни одно условие не подошло. Return делает основным пресет на экране"))
    }

    // MARK: Content

    private var content: some View {
        ZStack(alignment: .top) { page }
            .animation(Motion.layout, value: state.page)
    }

    @ViewBuilder private var page: some View {
        switch state.page {
        case .rules:
            ScrollView {
                VStack(alignment: .leading, spacing: Metrics.gap) {
                    RulesSection(controller: controller)
                }
                .padding(.horizontal, 20)
                .padding(.top, 4)
                .padding(.bottom, 20)
            }
            .transition(.page)
        case .preset:
            if let preset = controller.preset(state.presetID) {
                ScrollView {
                    VStack(alignment: .leading, spacing: Metrics.gap) {
                        if preset.builtIn {
                            HStack(spacing: 8) {
                                Image(systemName: "lock")
                                    .font(.system(size: 11, weight: .medium))
                                Text(L("Встроенный пресет не меняется. Сделайте копию и правьте ее"))
                                    .font(.system(size: 12))
                            }
                            .foregroundStyle(Palette.secondary)
                            .padding(.horizontal, 4)
                            .padding(.bottom, 4)
                        }
                        ForEach(0 ..< max(controller.fans.count, 2), id: \.self) { index in
                            FanEditor(index: index, setting: binding(preset, fan: index), editable: !preset.builtIn,
                                      fan: index < controller.fans.count ? controller.fans[index] : nil,
                                      sensors: controller.sensors, catalogKeys: controller.catalog?.keys ?? [],
                                      temperatures: controller.temperatures)
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 4)
                    .padding(.bottom, 20)
                    // The rows of the mode and the cards under them.
                    .animation(Motion.layout, value: preset.fans.map(\.mode))
                }
                .id(preset.id)
                .transition(.page)
            } else {
                EmptyState(symbol: "slider.horizontal.3", title: L("Пресет удален"), detail: L("Выберите другой слева"))
            }
        }
    }

    private var customID: String? {
        guard case .preset(let id) = state.page, controller.settings.customPresets.contains(where: { $0.id == id }) else { return nil }
        return id
    }

    private func binding(_ preset: Preset, fan index: Int) -> Binding<FanSetting> {
        Binding(get: { (controller.preset(preset.id) ?? preset).fan(index) }, set: { value in
            guard let p = controller.settings.customPresets.firstIndex(where: { $0.id == preset.id }) else { return }
            var fans = controller.settings.customPresets[p].fans
            while fans.count <= index { fans.append(fans.last ?? .system) }
            fans[index] = value
            controller.settings.customPresets[p].fans = fans
        })
    }
}

// MARK: - One fan of a preset

private struct FanEditor: View {
    let index: Int
    @Binding var setting: FanSetting
    let editable: Bool
    let fan: FanState?
    let sensors: [String]
    let catalogKeys: [String]
    let temperatures: [String: Double]

    private var low: Double { fan?.minimum ?? 2317 }
    private var high: Double { fan?.maximum ?? 7826 }

    var body: some View {
        SectionTitle(Names.fanLong(index))
        VStack(spacing: 0) {
            Row(title: L("Режим"), help: L("Система: как без Breeze. Постоянные обороты: одна скорость всегда. По датчику: скорость растет с температурой выбранного датчика")) {
                MenuCapsule(title: Names.mode(setting.mode), help: L("Режим"), makeMenu: modeMenu)
            }
            VStack(spacing: 0) { rows }
        }
        // The rows appear from under the edge of the card as it grows.
        .clipShape(RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous))
        .disabled(!editable)
        .card()
    }

    @ViewBuilder private var rows: some View {
        switch setting.mode {
        case .system:
            EmptyView()
        case .fixed:
            VStack(spacing: 0) {
                Separator()
                SliderRow(title: L("Обороты"), value: rpmBinding(\.rpm), range: low ... high, step: 50,
                          text: Names.rpm(Double(setting.rpm)))
            }
            .transition(.opacity)
        case .sensor:
            VStack(spacing: 0) {
                Separator()
                Row(title: L("Датчик")) {
                    MenuCapsule(title: Names.sensor(setting.sensor), help: L("Датчик"), makeMenu: sensorMenu)
                }
                Separator()
                SliderRow(title: L("Начинать разгон с"), value: Binding(get: { setting.startTemperature }, set: { value in
                    setting.startTemperature = value
                    if setting.fullTemperature < value + 5 { setting.fullTemperature = min(value + 5, 110) }
                }), range: 30 ... 100, step: 1, text: Names.temperature(setting.startTemperature))
                Separator()
                SliderRow(title: L("Полные обороты с"), value: Binding(get: { setting.fullTemperature }, set: { value in
                    setting.fullTemperature = value
                    if setting.startTemperature > value - 5 { setting.startTemperature = max(value - 5, 30) }
                }), range: 35 ... 110, step: 1, text: Names.temperature(setting.fullTemperature))
                Separator()
                SliderRow(title: L("Минимум"), value: rpmBinding(\.minimumRPM), range: low ... high, step: 50,
                          text: Names.rpm(Double(setting.minimumRPM)))
                Separator()
                SliderRow(title: L("Максимум"), value: rpmBinding(\.maximumRPM), range: low ... high, step: 50,
                          text: Names.rpm(Double(setting.maximumRPM)))
                Separator()
                CurveView(setting: $setting, editable: editable, temperature: temperatures[setting.sensor], low: low, high: high)
                    .frame(height: 150)
                    .padding(12)
            }
            .transition(.opacity)
        }
    }

    private func rpmBinding(_ path: WritableKeyPath<FanSetting, Int>) -> Binding<Double> {
        Binding(get: { Double(setting[keyPath: path]) }, set: { setting[keyPath: path] = Int($0.rounded()) })
    }

    private func modeMenu() -> NSMenu {
        let menu = NSMenu()
        for mode in FanSetting.Mode.allCases {
            menu.addItem(ClosureMenuItem(Names.mode(mode), checked: mode == setting.mode) { setting.mode = mode })
        }
        return menu
    }

    private func sensorMenu() -> NSMenu {
        sensorChoice(selected: setting.sensor) { setting.sensor = $0 }
    }
}

/// A menu of sensors: the groups with their temperature now, then every single sensor in submenus by part.
@MainActor
func sensorChoice(selected: String, choose: @escaping (String) -> Void) -> NSMenu {
    let controller = FanController.shared
    let temperatures = controller.temperatures
    let menu = NSMenu()
    for id in controller.sensors {
        let now = temperatures[id].map { "  " + Names.temperature($0) } ?? ""
        menu.addItem(ClosureMenuItem(Names.sensor(id) + now, checked: id == selected) { choose(id) })
    }
    let monitor = controller.monitor
    guard !monitor.presentParts.isEmpty else { return menu }
    menu.addItem(.separator())
    for part in monitor.presentParts {
        let item = NSMenuItem(title: part.title, action: nil, keyEquivalent: "")
        let submenu = NSMenu()
        for info in monitor.sensors(in: part).sorted(by: { $0.title.localizedStandardCompare($1.title) == .orderedAscending }) {
            let now = monitor.histories[info.id].map { "  " + Names.temperature($0.current) } ?? ""
            let name = info.title == info.code ? info.code : "\(info.title)  \(info.code)"
            submenu.addItem(ClosureMenuItem(name + now, checked: info.id == selected) { choose(info.id) })
        }
        item.submenu = submenu
        if monitor.sensors(in: part).contains(where: { $0.id == selected }) { item.state = .mixed }
        menu.addItem(item)
    }
    return menu
}

/// A name, a slider and the value.
private struct SliderRow: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    let text: String
    /// Where the finger holds the knob: the knob stays under it, while the value goes by steps.
    @State private var held: Double?
    @State private var editing = false

    var body: some View {
        HStack(spacing: 10) {
            Text(title)
                .font(.system(size: 12.5, weight: .medium))
                .frame(width: 150, alignment: .leading)
            // No `step:`: macOS would draw a tick for every step. The value is rounded to the step instead.
            GlidingSlider(position: held ?? min(max(value, range.lowerBound), range.upperBound), range: range) { new in
                if editing { held = new }
                let stepped = (new / step).rounded() * step
                if stepped != value { value = stepped }
            } holds: { now in
                editing = now
                // Let go: the knob settles on the step.
                if !now { withAnimation(Motion.state) { held = nil } }
            }
            .animation(held == nil ? Motion.state : nil, value: value)
            LiveText(text, size: 12, weight: .medium, alignment: .trailing)
                .frame(width: 92)
        }
        .padding(.horizontal, 12)
        .frame(minHeight: Metrics.rowHeight)
    }
}

/// A slider whose knob travels to a value it is given, instead of jumping there: AppKit's own does not animate, so it
/// is given every position on the way.
private struct GlidingSlider: View, Animatable {
    var position: Double
    let range: ClosedRange<Double>
    let moved: (Double) -> Void
    let holds: (Bool) -> Void

    nonisolated var animatableData: Double {
        get { position }
        set { position = newValue }
    }

    var body: some View {
        Slider(value: Binding(get: { position }, set: moved), in: range) { holds($0) }
        .controlSize(.small)
    }
}

/// The curve of a sensor preset: speed by temperature, from 30 to 110 °C, with the temperature now as a dot. Its two
/// handles can be dragged: the left one is where the fan starts speeding up and its minimum, the right one where it
/// reaches full speed and its maximum.
private struct CurveView: View {
    @Binding var setting: FanSetting
    let editable: Bool
    let temperature: Double?
    let low: Double
    let high: Double
    @State private var dragging: Handle?

    private enum Handle { case start, full }
    private var scale: CurveScale { CurveScale(low: low, high: high) }

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            ZStack {
                CurveDrawing(setting: setting, low: low, high: high)
                if let temperature {
                    let t = min(max(temperature, CurveScale.range.lowerBound), CurveScale.range.upperBound)
                    CurveDot(point: point(t, setting.curve(at: temperature), size), text: Names.temperature(temperature), setting: setting)
                }
                if editable {
                    handle(at: point(setting.startTemperature, Double(setting.minimumRPM), size), active: dragging == .start)
                    handle(at: point(setting.fullTemperature, Double(setting.maximumRPM), size), active: dragging == .full)
                }
            }
            // The points go by degrees and by 50 rpm; the curve and the points flow from step to step.
            .animation(Motion.follow, value: setting)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                guard editable else { return }
                if dragging == nil {
                    let start = point(setting.startTemperature, Double(setting.minimumRPM), size)
                    let full = point(setting.fullTemperature, Double(setting.maximumRPM), size)
                    dragging = distance(drag.startLocation, start) <= distance(drag.startLocation, full) ? .start : .full
                }
                move(to: drag.location, size)
            }.onEnded { _ in dragging = nil })
        }
        .help(editable ? L("Тяните точки: левая задает начало разгона и минимум, правая полные обороты и максимум. Точка на кривой: температура сейчас")
                       : L("Обороты по температуре датчика. Точка: температура сейчас"))
    }

    private func point(_ t: Double, _ rpm: Double, _ size: CGSize) -> CGPoint {
        scale.point(t, rpm, size)
    }

    private func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
        hypot(a.x - b.x, a.y - b.y)
    }

    private func move(to location: CGPoint, _ size: CGSize) {
        let span = CurveScale.range.upperBound - CurveScale.range.lowerBound
        let t = (CurveScale.range.lowerBound + Double(location.x / max(size.width, 1)) * span).rounded()
        let top: CGFloat = 8, bottom: CGFloat = 18
        let fraction = 1 - Double((location.y - top) / max(size.height - top - bottom, 1))
        let rpm = Int((min(max(fraction * high, low), high) / 50).rounded() * 50)
        switch dragging {
        case .start:
            setting.startTemperature = min(max(t, CurveScale.range.lowerBound), setting.fullTemperature - 5)
            setting.minimumRPM = min(rpm, setting.maximumRPM)
        case .full:
            setting.fullTemperature = max(min(t, CurveScale.range.upperBound), setting.startTemperature + 5)
            setting.maximumRPM = max(rpm, setting.minimumRPM)
        case nil:
            break
        }
    }

    private func handle(at point: CGPoint, active: Bool) -> some View {
        Circle()
            .fill(Brand.color)
            .frame(width: active ? 16 : 12, height: active ? 16 : 12)
            .overlay(Circle().strokeBorder(Brand.ink, lineWidth: 2))
            .shadow(color: Palette.shadowNear, radius: 1.5, y: 0.5)
            .position(point)
            .animation(Motion.state, value: active)
    }
}

/// Where a temperature and a speed are on the drawing.
private struct CurveScale {
    static let range = 30.0 ... 110.0
    let low: Double
    let high: Double

    func x(_ t: Double, _ size: CGSize) -> CGFloat {
        CGFloat((t - Self.range.lowerBound) / (Self.range.upperBound - Self.range.lowerBound)) * size.width
    }

    func y(_ rpm: Double, _ size: CGSize) -> CGFloat {
        let top: CGFloat = 8, bottom: CGFloat = 18
        return top + (size.height - top - bottom) * (1 - CGFloat(rpm / max(high, 1)))
    }

    func point(_ t: Double, _ rpm: Double, _ size: CGSize) -> CGPoint {
        CGPoint(x: x(t, size), y: y(min(max(rpm, low), high), size))
    }
}

/// The grid and the curve; its shape flows into a new one.
private struct CurveDrawing: View, Animatable {
    var setting: FanSetting
    let low: Double
    let high: Double

    nonisolated var animatableData: AnimatablePair<AnimatablePair<Double, Double>, AnimatablePair<Double, Double>> {
        get {
            .init(.init(setting.startTemperature, setting.fullTemperature), .init(Double(setting.minimumRPM), Double(setting.maximumRPM)))
        }
        set {
            setting.startTemperature = newValue.first.first
            setting.fullTemperature = newValue.first.second
            setting.minimumRPM = Int(newValue.second.first.rounded())
            setting.maximumRPM = Int(newValue.second.second.rounded())
        }
    }

    var body: some View {
        Canvas { context, size in draw(context, size) }
    }

    private func draw(_ context: GraphicsContext, _ size: CGSize) {
        let scale = CurveScale(low: low, high: high)
        var grid = Path()
        for t in stride(from: 40.0, through: 100, by: 10) {
            grid.move(to: CGPoint(x: scale.x(t, size), y: 0))
            grid.addLine(to: CGPoint(x: scale.x(t, size), y: size.height - 14))
        }
        context.stroke(grid, with: .color(Palette.separator), lineWidth: 1)
        var curve = Path()
        var fill = Path()
        fill.move(to: CGPoint(x: 0, y: scale.y(0, size)))
        for step in 0 ... 160 {
            let t = CurveScale.range.lowerBound + Double(step) / 2
            let p = scale.point(t, setting.curve(at: t), size)
            if step == 0 { curve.move(to: p) } else { curve.addLine(to: p) }
            fill.addLine(to: p)
        }
        fill.addLine(to: CGPoint(x: size.width, y: scale.y(0, size)))
        fill.closeSubpath()
        context.fill(fill, with: .color(Palette.text.opacity(0.05)))
        context.stroke(curve, with: .color(Brand.color), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
        for t in [40.0, 60, 80, 100] {
            context.draw(Text("\(Int(t))°").font(.system(size: 9)).foregroundStyle(Palette.secondary),
                         at: CGPoint(x: scale.x(t, size), y: size.height - 6), anchor: .center)
        }
    }
}

/// The temperature now on the curve: a dot with its number, moved by Core Animation, since it moves every second.
private struct CurveDot: NSViewRepresentable {
    let point: CGPoint
    let text: String
    let setting: FanSetting

    func makeNSView(context: Context) -> DotView { DotView() }
    func updateNSView(_ view: DotView, context: Context) { view.show(self) }

    final class DotView: NSView {
        private let holder = NSView()
        private let dot = CALayer()
        private let label = LiveTextView()
        private var shown: CurveDot?

        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            holder.wantsLayer = true
            holder.frame = NSRect(x: 0, y: 0, width: 60, height: 40)
            addSubview(holder)
            dot.bounds = CGRect(x: 0, y: 0, width: 10, height: 10)
            dot.cornerRadius = 5
            holder.layer?.addSublayer(dot)
            holder.addSubview(label)
            color()
        }

        required init?(coder: NSCoder) { fatalError() }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            color()
        }

        private func color() {
            effectiveAppearance.performAsCurrentDrawingAppearance { dot.backgroundColor = NSColor(Palette.text).cgColor }
        }

        func show(_ new: CurveDot) {
            let old = shown
            shown = new
            label.show([.init(text: new.text, font: LiveText.font(10, .semibold), color: Palette.text)], alignment: .center)
            // The holder is a box round the dot: the dot in the middle of its lower part, the number above.
            let height = label.textSize.height
            label.frame = NSRect(x: 0, y: 40 - 10 - 7 - height, width: 60, height: height)
            dot.position = CGPoint(x: 30, y: holder.isFlipped ? 30 : 10)
            if !holder.isFlipped { label.frame.origin.y = 17 }
            guard old?.point != new.point else { return }
            holder.setFrameOrigin(NSPoint(x: new.point.x - 30, y: new.point.y - 30))
            guard let old, let layer = holder.layer, window?.isVisible == true else { return }
            // Additive, as `CALayer.glide`, but the view has set the position itself. Fast while the curve is dragged.
            for (key, from) in [("position.x", old.point.x - new.point.x), ("position.y", old.point.y - new.point.y)] where from != 0 {
                let move = CABasicAnimation(keyPath: key)
                move.fromValue = from
                move.toValue = 0
                move.isAdditive = true
                move.duration = old.setting == new.setting ? Motion.gauge : 0.16
                move.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                move.fillMode = .backwards
                layer.add(move, forKey: nil)
            }
        }
    }
}

// MARK: - Rules

private struct RulesSection: View {
    @ObservedObject var controller: FanController

    var body: some View {
        VStack(spacing: 0) {
            SwitchRow(title: L("Переключать пресеты по условиям"),
                      help: L("Условия проверяются сверху вниз каждые две секунды. Срабатывает первое подходящее, а если ни одно не подошло, действует пресет, выбранный вручную"),
                      isOn: Binding(get: { controller.settings.rulesEnabled }, set: { controller.settings.rulesEnabled = $0 }))
            ForEach(controller.settings.rules) { rule in
                VStack(spacing: 0) {
                    Separator()
                    RuleRow(controller: controller, rule: rule, active: controller.output?.ruleID == rule.id)
                }
                .transition(.row)
            }
            Separator()
            NoteRow(text: L("Если ни одно условие не подошло: «%@»", controller.preset(controller.settings.presetID)?.title ?? "—")) {
                MenuCapsule(title: L("Добавить"), help: L("Добавить условие"), makeMenu: addMenu)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous))
        .card()
        .animation(Motion.layout, value: controller.settings.rules.map(\.id))
        .padding(.bottom, 8)
    }

    private func addMenu() -> NSMenu {
        let menu = NSMenu()
        for kind in Condition.Kind.allCases {
            menu.addItem(ClosureMenuItem(Names.conditionKind(kind)) {
                let condition = RuleRow.defaultCondition(kind)
                FanController.shared.settings.rules.append(Rule(condition: condition, presetID: Preset.gentleID))
                SoundEffects.play(.mark)
            })
        }
        return menu
    }
}

struct RuleRow: View {
    @ObservedObject var controller: FanController
    let rule: Rule
    let active: Bool

    /// By the rule, not by its place: a row that is on its way out is still there for a moment.
    private func edit(_ change: (inout Rule) -> Void) {
        guard let index = controller.settings.rules.firstIndex(where: { $0.id == rule.id }) else { return }
        change(&controller.settings.rules[index])
    }

    var body: some View {
        HStack(spacing: 6) {
            Switch(isOn: Binding(get: { rule.enabled }, set: { on in edit { $0.enabled = on } }))
            MenuCapsule(title: Names.conditionKind(rule.condition.kind), help: L("Условие"), makeMenu: kindMenu)
            parameters.transition(.opacity)
            Image(systemName: "arrow.right")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Palette.secondary)
            MenuCapsule(title: controller.preset(rule.presetID)?.title ?? "—", help: L("Пресет"), makeMenu: presetMenu)
            Spacer(minLength: 4)
            if active {
                Circle().fill(Brand.color).frame(width: 6, height: 6).help(L("Сработало сейчас")).transition(.pop)
            }
            Button { move() } label: { Image(systemName: "arrow.up").font(.system(size: 10, weight: .semibold)) }
                .buttonStyle(PressStyle()).disabled(controller.settings.rules.first?.id == rule.id).help(L("Выше"))
            Button { remove() } label: { Image(systemName: "xmark").font(.system(size: 10, weight: .semibold)) }
                .buttonStyle(PressStyle()).help(L("Удалить условие"))
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 40)
        .animation(Motion.state, value: active)
        .animation(Motion.state, value: rule)
    }

    @ViewBuilder private var parameters: some View {
        switch rule.condition {
        case .temperatureAbove(let sensor, let celsius), .temperatureBelow(let sensor, let celsius):
            MenuCapsule(title: Names.sensorShort(sensor), help: L("Датчик")) {
                sensorChoice(selected: sensor) { set(sensor: $0, celsius: celsius) }
            }
            MenuCapsule(title: Names.temperature(celsius), help: L("Температура")) {
                numberMenu(Array(stride(from: 40.0, through: 105, by: 5)), current: celsius, format: Names.temperature) {
                    set(sensor: sensor, celsius: $0)
                }
            }
        case .batteryBelow(let percent):
            MenuCapsule(title: Names.percent(Double(percent)), help: L("Заряд")) {
                numberMenu([10, 20, 30, 40, 50, 60, 70, 80], current: Double(percent), format: Names.percent) {
                    percent in edit { $0.condition = .batteryBelow(percent: Int(percent)) }
                }
            }
        case .appRunning(_, let name):
            MenuCapsule(title: name, help: L("Приложение"), makeMenu: appMenu)
        case .onPower, .onBattery:
            EmptyView()
        }
    }

    private func set(sensor: String, celsius: Double) {
        if case .temperatureBelow = rule.condition {
            edit { $0.condition = .temperatureBelow(sensor: sensor, celsius: celsius) }
        } else {
            edit { $0.condition = .temperatureAbove(sensor: sensor, celsius: celsius) }
        }
    }

    static func defaultCondition(_ kind: Condition.Kind) -> Condition {
        switch kind {
        case .temperatureAbove: return .temperatureAbove(sensor: Sensor.cpu, celsius: 80)
        case .temperatureBelow: return .temperatureBelow(sensor: Sensor.cpu, celsius: 50)
        case .onPower: return .onPower
        case .onBattery: return .onBattery
        case .batteryBelow: return .batteryBelow(percent: 20)
        case .appRunning:
            let app = NSWorkspace.shared.frontmostApplication
            return .appRunning(bundleID: app?.bundleIdentifier ?? "com.apple.finder", name: app?.localizedName ?? "Finder")
        }
    }

    private func kindMenu() -> NSMenu {
        let menu = NSMenu()
        for kind in Condition.Kind.allCases {
            menu.addItem(ClosureMenuItem(Names.conditionKind(kind), checked: kind == rule.condition.kind) {
                guard kind != rule.condition.kind else { return }
                edit { $0.condition = Self.defaultCondition(kind) }
            })
        }
        return menu
    }

    private func presetMenu() -> NSMenu {
        let menu = NSMenu()
        for preset in controller.presets {
            menu.addItem(ClosureMenuItem(preset.title, checked: preset.id == rule.presetID) {
                edit { $0.presetID = preset.id }
            })
        }
        return menu
    }

    private func numberMenu(_ values: [Double], current: Double, format: (Double) -> String,
                            choose: @escaping (Double) -> Void) -> NSMenu {
        let menu = NSMenu()
        var values = values
        if !values.contains(current) { values = (values + [current]).sorted() }
        for value in values {
            menu.addItem(ClosureMenuItem(format(value), checked: value == current) { choose(value) })
        }
        return menu
    }

    /// The apps running now, and any other app from the Applications folder.
    private func appMenu() -> NSMenu {
        let menu = NSMenu()
        let apps = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.bundleIdentifier != nil }
            .sorted { ($0.localizedName ?? "") < ($1.localizedName ?? "") }
        for app in apps {
            let id = app.bundleIdentifier!, name = app.localizedName ?? id
            menu.addItem(ClosureMenuItem(name) {
                edit { $0.condition = .appRunning(bundleID: id, name: name) }
            })
        }
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem(L("Другое приложение…")) { pickApp() })
        return menu
    }

    private func pickApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        guard panel.runModal() == .OK, let url = panel.url, let bundle = Bundle(url: url),
              let id = bundle.bundleIdentifier else { return }
        let name = FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
        edit { $0.condition = .appRunning(bundleID: id, name: name) }
    }

    private func move() {
        guard let index = controller.settings.rules.firstIndex(where: { $0.id == rule.id }), index > 0 else { return }
        controller.settings.rules.swapAt(index, index - 1)
    }

    private func remove() {
        controller.settings.rules.removeAll { $0.id == rule.id }
        SoundEffects.play(.delete)
    }
}
