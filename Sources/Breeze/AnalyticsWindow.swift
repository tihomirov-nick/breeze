import AppKit
import BreezeCore
import Charts
import SwiftUI

/// «Аналитика»: the history Breeze keeps of this Mac. The sidebar picks the period (hour, day, week, month) and
/// exports it as CSV; the content shows the temperatures and the fans over it, the time spent hot, what heated the Mac
/// most (the apps in front and the busiest processes), the hours of the day, how each preset did, and the peaks.
@MainActor
enum AnalyticsWindow {
    private static var window: NSWindow?

    static func show() {
        if window == nil {
            let window = makeWindow()
            window.center()
            self.window = window
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }

    static func makeWindow() -> NSWindow {
        BreezeWindow.make(title: L("Аналитика"), root: AnalyticsView(), size: NSSize(width: 980, height: 760),
                          minSize: NSSize(width: 860, height: 520), live: false)
    }
}

enum AnalyticsPeriod: String, CaseIterable, Sendable {
    case hour, day, week, month

    var seconds: Double {
        switch self {
        case .hour: return 3600
        case .day: return 86400
        case .week: return 7 * 86400
        case .month: return 30 * 86400
        }
    }

    var title: String {
        switch self {
        case .hour: return L("Час")
        case .day: return L("День")
        case .week: return L("Неделя")
        case .month: return L("Месяц")
        }
    }

    var detail: String {
        switch self {
        case .hour: return L("за последний час")
        case .day: return L("за последние сутки")
        case .week: return L("за последние 7 дней")
        case .month: return L("за последние 30 дней")
        }
    }

    var symbol: String {
        switch self {
        case .hour: return "clock"
        case .day: return "sun.max"
        case .week: return "calendar"
        case .month: return "calendar.badge.clock"
        }
    }
}

/// Everything the window shows for one period, asked of the store at once.
struct AnalyticsReport: Sendable {
    static let thresholds: [Double] = [70, 80, 90]

    var from: Double
    var to: Double
    var first: Double?
    var series: [AnalyticsStore.Point]
    var above: (total: Double, above: [Double], core100: Double)
    var apps: [AnalyticsStore.Group]
    var processes: [AnalyticsStore.Group]
    var hours: [AnalyticsStore.Hour]
    var presets: [AnalyticsStore.Group]
    var peaks: [AnalyticsStore.Peak]

    init(store: AnalyticsStore, from: Double, to: Double) throws {
        self.from = from
        self.to = to
        first = try store.firstTime()
        series = try store.series(from: from, to: to)
        above = try store.timeAbove(Self.thresholds, from: from, to: to)
        apps = try store.apps(from: from, to: to)
        processes = try store.processes(from: from, to: to)
        hours = try store.hours(from: from, to: to)
        presets = try store.presets(from: from, to: to)
        peaks = try store.peaks(from: from, to: to)
    }
}

@MainActor
final class AnalyticsModel: ObservableObject {
    static let shared = AnalyticsModel()

    @Published var period: AnalyticsPeriod = .day
    @Published private(set) var report: AnalyticsReport?
    @Published private(set) var loaded = false
    @Published private(set) var exporting = false
    /// The period the report is of: it comes a moment after the period has been chosen.
    @Published private(set) var reported: AnalyticsPeriod?

    func load() {
        let period = self.period
        let to = Date().timeIntervalSince1970, from = to - period.seconds
        HistoryRecorder.shared.perform({ try AnalyticsReport(store: $0, from: from, to: to) }) { report in
            let model = AnalyticsModel.shared
            // Another period has been chosen meanwhile: its own report is on the way.
            guard model.period == period else { return }
            model.report = report
            model.reported = period
            model.loaded = true
        }
    }

