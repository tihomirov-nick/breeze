import AppKit
import BreezeCore
import BreezeHelperCore
import SwiftUI

/// «Датчики»: every temperature sensor of the Mac. The sidebar lists the parts of the computer with the hottest sensor
/// of each, the top bar searches by name or SMC code, the content shows each sensor with its temperature now, the
/// lowest and highest since Breeze started, the last three minutes and its warning threshold.
@MainActor
enum SensorsWindow {
    private static var window: NSWindow?
    private static var keys: KeyRouter?

    static func show() {
        if window == nil {
            let window = makeWindow()
            window.center()
            keys = KeyRouter(window: window) { SensorsState.shared.handle($0) }
            self.window = window
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }

    static func makeWindow() -> NSWindow {
        BreezeWindow.make(title: L("Датчики"), root: SensorsView(), size: NSSize(width: 900, height: 720),
                          minSize: NSSize(width: 820, height: 480))
    }
}

/// What the window shows: the page of the sidebar and the query.
@MainActor
final class SensorsState: ObservableObject {
    static let shared = SensorsState()

    enum Page: Hashable {
        case all
        case hot
        case part(Part)
    }

    @Published var page: Page = .all
    @Published var query = ""

    /// The pages in the order of the sidebar.
    var pages: [Page] {
        let controller = FanController.shared
        return [.all] + (controller.warnings.isEmpty && page != .hot ? [] : [.hot])
            + controller.monitor.presentParts.map(Page.part)
    }

    /// ↑ and ↓ walk the sidebar, Esc clears the search.
    func handle(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection([.command, .option, .control]).isEmpty else { return false }
        switch event.keyCode {
        case 126, 125:
            let pages = pages
            guard let i = pages.firstIndex(of: page) else { page = .all; return true }
            let next = event.keyCode == 126 ? max(i - 1, 0) : min(i + 1, pages.count - 1)
            page = pages[next]
            return true
        case 53:
            guard !query.isEmpty else { return false }
            query = ""
            return true
        default:
            return false
        }
    }
}

struct SensorsView: View {
    @ObservedObject private var controller = FanController.shared
    @ObservedObject private var state = SensorsState.shared
    @State private var expanded: Set<Part> = []
    @FocusState private var searching: Bool

    static let keys = [
        KeyLine(keys: "⌘F", action: L("Искать датчик по имени или коду")),
        KeyLine(keys: "↑ ↓", action: L("Части компьютера по очереди")),
        KeyLine(keys: "⌘0", action: L("Все датчики")),
        KeyLine(keys: "Esc", action: L("Очистить поиск")),
        KeyLine(keys: "⌘W", action: L("Закрыть окно")),
    ]

    var body: some View {
        SidebarLayout {
            sidebar
        } bar: {
            BarTitle(title: title, detail: detail)
            Spacer(minLength: 8)
            SearchField(text: $state.query, focus: $searching, found: state.query.isEmpty ? nil : matches.count)
            KeysButton(title: L("Клавиши окна «Датчики»"), lines: Self.keys)
        } content: {
            content
        }
        .background {
            Button("") { searching = true }.keyboardShortcut("f", modifiers: .command).hidden()
            Button("") { state.query = ""; state.page = .all }.keyboardShortcut("0", modifiers: .command).hidden()
        }
        .frame(minWidth: 820, minHeight: 480)
    }

    // MARK: Sidebar

