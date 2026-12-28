import AppKit
import BreezeCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Started at login (or brought back quietly by an update): the icon appears and nothing opens.
    private var startedQuietly = false

    func applicationWillFinishLaunching(_ notification: Notification) {
        // Light or dark as the system: each is drawn on its own (Style.swift).
        startedQuietly = Updater.LoginItem.launchedAtLogin
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        MainMenu.install()
        StatusItem.shared.install()
        FanController.shared.start()
        Updates.start()
        if CommandLine.arguments.contains("--open-windows") {
            // For measuring the load: «Датчики» and the panel at once, the most Breeze ever draws.
            SensorsWindow.show()
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { StatusItem.shared.showPanel() }
        } else if SettingsWindow.reopensAfterRestart() {
            // Back from the restart for a new interface language.
            SettingsWindow.show()
        } else if !startedQuietly {
            // Opened by hand: the panel shows where the app lives, once the icon has its place in the menu bar.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { StatusItem.shared.showPanel() }
        }
    }

    /// Quitting (by hand, for an update, at logout): the request goes, and the helper gives the fans back to the system.
    func applicationWillTerminate(_ notification: Notification) {
        FanController.shared.stop()
    }

    /// Opening the app again (from Finder, Spotlight, Launchpad) while it runs opens the panel.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        StatusItem.shared.showPanel()
        return true
    }

    // MARK: Actions of the menus (the menu of the icon and the invisible main menu)

    @objc func showSettings(_ sender: Any?) {
        SettingsWindow.show()
    }

    @objc func checkForUpdates(_ sender: Any?) {
        Updates.checkFromMenu()
    }

    /// The standard About panel: the name, the version and the copyright from Info.plist.
    @objc func showAbout(_ sender: Any?) {
        NSApp.activate()
        NSApp.orderFrontStandardAboutPanel(nil)
    }
}
