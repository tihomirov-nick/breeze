import AppKit
import SwiftUI
import BreezeCore

/// The icon in the menu bar. A left click opens the app's panel under it, a right click or a Control-click opens the
/// menu of the family standard: the app's actions, then «Настройки…», «Проверить обновления…», «О приложении», «Завершить».
@MainActor
final class StatusItem: NSObject {
    static let shared = StatusItem()

    private var item: NSStatusItem?
    private lazy var panel = StatusPanel()

    /// The dot of a new version the user has not answered yet (see `Updates`).
    var showsBadge = false {
        didSet {
            guard showsBadge != oldValue else { return }
            growBadge()
        }
    }

    /// How much of the dot is there: it grows in and shrinks away.
    private var badge: CGFloat = 0
    private var badgeTimer: Timer?

    /// The menu bar takes pictures only, so the dot is drawn step by step, for a third of a second.
    private func growBadge() {
        badgeTimer?.invalidate()
        let from = badge, to: CGFloat = showsBadge ? 1 : 0, start = CACurrentMediaTime()
        guard item != nil, !Motion.reduced else {
            badge = to
            item?.button?.image = MenuBarIcon.image(dot: to)
            return
        }
        let timer = Timer(timeInterval: 1 / 60, repeats: true) { timer in
            MainActor.assumeIsolated {
                let t = min((CACurrentMediaTime() - start) / Motion.number, 1)
                self.badge = from + (to - from) * CGFloat(1 - pow(1 - t, 3))
                self.item?.button?.image = MenuBarIcon.image(dot: self.badge)
                if t >= 1 { timer.invalidate() }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        badgeTimer = timer
    }

    func install() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        badge = showsBadge ? 1 : 0
        item.button?.image = MenuBarIcon.image(dot: badge)
        item.button?.toolTip = "Breeze"
        item.button?.setAccessibilityLabel("Breeze")
        item.button?.target = self
        item.button?.action = #selector(clicked)
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        self.item = item
    }

    @objc private func clicked() {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            showMenu()
        } else if panel.isVisible || panel.closedByThisClick {
            panel.dismiss()
        } else {
            showPanel()
        }
    }

    /// The panel under the icon; from the menu, at launch and when the app is opened again while it runs.
    func showPanel() {
        guard let button = item?.button, let window = button.window else { return }
        panel.show(under: window.convertToScreen(button.convert(button.bounds, to: nil)))
    }

    private func showMenu() {
        panel.dismiss()
        guard let item else { return }
        // The menu belongs to the item only while it is open: a left click keeps opening the panel.
        item.menu = Self.menu()
        item.button?.performClick(nil)
        item.menu = nil
    }

    /// The menu of the icon: the app's actions (`AppActions.menuItems`), then the part every app of the family shares.
    /// Its actions go to the app delegate.
    static func menu() -> NSMenu {
        let menu = NSMenu()
        let actions = AppActions.menuItems()
        actions.forEach(menu.addItem)
        if !actions.isEmpty { menu.addItem(.separator()) }
        menu.addItem(withTitle: L("Настройки…"), action: #selector(AppDelegate.showSettings(_:)), keyEquivalent: ",")
        menu.addItem(withTitle: L("Проверить обновления…"), action: #selector(AppDelegate.checkForUpdates(_:)), keyEquivalent: "")
        menu.addItem(withTitle: L("О приложении «Breeze»"), action: #selector(AppDelegate.showAbout(_:)), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: L("Завершить Breeze"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        return menu
    }
}

/// The app's main window: a vibrant panel right under the menu bar icon, light or dark as the system, no arrow. It takes
/// the keyboard without bringing the app forward, so fields in it work and the app in front stays in front. It closes
/// on a click elsewhere, on Esc, on a second click on the icon and when the menu or Settings open. Its size follows the
/// content, the top stays under the icon.
@MainActor
final class StatusPanel: NSPanel, NSWindowDelegate {
    /// The icon's frame on screen, to stay under it while the content changes size.
    private var anchor: NSRect = .zero
    private var keyMonitor: Any?
    /// When the panel last closed because it lost the keyboard.
    private var resignedAt = Date.distantPast
    /// The height follows the content (`Motion.layout`).
    private lazy var glide = WindowGlide(self)
    private var measured = false

    /// The panel closed a moment ago because another window took the keyboard: the click on the icon that caused it
    /// should not open it again.
    var closedByThisClick: Bool { Date().timeIntervalSince(resignedAt) < 0.3 }

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 300, height: 120), styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: true)
        isFloatingPanel = true
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .utilityWindow
        let hosting = NSHostingController(rootView: TopPinned { [weak self] height in
            self?.measured = true
            self?.glide.set(height)
        } content: {
            PanelContent()
        }.modifier(PanelSurface()))
        hosting.sizingOptions = []
        contentViewController = hosting
        // The controller brings its own size, none yet; the width never changes.
        setContentSize(NSSize(width: PanelContent.width, height: 120))
        delegate = self
        identifier = FanController.liveWindow
    }