    private var sidebar: some View {
        ScrollView {
            SidebarList(selected: state.query.isEmpty ? state.page : nil) {
                SidebarItem(page: SensorsState.Page.all, symbol: "thermometer.medium", title: L("Все датчики"), selected: state.page == .all && state.query.isEmpty,
                            action: { choose(.all) }) {
                    Text(verbatim: "\(controller.monitor.sensors.count)")
                        .font(.system(size: 11.5).monospacedDigit())
                        .foregroundStyle(Palette.secondary)
                }
                if !controller.warnings.isEmpty || state.page == .hot {
                    SidebarItem(page: SensorsState.Page.hot, symbol: "exclamationmark.triangle", title: L("Выше порога"), selected: state.page == .hot && state.query.isEmpty,
                                strong: true, action: { choose(.hot) }) {
                        Text(verbatim: "\(controller.warnings.count)")
                            .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                            .foregroundStyle(controller.warnings.isEmpty ? Palette.secondary : Warning.color)
                            .fadesText(controller.warnings.count)
                    }
                    .transition(.row)
                }
                SidebarHeader(L("Части компьютера"))
                ForEach(controller.monitor.presentParts, id: \.self) { part in
                    SidebarItem(page: SensorsState.Page.part(part), symbol: part.symbol, title: part.shortTitle, selected: state.page == .part(part) && state.query.isEmpty,
                                action: { choose(.part(part)) }) {
                        HStack(spacing: 5) {
                            if controller.isWarning(part) { Circle().fill(Warning.color).frame(width: 5, height: 5).transition(.pop) }
                            LiveText(controller.monitor.parts[part].map { Names.temperature($0.current) } ?? "—", size: 11.5,
                                     color: controller.isWarning(part) ? Warning.color : Palette.secondary, alignment: .trailing)
                                .frame(width: 30)
                        }
                        .animation(Motion.state, value: controller.isWarning(part))
                    }
                    .help(part.note)
                }
            }
            .padding(.bottom, 12)
            .animation(Motion.layout, value: controller.warnings.isEmpty && state.page != .hot)
        }
        .scrollIndicators(.never)
    }

    private func choose(_ page: SensorsState.Page) {
        state.query = ""
        searching = false
        state.page = page
    }

    // MARK: Top bar

    private var title: String {
        if !state.query.isEmpty { return L("Поиск") }
        switch state.page {
        case .all: return L("Все датчики")
        case .hot: return L("Выше порога")
        case .part(let part): return part.title
        }
    }

    private var detail: String? {
        if !state.query.isEmpty { return L("Найдено: %@", "\(matches.count)") }
        switch state.page {
        case .all: return L("%@ шт.", "\(controller.monitor.sensors.count)")
        case .hot: return nil
        case .part(let part): return L("%@ шт.", "\(controller.monitor.sensors(in: part).count)")
        }
    }

    // MARK: Content

    private var matches: [SensorInfo] {
        let query = state.query.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return [] }
        return controller.monitor.presentParts.flatMap { controller.monitor.sensors(in: $0) }.filter {
            $0.title.localizedCaseInsensitiveContains(query) || $0.code.localizedCaseInsensitiveContains(query)
                || $0.part.title.localizedCaseInsensitiveContains(query)
        }
    }

    /// What the content is of: another one of these is another page, and one fades into the other.
    private enum Shown: Hashable {
        case looking, found, nothing, calm
        case page(SensorsState.Page)
    }

    private var shown: Shown {
        if controller.monitor.presentParts.isEmpty { return .looking }
        if !state.query.isEmpty { return matches.isEmpty ? .nothing : .found }
        return state.page == .hot && controller.warnings.isEmpty ? .calm : .page(state.page)
    }

    private var content: some View {
        let shown = self.shown
        // A place of its own for the animation, so the numbers inside are not touched by it.
        return ZStack(alignment: .top) {
            page.id(shown).transition(.page)
        }
        .animation(Motion.layout, value: shown)
    }

