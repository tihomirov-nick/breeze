import AppKit
import SwiftUI
import BreezeCore

/// The settings window (one instance), opaque from the title bar down, light or dark as the system, in the order of the family standard: «Основные»,
/// «Обновления», then the app's own section (`AppSettingsSection`).
@MainActor
enum SettingsWindow {
    private static var window: NSWindow?
    /// Set right before the restart for a new interface language: Settings open again after it.
    private static let reopenKey = "reopenSettingsAfterRestart"

    static func show() {
        if window == nil {
            let window = makeWindow()
            window.center()
            self.window = window
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }

    /// The window, not shown yet; the preview renderer draws it too.
    static func makeWindow() -> NSWindow {
        // As tall as the content, and following it when a row comes or goes (`WindowGlide`).
        let size = NSHostingView(rootView: SettingsView()).fittingSize
        let follower = Follower()
        let hosting = NSHostingController(rootView: TopPinned { follower.set($0) } content: { SettingsView() }
            .background(Palette.content.ignoresSafeArea()))
        hosting.sizingOptions = []
        let window = NSWindow(contentViewController: hosting)
        window.setContentSize(size)
        window.animationBehavior = .documentWindow
        window.title = L("Настройки Breeze")
        window.styleMask = [.titled, .closable, .fullSizeContentView]
        window.titlebarAppearsTransparent = true
        window.backgroundColor = .windowBackgroundColor
        window.isReleasedWhenClosed = false
        // Shown over a full-screen app too, in the Space the user is in.
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        // The title bar keeps its height over the content.
        window.contentView?.layoutSubtreeIfNeeded()
        let bar = window.contentView?.safeAreaInsets.top ?? 0
        window.setContentSize(NSSize(width: size.width, height: size.height + bar))
        follower.start(WindowGlide(window), bar: bar)
        return window
    }

    /// Connects the content, which is made first, to its window.
    @MainActor private final class Follower {
        private var glide: WindowGlide?
        private var bar: CGFloat = 0
        private var height: CGFloat?

        func set(_ height: CGFloat) {
            self.height = height
            glide?.set(height + bar)
        }

        func start(_ glide: WindowGlide, bar: CGFloat) {
            self.glide = glide
            self.bar = bar
            if let height { glide.set(height + bar) }
        }
    }

    /// «Перезапустить»: the app quits the usual way and opens again with Settings.
    static func restartForLanguage() {
        UserDefaults.standard.set(true, forKey: reopenKey)
        InterfaceLanguage.relaunch()
        // Still running: the quit was refused, or there is no app bundle to open again.
        UserDefaults.standard.removeObject(forKey: reopenKey)
    }

    /// Whether this launch is the restart for a new interface language; asked once.
    static func reopensAfterRestart() -> Bool {
        let reopen = UserDefaults.standard.bool(forKey: reopenKey)
        if reopen { UserDefaults.standard.removeObject(forKey: reopenKey) }
        return reopen
    }
}

struct SettingsView: View {
    @ObservedObject private var updater = Updater.shared
    @AppStorage(SoundEffects.enabledKey) private var soundEffects = true

    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.gap) {
            SectionTitle(L("Основные"))
            VStack(spacing: 0) {
                LanguageRows()
                Separator()
                LoginItemRows()
                Separator()
                SwitchRow(title: L("Звуковые эффекты"),
                          help: L("Breeze коротко звучит, когда что-то закончилось или не получилось. Громкость та же, что у звуков предупреждений. Если в Системных настройках, в разделе «Звук», выключены звуковые эффекты интерфейса, звуков нет"),
                          isOn: $soundEffects)
            }
            .card()

            SectionTitle(L("Обновления"))
            VStack(spacing: 0) {
                SwitchRow(title: L("Проверять обновления"),
                          help: L("Breeze смотрит, нет ли новой версии, при запуске, раз в три часа и после пробуждения Mac"),
                          isOn: Binding(get: { updater.automaticChecks }, set: { updater.automaticChecks = $0 }))
                Separator()
                SwitchRow(title: L("Обновлять автоматически"),
                          help: L("Новая версия скачивается и ставится сама, когда Breeze ничем не занят. Если выключить, Breeze будет только предлагать обновиться"),
                          isOn: Binding(get: { updater.automaticInstall }, set: { updater.automaticInstall = $0 }))
                    .disabled(!updater.automaticChecks)
                Separator()
                VersionRow(updater: updater)
            }
            .card()

            AppSettingsSection()
        }
        .animation(Motion.layout, value: [updater.state.kind, updater.statusText.isEmpty ? 0 : 1])
        .padding(Metrics.inset)
        .frame(width: 380)
        .background(Palette.content.ignoresSafeArea())
        .background(ThemeFade())
        .foregroundStyle(Palette.text)
        .tint(Brand.color)
        .fixedSize()
    }
}

