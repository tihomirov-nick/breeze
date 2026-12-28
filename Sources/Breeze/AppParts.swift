import AppKit
import BreezeCore
import BreezeHelperCore
import SwiftUI

// The places where Breeze differs from the other apps of the family: the glyph, the panel under the icon, its part of
// Settings and its menu actions. The fans themselves are FanController.swift, presets and rules Editor.swift.

// MARK: - 1. The glyph

extension MenuBarIcon {
    /// A breeze: three lines of air, the top one curling up, the bottom one curling down. scripts/make_icon.swift draws
    /// the same path on the app icon.
    static func drawGlyph(in ctx: CGContext, box: CGRect) {
        ctx.addPath(glyphPath(in: box))
        ctx.strokePath()
    }

    /// The glyph in a 16 × 16 box, y going down.
    static func glyphPath(in box: CGRect) -> CGPath {
        let x = box.minX, y = box.minY, s = box.width / 16
        let path = CGMutablePath()
        // Top: a line ending in a curl that turns up and back.
        path.move(to: CGPoint(x: x + 1.2 * s, y: y + 6 * s))
        path.addLine(to: CGPoint(x: x + 10.5 * s, y: y + 6 * s))
        path.addArc(center: CGPoint(x: x + 10.5 * s, y: y + 3.6 * s), radius: 2.4 * s,
                    startAngle: .pi / 2, endAngle: -.pi * 0.95, clockwise: true)
        // Middle: the longest, straight.
        path.move(to: CGPoint(x: x + 3.2 * s, y: y + 9.4 * s))
        path.addLine(to: CGPoint(x: x + 14.8 * s, y: y + 9.4 * s))
        // Bottom: a shorter line ending in a curl that turns down and back.
        path.move(to: CGPoint(x: x + 1.2 * s, y: y + 12.8 * s))
        path.addLine(to: CGPoint(x: x + 8.6 * s, y: y + 12.8 * s))
        path.addArc(center: CGPoint(x: x + 8.6 * s, y: y + 14.6 * s), radius: 1.8 * s,
                    startAngle: -.pi / 2, endAngle: .pi * 0.95, clockwise: false)
        return path
    }
}

// MARK: - 2. The main view

// The panel is in Panel.swift: `MainView`.

extension String {
    var lowercasedFirst: String {
        guard let first else { return self }
        // CPU, GPU, SSD stay as they are.
        if count > 1, self[index(after: startIndex)].isUppercase { return self }
        return first.lowercased() + dropFirst()
    }
}

// MARK: - 3. The app's section in Settings

struct AppSettingsSection: View {
    @ObservedObject private var controller = FanController.shared

    var body: some View {
        SectionTitle(L("Вентиляторы"))
        VStack(spacing: 0) {
            SwitchRow(title: L("Управлять вентиляторами"),
                      help: L("Выключено: Breeze только показывает, какие обороты он бы выставил, а вентиляторами управляет система. Включено: Breeze выставляет обороты через своего помощника"),
                      isOn: Binding(get: { controller.settings.controlEnabled }, set: { controller.setControl($0) }))
                .disabled(controller.installing || controller.status == .noSMC)
            Separator()
            Row(title: L("Помощник"), help: L("Помощник работает от имени системы и пишет в SMC обороты, которые просит Breeze. Без Breeze, при сбое и во сне вентиляторы возвращаются системе")) {
                HStack(spacing: 8) {
                    Text(helperText)
                        .font(.system(size: 11.5))
                        .foregroundStyle(Palette.secondary)
                        .contentTransition(.opacity)
                    switch controller.helper {
                    case .missing, .outdated:
                        Button(controller.helper == .missing ? L("Установить") : L("Обновить")) {
                            controller.installHelper { ok in
                                if ok, FanController.shared.settings.controlEnabled == false {
                                    FanController.shared.setControl(true)
                                }
                            }
                        }
                        .appButton(.secondary)
                        .controlSize(.small)
                        .fixedSize()
                        .transition(.opacity)
                    case .installed:
                        Button(L("Удалить")) { controller.uninstallHelper() }
                            .appButton(.secondary)
                            .controlSize(.small)
                            .fixedSize()
                            .transition(.opacity)
                    }
                }
                .animation(Motion.state, value: helperText)
                .disabled(controller.installing)
            }
            Separator()
            Row(title: L("Аварийный порог"),
                help: L("Когда CPU или GPU нагреется до этой температуры, оба вентилятора идут на максимум, какой бы пресет ни действовал. Помощник следит за этим сам, даже если Breeze ошибется")) {
                MenuCapsule(title: controller.settings.emergency.map(Names.temperature) ?? L("Выкл"),
                            help: L("Аварийный порог"), makeMenu: emergencyMenu)
            }
            Separator()
            Row(title: L("Частота показаний"),
                help: L("Как часто панель и окна обновляют температуры и обороты, пока они на экране. SMC обновляет температуры раз в секунду, обороты пять раз в секунду. Когда панель и окна закрыты, Breeze читает датчики раз в две секунды и ничего не перерисовывает")) {
                MenuCapsule(title: controller.settings.refresh.title, help: controller.settings.refresh.detail,
                            makeMenu: refreshMenu)
            }
            Separator()
            Row(title: L("Пресеты и условия"), help: L("Свои пресеты для каждого вентилятора и правила, когда какой включать")) {
                Button(L("Открыть…")) { EditorWindow.show() }
                    .appButton(.secondary)
                    .controlSize(.small)
                    .fixedSize()
            }
        }
        .card()
        AnalyticsSettings(controller: controller)
    }