    @ViewBuilder private var page: some View {
        if controller.monitor.presentParts.isEmpty {
            EmptyState(symbol: "thermometer.medium", title: L("Ищу датчики…"))
        } else if !state.query.isEmpty {
            let found = matches
            if found.isEmpty {
                EmptyState(symbol: "magnifyingglass", title: L("Ничего не нашлось"),
                           detail: L("Ищите по имени, части или коду SMC, например Tp01 или батарея"))
            } else {
                cards(Dictionary(grouping: found, by: \.part))
            }
        } else {
            switch state.page {
            case .all:
                scroll {
                    ForEach(controller.monitor.presentParts, id: \.self) { part in
                        PartCard(part: part, sensors: controller.monitor.sensors(in: part), controller: controller,
                                 fold: expanded.contains(part) ? nil : PartCard.folded) {
                            withAnimation(Motion.layout) {
                                if expanded.contains(part) { expanded.remove(part) } else { expanded.insert(part) }
                            }
                        }
                    }
                    footnote
                }
            case .hot:
                if controller.warnings.isEmpty {
                    EmptyState(symbol: "checkmark.circle", title: L("Все в норме"),
                               detail: L("Ни один датчик не выше своего порога. Порог меняется в списке датчиков"))
                } else {
                    cards(Dictionary(grouping: controller.warnings, by: \.part))
                }
            case .part(let part):
                scroll {
                    Text(part.note)
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 4)
                    PartCard(part: part, sensors: controller.monitor.sensors(in: part), controller: controller, fold: nil)
                }
            }
        }
    }

    private func cards(_ byPart: [Part: [SensorInfo]]) -> some View {
        scroll {
            ForEach(Part.allCases.filter { byPart[$0] != nil }, id: \.self) { part in
                PartCard(part: part, sensors: byPart[part] ?? [], controller: controller, fold: nil)
            }
        }
    }

    private func scroll<Inner: View>(@ViewBuilder _ inner: () -> Inner) -> some View {
        // Lazy: what is scrolled away is not built, and is not redrawn every second.
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) { inner() }
                .padding(.horizontal, 20)
                .padding(.top, 4)
                .padding(.bottom, 20)
        }
    }

    private var footnote: some View {
        Text(L("Мин и макс считаются с запуска Breeze, график за последние три минуты. Нейродвижок и память M4 Pro встроены в кристалл SoC и отдельных датчиков не имеют. Температуру внешних дисков macOS без их драйверов не отдает"))
            .font(.system(size: 11))
            .foregroundStyle(Palette.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 4)
    }
}

/// The color of a sensor above its threshold: the system orange, the only color besides black and white.
enum Warning {
    static let color = Color(light: 0xC93400, dark: 0xFF9F0A)
}

private struct PartCard: View {
    let part: Part
    let sensors: [SensorInfo]
    @ObservedObject var controller: FanController
    /// How many lines to show until opened; nil shows all.
    let fold: Int?
    var toggle: (() -> Void)?

    /// Parts with many sensors show the hottest ones until opened.
    static let folded = 6

    var body: some View {
        let shown = fold.map { Array(sensors.prefix($0)) } ?? sensors
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: part.symbol)
                    .font(.system(size: 15, weight: .regular))
                    .foregroundStyle(Palette.secondary)
                    .frame(width: 22)
                VStack(alignment: .leading, spacing: 2) {
                    Text(part.title).font(.system(size: 13, weight: .semibold))
                    Text(L("Датчиков: %@", "\(sensors.count)"))
                        .font(.system(size: 11)).foregroundStyle(Palette.secondary)
                }
                Spacer(minLength: 8)
                Sparkline(history: controller.monitor.parts[part], lineWidth: 1.5, color: Palette.text.opacity(0.7))
                    .frame(width: 140, height: 24)
                LiveText(controller.monitor.parts[part].map { Names.temperature($0.current) } ?? "—", size: 24, weight: .light,
                         design: .rounded, color: controller.isWarning(part) ? Warning.color : Palette.text, alignment: .trailing)
                    .frame(width: 64)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .help(part.note)
            Separator(leading: 0)
            HStack(spacing: 10) {
                Text(L("Датчик")).frame(maxWidth: .infinity, alignment: .leading)
                Text(L("3 мин")).frame(width: 90, alignment: .leading)
                Text(L("Сейчас")).frame(width: 44, alignment: .trailing)
                Text(L("Мин")).frame(width: 36, alignment: .trailing)
                Text(L("Макс")).frame(width: 36, alignment: .trailing)
                Text(L("Порог")).frame(width: 66, alignment: .trailing)
            }
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(Palette.secondary)
            .padding(.horizontal, 14)
            .padding(.vertical, 5)
            LazyVStack(spacing: 0) {
            ForEach(shown) { info in
                SensorLine(info: info, history: controller.monitor.histories[info.id],
                           threshold: Monitor.warning(for: info, in: controller.settings))
                    .equatable()
                    .transition(.opacity)
            }
            }
            // The hottest first: a sensor that has overtaken another one changes places with it.
            .animation(Motion.order, value: shown.map(\.id))
            if let toggle, sensors.count > Self.folded {
                Separator(leading: 0)
                Button(action: toggle) {
                    Text(fold == nil ? L("Свернуть") : L("Показать все %@", "\(sensors.count)")).fadesText(fold)
                }
                    .buttonStyle(PressStyle())
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Palette.secondary)
                    .frame(maxWidth: .infinity, minHeight: 30)
            }
        }
        .card()
    }
}