extension InterfaceLanguage {
    /// Languages are named in their own language, so anyone finds theirs.
    var title: String {
        switch self {
        case .system: return L("Как в системе")
        case .russian: return "Русский"
        case .english: return "English"
        }
    }
}

/// The interface language: «Как в системе», «Русский» or «English», kept as the app's own `AppleLanguages` (see
/// InterfaceLanguage.swift). Read again when Settings open and when the app comes back to the front, since System
/// Settings writes the same setting. A language other than this launch's offers a restart.
private struct LanguageRows: View {
    @ObservedObject private var updater = Updater.shared
    @State private var choice = InterfaceLanguage.saved()
    @State private var needsRestart = InterfaceLanguage.needsRestart(running: Localization.current)

    var body: some View {
        Row(title: L("Язык интерфейса"),
            help: L("При варианте «Как в системе» Breeze берет первый подходящий язык из списка в Системных настройках, раздел «Язык и регион». Новый язык включится после перезапуска")) {
            MenuCapsule(title: choice.title, help: L("Язык интерфейса"), makeMenu: menu)
        }
        .onAppear(perform: refresh)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refresh() }
        if needsRestart {
            Separator().transition(.opacity)
            NoteRow(text: L("Язык сменится после перезапуска")) {
                Button(L("Перезапустить")) { SettingsWindow.restartForLanguage() }
                    .appButton(.secondary)
                    .controlSize(.small)
                    .fixedSize()
                    .disabled(updater.appIsBusy())
            }
            .transition(.row)
        }
    }

    private func menu() -> NSMenu {
        let menu = NSMenu()
        for option in InterfaceLanguage.allCases {
            menu.addItem(ClosureMenuItem(option.title, checked: option == choice) {
                InterfaceLanguage.save(option)
                refresh()
            })
            if option == .system { menu.addItem(.separator()) }
        }
        return menu
    }

    private func refresh() {
        choice = InterfaceLanguage.saved()
        let needed = InterfaceLanguage.needsRestart(running: Localization.current)
        if needed != needsRestart { withAnimation(Motion.layout) { needsRestart = needed } }
    }
}

/// Opening at login (`Updater.LoginItem`), and the way to System Settings when it is switched off there: only the user
/// can switch it on again in Login Items.
private struct LoginItemRows: View {
    @ObservedObject private var loginItem = Updater.LoginItem.shared
    @State private var needsApproval = Updater.LoginItem.shared.needsApproval

    var body: some View {
        SwitchRow(title: L("Запускать при входе"),
                  help: L("При входе в систему Breeze запускается в строке меню, чтобы вовремя ставить обновления"),
                  isOn: Binding(get: { loginItem.isEnabled }, set: {
                      loginItem.set($0)
                      withAnimation(Motion.layout) { needsApproval = loginItem.needsApproval }
                  }))
            .onAppear(perform: refresh)
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refresh() }
        if needsApproval {
            Separator().transition(.opacity)
            NoteRow(text: L("Выключено в Системных настройках"),
                    help: L("Запуск при входе выключен в Системных настройках, в разделе «Объекты входа». Включить его снова можно только там")) {
                Button(L("Открыть «Объекты входа»")) { loginItem.openSystemSettings() }
                    .appButton(.secondary)
                    .controlSize(.small)
                    .fixedSize()
            }
            .transition(.row)
        }
    }

    /// System Settings may have changed it meanwhile.
    private func refresh() {
        loginItem.refresh()
        let needed = loginItem.needsApproval
        if needed != needsApproval { withAnimation(Motion.layout) { needsApproval = needed } }
    }
}

/// The version with the update status under it, and «Проверить сейчас»; «Обновить» when a check has found a version.
private struct VersionRow: View {
    @ObservedObject var updater: Updater

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(L("Версия %@", updater.currentVersion))
                    .font(.system(size: 12.5, weight: .medium))
                    .lineLimit(1)
                if !updater.statusText.isEmpty {
                    Text(updater.statusText)
                        .font(.system(size: 11.5))
                        .foregroundStyle(Palette.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .contentTransition(.opacity)
                        .transition(.opacity)
                }
            }
            Spacer(minLength: 6)
            Group {
                if case .available = updater.state {
                    Button(L("Обновить")) { updater.install() }
                        .appButton(.primary)
                        .transition(.opacity)
                } else {
                    Button(L("Проверить сейчас")) { updater.check(userInitiated: true) }
                        .appButton(.secondary)
                        .disabled(updater.isBusy)
                        .transition(.opacity)
                }
            }
            .controlSize(.small)
            .fixedSize()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .frame(minHeight: Metrics.rowHeight)
        .contentShape(Rectangle())
        .help(updater.statusHelp)
    }
}