    /// The period as CSV files in a folder the user picks the place of.
    func export() {
        let panel = NSSavePanel()
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        panel.nameFieldStringValue = L("Breeze, аналитика %@", formatter.string(from: Date()))
        panel.message = L("Папка с файлами CSV: замеры, процессы, события и все датчики")
        panel.prompt = L("Экспортировать")
        NSApp.activate()
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        let to = Date().timeIntervalSince1970, from = to - period.seconds
        exporting = true
        HistoryRecorder.shared.perform({ try $0.export(from: from, to: to, into: folder) }) { files in
            AnalyticsModel.shared.exporting = false
            if let files, let first = files.first {
                SoundEffects.play(.success)
                NSWorkspace.shared.activateFileViewerSelecting([first])
            } else {
                SoundEffects.play(.failure)
            }
        }
    }
}

struct AnalyticsView: View {
    @ObservedObject private var model = AnalyticsModel.shared
    @ObservedObject private var controller = FanController.shared

    var body: some View {
        SidebarLayout {
            sidebar
        } bar: {
            BarTitle(title: L("Аналитика"), detail: model.period.detail)
            Spacer(minLength: 8)
            BarButton(symbol: "arrow.clockwise", help: L("Обновить  ⌘R")) { model.load() }
                .background(Button("") { model.load() }.keyboardShortcut("r", modifiers: .command).hidden())
        } content: {
            content
        }
        .frame(minWidth: 860, minHeight: 520)
        // Again every minute while the window is open; the history grows every 10 seconds.
        .task(id: model.period) {
            while !Task.isCancelled {
                model.load()
                try? await Task.sleep(for: .seconds(60))
            }
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 1) {
            SidebarList(selected: model.period) {
                SidebarHeader(L("Период"))
                ForEach(Array(AnalyticsPeriod.allCases.enumerated()), id: \.element) { i, period in
                    SidebarItem(page: period, symbol: period.symbol, title: period.title, selected: model.period == period,
                                action: { model.period = period }) {
                        KeyHint("⌘\(i + 1)")
                    }
                    .background(Button("") { model.period = period }
                        .keyboardShortcut(KeyEquivalent(Character("\(i + 1)")), modifiers: .command).hidden())
                }
            }
            SidebarHeader(L("Данные"))
            SidebarItem(page: "export", symbol: "square.and.arrow.up", title: model.exporting ? L("Минуту…") : L("Экспорт в CSV…"),
                        selected: false, action: { model.export() }) { KeyHint("⌘E") }
                .disabled(model.exporting)
                .background(Button("") { model.export() }.keyboardShortcut("e", modifiers: .command).hidden())
                .help(L("Замеры, процессы, события и все датчики за выбранный период, для Excel или нейросети"))
            Spacer()
            Text(L("История хранится только на этом Mac и никуда не отправляется"))
                .font(.system(size: 11))
                .foregroundStyle(Palette.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 18)
                .padding(.bottom, 16)
        }
    }

    /// What the content is of: one fades into the other.
    private enum Shown: Hashable {
        case off, loading, empty
        case report(AnalyticsPeriod?)
    }

    private var shown: Shown {
        if !controller.settings.analytics { return .off }
        if !model.loaded { return .loading }
        guard let report = model.report, report.first != nil, !report.series.isEmpty else { return .empty }
        return .report(model.reported)
    }

    private var content: some View {
        let shown = self.shown
        return ZStack(alignment: .top) {
            page.id(shown).transition(.page)
        }
        .animation(Motion.layout, value: shown)
    }

    @ViewBuilder private var page: some View {
        if !controller.settings.analytics {
            VStack(spacing: 12) {
                EmptyState(symbol: "chart.xyaxis.line", title: L("Запись истории выключена"),
                           detail: L("Включите ее, и Breeze начнет записывать температуры, вентиляторы и нагрузку раз в 10 секунд"))
                Button(L("Включить запись")) { controller.settings.analytics = true }
                    .appButton(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if !model.loaded {
            EmptyState(symbol: "chart.xyaxis.line", title: L("Минуту…"))
        } else if let report = model.report, report.first != nil, !report.series.isEmpty {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    ChartsCard(report: report)
                    HotTimeCard(report: report)
                    HStack(alignment: .top, spacing: 16) {
                        GroupCard(title: L("Что грело Mac: приложения"), help: L("Приложение на переднем плане, время с ним, средняя температура CPU, самое горячее ядро. Тепло: на сколько градусов CPU был выше 60°, сложенное по времени"),
                                  groups: report.apps, kind: .app)
                        GroupCard(title: L("Что грело Mac: процессы"), help: L("Процессы этого пользователя, которые больше всего занимали CPU, и температура, пока они работали. Системные процессы от имени root Breeze не видит"),
                                  groups: report.processes, kind: .process)
                    }
                    HStack(alignment: .top, spacing: 16) {
                        HoursCard(hours: report.hours)
                        GroupCard(title: L("Пресеты"), help: L("Сколько действовал каждый пресет, температуры и средние обороты вентиляторов при нем. Обороты здесь мера шума"),
                                  groups: report.presets, kind: .preset)
                    }
                    PeaksCard(peaks: report.peaks)
                }
                .padding(.horizontal, 20)
                .padding(.top, 4)
                .padding(.bottom, 20)
                // The same period a minute later: the rows and the bars move to their new places.
                .animation(Motion.layout, value: report.to)
            }
        } else {
            EmptyState(symbol: "chart.xyaxis.line", title: L("За этот период записей нет"),
                       detail: L("Breeze записывает историю раз в 10 секунд, пока работает. Загляните чуть позже или выберите период длиннее"))
        }
    }
}

// MARK: - Cards

private struct CardTitle: View {
    let title: String
    var help: String?