/// One sensor. It watches nothing itself and is redrawn only when what it shows has changed: the window has a few
/// hundred of them, renewed every second. The name, the code and the threshold stay put; only `SensorValues` changes.
private struct SensorLine: View, Equatable {
    let info: SensorInfo
    let history: SensorHistory?
    let threshold: Double?
    @State private var hovering = false

    static func == (a: SensorLine, b: SensorLine) -> Bool {
        a.info == b.info && a.threshold == b.threshold && a.history == b.history
    }

    var body: some View {
        let hot = threshold.map { (history?.current ?? 0) >= $0 } ?? false
        HStack(spacing: 10) {
            SensorName(info: info, hot: hot)
                .equatable()
                .frame(maxWidth: .infinity, alignment: .leading)
            SensorValues(history: history, hot: hot)
                .equatable()
            ThresholdCapsule(info: info, threshold: threshold)
                .equatable()
                .frame(width: 66, alignment: .trailing)
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 30)
        .background(hovering ? Palette.hover : .clear)
        .onHover { hovering = $0 }
        .animation(Motion.hover, value: hovering)
    }
}

private struct SensorName: View, Equatable {
    let info: SensorInfo
    let hot: Bool

    var body: some View {
        HStack(spacing: 6) {
            if hot { Circle().fill(Warning.color).frame(width: 5, height: 5).transition(.pop) }
            Text(info.title)
                .font(.system(size: 12, weight: hot ? .semibold : .regular))
                .lineLimit(1)
                .contentTransition(.opacity)
            if info.title != info.code {
                Text(info.code)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(Palette.tertiary)
                    .lineLimit(1)
            }
        }
        .animation(Motion.state, value: hot)
    }
}

/// The graph and the numbers of a sensor: what changes every second. Fixed sizes, so a new number lays out nothing
/// around it.
private struct SensorValues: View, Equatable {
    let history: SensorHistory?
    let hot: Bool

    var body: some View {
        HStack(spacing: 10) {
            Sparkline(history: history, lineWidth: 1.1, color: Palette.text.opacity(0.55))
                .frame(width: 90, height: 14)
            value(history?.current, width: 44, weight: .semibold, color: hot ? Warning.color : Palette.text)
            value(history?.minimum, width: 36)
            value(history?.maximum, width: 36)
        }
        .fixedSize()
    }

    private func value(_ value: Double?, width: CGFloat, weight: NSFont.Weight = .regular, color: Color = Palette.secondary) -> some View {
        LiveText(value.map { String(format: "%.1f", $0) } ?? "—", size: 11.5, weight: weight, color: color, alignment: .trailing)
            .frame(width: width)
    }
}

private struct ThresholdCapsule: View, Equatable {
    let info: SensorInfo
    let threshold: Double?

    static func == (a: ThresholdCapsule, b: ThresholdCapsule) -> Bool {
        a.info.id == b.info.id && a.threshold == b.threshold
    }

    var body: some View {
        MenuCapsule(title: threshold.map(Names.temperature) ?? "—", help: L("Порог предупреждения"), makeMenu: menu)
    }

    private func menu() -> NSMenu {
        let menu = NSMenu()
        let own = FanController.shared.settings.warnings[info.id]
        let partDefault = info.part.defaultWarning.map(Names.temperature) ?? L("нет")
        menu.addItem(ClosureMenuItem(L("Как у части (%@)", partDefault), checked: own == nil) {
            FanController.shared.settings.warnings[info.id] = nil
        })
        menu.addItem(ClosureMenuItem(L("Без предупреждения"), checked: own.map { $0 < 0 } ?? false) {
            FanController.shared.settings.warnings[info.id] = -1
        })
        menu.addItem(.separator())
        for value in stride(from: 35.0, through: 110, by: 5) {
            menu.addItem(ClosureMenuItem(Names.temperature(value), checked: own == value) {
                FanController.shared.settings.warnings[info.id] = value
            })
        }
        return menu
    }
}