    private var helperText: String {
        if controller.installing { return L("Минуту…") }
        switch controller.helper {
        case .missing: return L("Не установлен")
        case .outdated: return L("Старая версия")
        case .installed: return L("Установлен")
        }
    }

    private func refreshMenu() -> NSMenu {
        let menu = NSMenu()
        for refresh in Refresh.allCases {
            let item = ClosureMenuItem(refresh.title, checked: controller.settings.refresh == refresh) {
                FanController.shared.settings.refresh = refresh
            }
            item.toolTip = refresh.detail
            menu.addItem(item)
        }
        return menu
    }

    private func emergencyMenu() -> NSMenu {
        let menu = NSMenu()
        for value in [85.0, 90, 95, 100, 105] {
            menu.addItem(ClosureMenuItem(Names.temperature(value), checked: controller.settings.emergency == value) {
                FanController.shared.settings.emergency = value
            })
        }
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem(L("Выкл"), checked: controller.settings.emergency == nil) {
            FanController.shared.settings.emergency = nil
        })
        return menu
    }
}

/// The history for «Аналитика»: on or off, how long it is kept, how big it is.
private struct AnalyticsSettings: View {
    @ObservedObject var controller: FanController
    @State private var size: Int?

    var body: some View {
        SectionTitle(L("Аналитика"))
        VStack(spacing: 0) {
            SwitchRow(title: L("Записывать историю"),
                      help: L("Раз в 10 секунд Breeze записывает температуры, вентиляторы, пресет, нагрузку, питание, приложение на переднем плане и самые занятые процессы, а события сразу. Все хранится только на этом Mac и никуда не отправляется"),
                      isOn: $controller.settings.analytics)
            Separator()
            Row(title: L("Хранить"), help: L("Записи старше удаляются сами раз в сутки")) {
                MenuCapsule(title: L("%@ дн.", "\(controller.settings.analyticsDays)"), help: L("Хранить"), makeMenu: daysMenu)
            }
            Separator()
            Row(title: L("История"), help: HistoryRecorder.url.path) {
                HStack(spacing: 8) {
                    Text(size.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) } ?? "—")
                        .font(.system(size: 11.5).monospacedDigit())
                        .foregroundStyle(Palette.secondary)
                        .fadesText(size)
                    Button(L("Открыть…")) { AnalyticsWindow.show() }
                        .appButton(.secondary)
                        .controlSize(.small)
                        .fixedSize()
                    Button(L("Удалить…"), action: erase)
                        .appButton(.secondary)
                        .controlSize(.small)
                        .fixedSize()
                }
            }
        }
        .card()
        .onAppear(perform: measure)
    }

    private func measure() {
        HistoryRecorder.shared.perform({ $0.size }) { size = $0 }
    }

    private func daysMenu() -> NSMenu {
        let menu = NSMenu()
        for days in [7, 30, 90, 180, 365] {
            menu.addItem(ClosureMenuItem(L("%@ дн.", "\(days)"), checked: controller.settings.analyticsDays == days) {
                FanController.shared.settings.analyticsDays = days
            })
        }
        return menu
    }

    private func erase() {
        let alert = NSAlert()
        alert.messageText = L("Удалить всю историю Breeze?")
        alert.informativeText = L("Аналитика начнется заново. Отменить это нельзя")
        alert.addButton(withTitle: L("Удалить"))
        alert.addButton(withTitle: L("Отмена"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        HistoryRecorder.shared.perform({ store -> Int in
            try store.eraseAll()
            return store.size
        }) { size = $0
            SoundEffects.play(.delete)
            AnalyticsModel.shared.load()
        }
    }
}

// MARK: - 4. The actions of the menu and 5. being busy

@MainActor
enum AppActions {
    /// The presets, to switch from the menu too.
    static func menuItems() -> [NSMenuItem] {
        let controller = FanController.shared
        var items: [NSMenuItem] = controller.presets.map { preset in
            ClosureMenuItem(preset.title, checked: preset.id == controller.settings.presetID) {
                FanController.shared.settings.presetID = preset.id
                SoundEffects.play(.mark)
            }
        }
        items.append(.separator())
        items.append(ClosureMenuItem(L("Пресеты и условия…")) { EditorWindow.show() })
        items.append(ClosureMenuItem(L("Аналитика…")) { AnalyticsWindow.show() })
        return items
    }

    /// Never busy: quitting for an update gives the fans back to the system, and the new version takes them again.
    static var isBusy: Bool {
        false
    }
}