    var body: some View {
        HStack(spacing: 6) {
            Text(title).font(.system(size: 13, weight: .semibold))
            if let help {
                Image(systemName: "info.circle")
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.tertiary)
                    .help(help)
            }
            Spacer(minLength: 0)
        }
    }
}

private struct ChartsCard: View {
    let report: AnalyticsReport

    private struct Line: Identifiable {
        let date: Date
        let name: String
        let value: Double
        var id: String { name + "\(date.timeIntervalSince1970)" }
    }

    private var temperatures: [Line] {
        report.series.flatMap { p -> [Line] in
            let date = Date(timeIntervalSince1970: p.time)
            return [p.cpu.map { Line(date: date, name: L("CPU, среднее"), value: $0) },
                    p.cpuMax.map { Line(date: date, name: L("CPU, самое горячее ядро"), value: $0) },
                    p.gpu.map { Line(date: date, name: "GPU", value: $0) }].compactMap { $0 }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            CardTitle(title: L("Температура и вентиляторы"))
            // The lines of a minute ago fade into the new ones: two still pictures, not hundreds of points on the move.
            ZStack {
                charts.id(report.to).transition(.opacity)
            }
        }
        .padding(14)
        .card()
    }

    private var charts: some View {
        VStack(alignment: .leading, spacing: 10) {
            Chart(temperatures) { line in
                LineMark(x: .value(L("Время"), line.date), y: .value("°C", line.value))
                    .foregroundStyle(by: .value(L("Датчик"), line.name))
                    .interpolationMethod(.monotone)
                    .lineStyle(StrokeStyle(lineWidth: line.name == "GPU" ? 1.2 : 1.6))
            }
            .chartForegroundStyleScale([L("CPU, среднее"): Palette.text, L("CPU, самое горячее ядро"): Warning.color.opacity(0.7),
                                        "GPU": Palette.secondary])
            .chartYAxisLabel("°C")
            .chartYScale(domain: .automatic(includesZero: false))
            .timeAxis(report)
            .frame(height: 200)
            Chart(report.series.filter { $0.fan != nil }, id: \.time) { p in
                AreaMark(x: .value(L("Время"), Date(timeIntervalSince1970: p.time)), y: .value(L("об/мин"), p.fan ?? 0))
                    .interpolationMethod(.monotone)
                    .foregroundStyle(Palette.text.opacity(0.12))
                LineMark(x: .value(L("Время"), Date(timeIntervalSince1970: p.time)), y: .value(L("об/мин"), p.fan ?? 0))
                    .interpolationMethod(.monotone)
                    .foregroundStyle(Palette.text.opacity(0.7))
                    .lineStyle(StrokeStyle(lineWidth: 1.2))
            }
            .chartYAxisLabel(L("Вентиляторы, об/мин"))
            .timeAxis(report)
            .frame(height: 110)
            Chart(report.series.filter { $0.cpuLoad != nil }, id: \.time) { p in
                LineMark(x: .value(L("Время"), Date(timeIntervalSince1970: p.time)), y: .value("%", p.cpuLoad ?? 0))
                    .interpolationMethod(.monotone)
                    .foregroundStyle(by: .value(L("Что"), L("Загрузка CPU, %")))
                if let power = p.power {
                    LineMark(x: .value(L("Время"), Date(timeIntervalSince1970: p.time)), y: .value("%", power))
                        .interpolationMethod(.monotone)
                        .foregroundStyle(by: .value(L("Что"), L("Мощность, Вт")))
                }
            }
            .chartForegroundStyleScale([L("Загрузка CPU, %"): Palette.text.opacity(0.7), L("Мощность, Вт"): Palette.secondary])
            .timeAxis(report)
            .frame(height: 110)
        }
    }
}

private extension View {
    /// The period along x, marked in hours for a day or less and in days beyond, in the language of the interface.
    func timeAxis(_ report: AnalyticsReport) -> some View {
        let span = report.to - report.from
        let locale = Locale(identifier: Localization.current == "ru" ? "ru_RU" : "en_US")
        return chartXScale(domain: Date(timeIntervalSince1970: report.from) ... Date(timeIntervalSince1970: report.to))
            .chartXAxis {
                // Aligned: the last label stays inside the chart instead of being cut at its edge.
                AxisMarks(preset: .aligned, values: .automatic(desiredCount: 6)) { _ in
                    AxisGridLine()
                    AxisValueLabel(format: span <= 86400 ? Date.FormatStyle(locale: locale).hour(Localization.current == "ru" ? .twoDigits(amPM: .omitted) : .defaultDigits(amPM: .abbreviated)).minute()
                        : Date.FormatStyle(locale: locale).day().month(.abbreviated))
                }
            }
            .environment(\.locale, locale)
    }
}

private struct HotTimeCard: View {
    let report: AnalyticsReport

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            CardTitle(title: L("Время на высоких температурах"),
                      help: L("Сколько времени среднее по ядрам CPU было не ниже порога, и сколько самое горячее ядро было от 100°. Считается по записанному времени, пока Breeze работал"))
            HStack(spacing: 10) {
                ForEach(Array(AnalyticsReport.thresholds.enumerated()), id: \.offset) { i, threshold in
                    tile(L("CPU от %@", Names.temperature(threshold)), report.above.above[i])
                }
                tile(L("Ядро от 100°"), report.above.core100, strong: true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(L("Записано")).font(.system(size: 11)).foregroundStyle(Palette.secondary)
                    LiveText(Durations.text(report.above.total), size: 20, weight: .light, design: .rounded)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(14)
        .card()
    }

    private func tile(_ title: String, _ seconds: Double, strong: Bool = false) -> some View {
        let share = report.above.total > 0 ? seconds / report.above.total * 100 : 0
        return VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.system(size: 11)).foregroundStyle(Palette.secondary)
            LiveText(Durations.text(seconds), size: 20, weight: .light, design: .rounded,
                     color: strong && seconds > 0 ? Warning.color : Palette.text)
            LiveText(Names.percent(share), size: 11, color: Palette.tertiary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct GroupCard: View {
    enum Kind { case app, process, preset }
    /// Room for «34 ч 12 мин» and "34 h 12 min" in one line.
    private static let time: CGFloat = 80
    /// The bar of heat, or the average speed.
    private static let heat: CGFloat = 48

    let title: String
    let help: String
    let groups: [AnalyticsStore.Group]
    let kind: Kind

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            CardTitle(title: title, help: help)
            if groups.isEmpty {
                Text(L("Нет данных")).font(.system(size: 12)).foregroundStyle(Palette.secondary)
            } else {
                HStack(spacing: 8) {
                    Text(kind == .preset ? L("Пресет") : kind == .app ? L("Приложение") : L("Процесс"))
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(kind == .process ? L("CPU, ядро") : L("Время")).frame(width: Self.time, alignment: .trailing)
                    Text("CPU").frame(width: 36, alignment: .trailing)
                    Text(kind == .preset ? "GPU" : L("Ядро")).frame(width: 36, alignment: .trailing)
                    Text(kind == .preset ? L("Обороты") : L("Тепло")).frame(width: Self.heat, alignment: .trailing)
                }
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Palette.secondary)
                let most = max(groups.map(\.heat).max() ?? 0, 1)
                ForEach(groups) { group in
                    HStack(spacing: 8) {
                        Text(group.name).font(.system(size: 12)).lineLimit(1).truncationMode(.middle)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text(kind == .process ? Durations.text(group.cpuTime ?? 0) : Durations.text(group.seconds))
                            .lineLimit(1)
                            .frame(width: Self.time, alignment: .trailing)
                        Text(group.cpu.map(Names.temperature) ?? "—").frame(width: 36, alignment: .trailing)
                        Text((kind == .preset ? group.gpu : group.cpuMax).map(Names.temperature) ?? "—")
                            .frame(width: 36, alignment: .trailing)
                        if kind == .preset {
                            Text(group.fan.map { "\(Int($0.rounded()))" } ?? "—").frame(width: Self.heat, alignment: .trailing)
                        } else {
                            Capsule().fill(Warning.color.opacity(0.75))
                                .frame(width: max(2, Self.heat * group.heat / most), height: 6)
                                .frame(width: Self.heat, alignment: .trailing)
                        }
                    }
                    .font(.system(size: 12).monospacedDigit())
                    .frame(minHeight: 22)
                    .contentTransition(.opacity)
                    .transition(.opacity)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .card()
    }
}

private struct HoursCard: View {
    let hours: [AnalyticsStore.Hour]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            CardTitle(title: L("По времени суток"), help: L("Средняя температура CPU в каждый час суток за период"))
            Chart(hours) { hour in
                BarMark(x: .value(L("Час"), hour.hour), y: .value("°C", hour.cpu))
                    .foregroundStyle(Palette.text.opacity(0.65))
                    .cornerRadius(2)
            }
            .chartXScale(domain: -0.5 ... 23.5)
            .chartXAxis { AxisMarks(preset: .aligned, values: [0, 6, 12, 18, 23]) }
            .frame(height: 150)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .card()
    }
}

private struct PeaksCard: View {
    let peaks: [AnalyticsStore.Peak]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            CardTitle(title: L("Пики"), help: L("Самые горячие моменты периода, не ближе 10 минут друг к другу: самое горячее ядро, среднее по CPU, приложение на переднем плане и пресет"))
            if peaks.isEmpty {
                Text(L("Нет данных")).font(.system(size: 12)).foregroundStyle(Palette.secondary)
            }
            ForEach(peaks) { peak in
                HStack(spacing: 10) {
                    Text(Durations.date(peak.time)).frame(width: 130, alignment: .leading)
                    Text(Names.temperature(peak.cpuMax)).fontWeight(.semibold).frame(width: 40, alignment: .trailing)
                        .foregroundStyle(peak.cpuMax >= 100 ? Warning.color : Palette.text)
                    Text(peak.cpu.map { L("CPU %@", Names.temperature($0)) } ?? "").frame(width: 70, alignment: .leading)
                        .foregroundStyle(Palette.secondary)
                    Text(peak.app ?? "—").lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                    Text(peak.preset ?? "").foregroundStyle(Palette.secondary).lineLimit(1)
                }
                .font(.system(size: 12).monospacedDigit())
                .contentTransition(.opacity)
                .transition(.opacity)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }
}

/// Durations and dates as the window writes them.
enum Durations {
    static func text(_ seconds: Double) -> String {
        let minutes = Int((seconds / 60).rounded())
        if seconds < 60 { return L("%@ с", "\(Int(seconds.rounded()))") }
        if minutes < 60 { return L("%@ мин", "\(minutes)") }
        let hours = minutes / 60
        if hours < 48 { return minutes % 60 == 0 ? L("%@ ч", "\(hours)") : L("%@ ч %@ мин", "\(hours)", "\(minutes % 60)") }
        return L("%@ дн %@ ч", "\(hours / 24)", "\(hours % 24)")
    }

    static func date(_ time: Double) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: Localization.current == "ru" ? "ru_RU" : "en_US")
        // The hours as the language has them: 14:05 or 2:05 PM.
        formatter.setLocalizedDateFormatFromTemplate("d MMM jj:mm")
        return formatter.string(from: Date(timeIntervalSince1970: time))
    }
}