    #if MOTION_CHECK
    override var canBecomeKey: Bool { false }
    #else
    override var canBecomeKey: Bool { true }
    #endif
    override var canBecomeMain: Bool { false }

    func show(under anchor: NSRect) {
        self.anchor = anchor
        // The size of the content before the first placing: the panel would otherwise change its size after it shows.
        contentViewController?.view.layoutSubtreeIfNeeded()
        if !measured {
            let size = NSHostingView(rootView: PanelView()).fittingSize
            if size.width > 0, size.height > 0 { setContentSize(size) }
        }
        glide.finish()
        place()
        makeKeyAndOrderFront(nil)
        // The keys of the panel: Esc closes it (a field in it included), 1–9 choose a preset, ⌘1 the sensors, ⌘2 the
        // presets, ⌘3 the history, ⌘, Settings, ⌘Q quits. The panel does not bring the app forward, so the main menu cannot catch them.
        keyMonitor = keyMonitor ?? NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.isKeyWindow, event.window === self else { return event }
            return self.handle(event) ? nil : event
        }
        FanController.shared.visibilityChanged()
        // The shadow follows the drawn corners once SwiftUI has drawn them.
        DispatchQueue.main.async { [weak self] in self?.invalidateShadow() }
    }

    private func handle(_ event: NSEvent) -> Bool {
        if event.keyCode == 53 {
            dismiss()
            return true
        }
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let key = event.charactersIgnoringModifiers ?? ""
        switch (modifiers, key) {
        case ([], _):
            guard firstResponder as? NSText == nil, let digit = Int(key), digit >= 1 else { return false }
            let presets = FanController.shared.presets
            guard digit <= presets.count else { return false }
            FanController.shared.settings.presetID = presets[digit - 1].id
            SoundEffects.play(.mark)
            return true
        case (.command, "1"):
            dismiss()
            SensorsWindow.show()
        case (.command, "2"):
            dismiss()
            EditorWindow.show()
        case (.command, "3"):
            dismiss()
            AnalyticsWindow.show()
        case (.command, ","):
            dismiss()
            SettingsWindow.show()
        case (.command, "q"):
            NSApp.terminate(nil)
        default:
            return false
        }
        return true
    }

    func dismiss() {
        guard isVisible else { return }
        orderOut(nil)
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        Updates.panelClosed()
        FanController.shared.visibilityChanged()
    }

    /// Centered under the icon, inside the screen, 6 pt below the menu bar.
    private func place() {
        let size = frame.size
        let screen = NSScreen.screens.first { $0.frame.intersects(anchor) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(origin: .zero, size: size)
        var x = anchor.midX - size.width / 2
        x = max(visible.minX + 8, min(x, visible.maxX - size.width - 8))
        setFrameTopLeftPoint(NSPoint(x: x.rounded(), y: min(anchor.minY, visible.maxY) - 6))
    }

    func windowDidResize(_ notification: Notification) {
        guard anchor != .zero else { return }
        place()
        invalidateShadow()
    }

    func windowDidResignKey(_ notification: Notification) {
        guard isVisible else { return }
        resignedAt = Date()
        dismiss()
    }
}

/// What the panel shows: the update when there is something to say about it, and the app's main view.
struct PanelView: View {
    var body: some View {
        PanelContent()
            .fixedSize(horizontal: false, vertical: true)
            .modifier(PanelSurface())
    }
}

struct PanelContent: View {
    static let width: CGFloat = 300
    @ObservedObject private var updater = Updater.shared

    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.gap) {
            UpdateCard()
            MainView()
        }
        .padding(Metrics.inset)
        .frame(width: Self.width)
        .animation(Motion.layout, value: updater.state.kind)
    }
}

/// The body of the panel, as tall as the window.
struct PanelSurface: ViewModifier {
    func body(content: Content) -> some View {
        content
        .background(MaterialBackground(material: .popover))
        .background(ThemeFade())
        .clipShape(RoundedRectangle(cornerRadius: Metrics.panelRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Metrics.panelRadius, style: .continuous)
            .strokeBorder(Palette.edge, lineWidth: 0.5))
        .foregroundStyle(Palette.text)
        .tint(Brand.color)
    }
}
