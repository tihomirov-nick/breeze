#if MOTION_CHECK
import AppKit
import BreezeCore
import BreezeHelperCore
import SwiftUI

/// `--motion-check <folder>`: opens the real panel and windows, changes them the way a person does and photographs the
/// window from the window server as fast as it goes, so what Core Animation draws counts too. For each change: how many
/// frames showed it and the largest part of the whole change that came in a single frame (100% is a jump). A second
/// pass without photographs measures the main thread's longest gap between two frames of the display.
/// Only in builds with `-Xswiftc -DMOTION_CHECK` (scripts/motion_check.sh). Reads the sensors, never asks the helper
/// for anything and writes no history, so it can run beside the Breeze that controls the fans.
@MainActor
enum MotionCheck {
    struct Scene {
        let name: String
        let window: () -> NSWindow?
        var seconds = 0.9
        let change: () -> Void
    }

    private typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
    /// The app's own windows may be read without the screen recording permission; the call left the SDK, not the system.
    nonisolated private static let capture: Capture? = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage")
        .map { unsafeBitCast($0, to: Capture.self) }

    nonisolated static func image(_ id: UInt32, full: Bool = false) -> CGImage? {
        // One window, without its shadow, at 1 or at 2 pixels a point.
        capture?(.null, 1 << 3, id, (1 << 0) | (full ? 1 << 3 : 1 << 4))?.takeRetainedValue()
    }

    static var panel: StatusPanel?
    static var folder = URL(fileURLWithPath: "/tmp")

    static func run() async {
        let args = CommandLine.arguments
        folder = URL(fileURLWithPath: args[args.firstIndex(of: "--motion-check")! + 1], isDirectory: true)
        let only = args.firstIndex(of: "--only").map { args[$0 + 1].split(separator: ",").map(String.init) }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let controller = FanController.shared
        controller.readOnly = true
        HistoryRecorder.shared.recording = false
        prepare(controller)
        controller.start()
        await wait(5)
        if args.contains("--load") {
            await load(args)
            exit(0)
        }
        if args.contains("--tour") {
            await tour(controller)
            exit(0)
        }
        if args.contains("--scrolled") {
            await scrolled(controller, only: only)
            exit(0)
        }
        if args.contains("--gauge") {
            await gauge()
            exit(0)
        }
        if args.contains("--open") {
            await opening()
            exit(0)
        }
        print("scene\tframes\tbiggest frame %\tchange\tmain gap ms")
        for scene in scenes(controller) {
            if let only, !only.contains(where: { scene.name.hasPrefix($0) }) { continue }
            await measure(scene)
        }
        exit(0)
    }

    /// Every page of every window in one picture each, in tall windows: to read the texts of a language.
    private static func tour(_ c: FanController) async {
        func shoot(_ name: String, _ make: () -> NSWindow, height: CGFloat? = nil, _ go: () -> Void) async {
            let window = show(name, make)
            go()
            if let height { window.setFrame(NSRect(x: 100, y: -200, width: window.frame.width, height: height), display: true) }
            await wait(1.2)
            guard let image = image(UInt32(window.windowNumber)) else { return }
            pages += 1
            let file = folder.appendingPathComponent(String(format: "%02d-%@.png", pages, name))
            try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: file)
        }
        var pages = 0
        let s = SensorsState.shared, e = EditorState.shared, tall: CGFloat = 1500
        await shoot("sensors", SensorsWindow.makeWindow, height: tall) { s.page = .all }
        await shoot("sensors", SensorsWindow.makeWindow, height: 700) { s.page = .part(.battery) }
        await shoot("sensors", SensorsWindow.makeWindow, height: 700) { s.page = .hot }
        await shoot("sensors", SensorsWindow.makeWindow, height: 700) { s.query = "zzz" }
        s.query = ""
        await shoot("editor", EditorWindow.makeWindow, height: 900) { e.page = .preset(Preset.systemID) }
        c.settings.rules = Condition.Kind.allCases.map { Rule(condition: RuleRow.defaultCondition($0), presetID: Preset.quietID) }
        c.settings.rulesEnabled = true
        await shoot("editor", EditorWindow.makeWindow, height: 700) { e.page = .rules }
        for period in [AnalyticsPeriod.hour, .day, .week] {
            await shoot("analytics", AnalyticsWindow.makeWindow, height: tall) { AnalyticsModel.shared.period = period }
            await shoot("analytics", AnalyticsWindow.makeWindow, height: tall) {}
        }
        await shoot("analytics", AnalyticsWindow.makeWindow, height: tall) { scroll(windows["analytics"]) }
        await shoot("analytics", AnalyticsWindow.makeWindow, height: 700) { c.settings.analytics = false }
        await shoot("settings", SettingsWindow.makeWindow) {}
        let sheet = { () -> NSWindow in
            let window = NSWindow(contentViewController: NSHostingController(rootView: HStack(alignment: .top) {
                KeySheet(title: L("Клавиши окна «Датчики»"), lines: SensorsView.keys)
                KeySheet(title: L("Клавиши окна «Пресеты и условия»"), lines: EditorView.keys)
                PanelContent()
            }.background(Palette.content)))
            return window
        }
        await shoot("sheets", sheet) {}
        for item in StatusItem.menu().items { print("menu:", item.title) }
        for menu in NSApp.mainMenu?.items ?? [] { print("main:", menu.title, menu.submenu?.items.map(\.title) ?? []) }
    }

    /// Every window low enough to scroll, with everything in it at the top, in the middle and at the end, light and dark:
    /// nothing scrolled away may show over the bar. Prints where the scroll views are.
    private static func scrolled(_ c: FanController, only: [String]?) async {
        func find(_ view: NSView) -> [NSScrollView] { (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap(find) }
        c.settings.rules = (Condition.Kind.allCases + Condition.Kind.allCases).map { Rule(condition: RuleRow.defaultCondition($0), presetID: Preset.quietID) }
        c.settings.rulesEnabled = true
        let s = SensorsState.shared, e = EditorState.shared
        // Enough of them for the sidebar to scroll too.
        for _ in 0 ..< 14 { e.page = .preset(Preset.gentleID); e.duplicate() }
        let pages: [(name: String, window: String, make: () -> NSWindow, size: NSSize?, go: () -> Void)] = [
            ("sensors-all", "sensors", SensorsWindow.makeWindow, NSSize(width: 820, height: 560), { s.page = .all }),
            ("sensors-part", "sensors", SensorsWindow.makeWindow, NSSize(width: 820, height: 560), { s.page = .part(.cpuPerformance) }),
            ("sensors-search", "sensors", SensorsWindow.makeWindow, NSSize(width: 820, height: 560), { s.query = "tp" }),
            ("analytics", "analytics", AnalyticsWindow.makeWindow, NSSize(width: 860, height: 600), {}),
            ("editor-preset", "editor", EditorWindow.makeWindow, NSSize(width: 760, height: 540), { e.page = .preset(Preset.gentleID) }),
            ("editor-rules", "editor", EditorWindow.makeWindow, NSSize(width: 760, height: 540), { e.page = .rules }),
            ("settings", "settings", SettingsWindow.makeWindow, nil, {}),
        ]
        for (theme, look) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            NSApp.appearance = NSAppearance(named: look)
            for page in pages where only?.contains(where: { page.name.hasPrefix($0) }) ?? true {
                let window = show(page.window, page.make)
                page.go()
                if let size = page.size {
                    window.setFrame(NSRect(origin: NSPoint(x: 200, y: 200), size: size), display: true)
                }
                await wait(1.5)
                for (place, part) in [("top", 0.0), ("middle", 0.5), ("end", 1.0)] {
                    // Lazy lists grow as they scroll: the end moves away once or twice.
                    for _ in 0 ..< 3 {
                        for area in window.contentView.map(find) ?? [] {
                            let inset = area.contentInsets
                            let low = -inset.top
                            let high = max((area.documentView?.frame.height ?? 0) + inset.bottom - area.contentView.bounds.height, low)
                            area.contentView.scroll(to: NSPoint(x: 0, y: low + (high - low) * part))
                            area.reflectScrolledClipView(area.contentView)
                            if place == "end", theme == "light" {
                                print(page.name, "scroll view", area.convert(area.bounds, to: nil), "insets", inset.top, "from", low, "to", high,
                                      "clips", area.contentView.clipsToBounds, area.clipsToBounds)
                            }
                        }
                        await wait(0.3)
                    }
                    guard let image = image(UInt32(window.windowNumber), full: true) else { continue }
                    let file = folder.appendingPathComponent("\(page.name)-\(theme)-\(place).png")
                    try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: file)
                }
                s.query = ""
            }
        }
    }

    /// The gauge of a fan over a made-up run at the pace of the SMC (a new speed every 0.2 s, with its tremble): up
    /// from 3000 to 6000 RPM, a rest, down again, and three new targets. The angles of the arc and of the tick are
    /// read off each photograph.
    private static func gauge() async {
        let model = GaugeModel()
        let hosting = NSHostingView(rootView: GaugeStage(model: model, speeds: model.speeds))
        let window = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 200, height: 170), styleMask: .borderless, backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = .black
        window.level = .floating
        window.ignoresMouseEvents = true
        window.contentView = hosting
        window.orderFrontRegardless()
        let start = Date()
        let timer = Timer(timeInterval: 0.1, repeats: true) { _ in
            MainActor.assumeIsolated { model.step(Date().timeIntervalSince(start)) }
        }
        RunLoop.main.add(timer, forMode: .common)
        await wait(1)
        let id = UInt32(window.windowNumber), film = Film()
        film.changedAt = start
        await Task.detached(priority: .userInitiated) {
            while Date().timeIntervalSince(start) < 13 {
                if let shot = MotionCheck.image(id, full: true) { film.add(shot) }
                usleep(6000)
            }
        }.value
        timer.invalidate()
        film.saveAngles(folder.appendingPathComponent("gauge.csv"))
        film.save(folder.appendingPathComponent("gauge.png"), at: stride(from: 3.0, to: 3.8, by: 0.1).map { $0 })
    }

    /// «Датчики» opened, closed and opened again the way the panel does it: whether the window ever shows without its
    /// content, and how it comes and goes. The app stays inactive, so the keyboard stays where it was.
    private static func opening() async {
        let window = SensorsWindow.makeWindow()
        window.level = .floating
        window.ignoresMouseEvents = true
        window.center()
        for round in ["open", "close", "reopen"] {
            let film = Film()
            film.changedAt = Date()
            let known = UInt32(max(window.windowNumber, 0))
            if round == "close" { window.close() } else { window.makeKeyAndOrderFront(nil) }
            let id = round == "close" ? known : UInt32(window.windowNumber)
            await Task.detached(priority: .userInitiated) {
                let end = Date().addingTimeInterval(0.7)
                while Date() < end { if let shot = MotionCheck.image(id) { film.add(shot) } else { usleep(4000) } }
            }.value
            let (frames, share, total) = film.judge()
            print("\(round)\tframes \(frames)\tbiggest \(Int(share * 100))%\tchange \(String(format: "%.2f", total))")
            film.save(folder.appendingPathComponent("\(round).png"))
            // Closed long enough to be emptied (`Shown`), then opened again.
            await wait(round == "close" ? 1.5 : 0.5)
        }
    }

    static func wait(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }

    private static func measure(_ scene: Scene) async {
        guard let window = scene.window() else { print("\(scene.name)\tno window"); return }
        let id = UInt32(window.windowNumber)
        // Photographs from another thread while the main one draws.
        let film = Film()
        let end = Date().addingTimeInterval(scene.seconds + 0.12)
        let filming = Task.detached(priority: .userInitiated) {
            while Date() < end { if let shot = MotionCheck.image(id) { film.add(shot) } else { usleep(4000) } }
        }
        await wait(0.12)
        let link = Pacer(window)
        film.changedAt = Date()
        scene.change()
        await filming.value
        link.stop()
        let (frames, share, total) = film.judge()
        if frames == 0 { print("  still: \(window.frame) visible \(window.isVisible) alpha \(window.alphaValue)") }
        print("\(scene.name)\t\(frames)\t\(Int((share * 100).rounded()))\t\(String(format: "%.2f", total))\t\(Int(link.longest * 1000))")
        fflush(stdout)
        film.save(folder.appendingPathComponent(scene.name.replacingOccurrences(of: " ", with: "-") + ".png"))
        film.saveJumps(folder.appendingPathComponent(scene.name.replacingOccurrences(of: " ", with: "-") + "-jumps.png"))
        await wait(0.25)
    }

    /// CPU over 20 s of what `--load closed|panel|panel,sensors` opens.
    private static func load(_ args: [String]) async {
        for state in args[args.firstIndex(of: "--load")! + 1].split(separator: "/") {
            panel?.dismiss()
            windows.values.forEach { $0.close() }
            if state.contains("sensors") { SensorsState.shared.page = .all; _ = show("sensors", SensorsWindow.makeWindow) }
            if state.contains("editor") { _ = show("editor", EditorWindow.makeWindow) }
            await wait(1)
            if state.contains("panel") { showPanel() }
            await wait(2)
            func cpu() -> Double {
                var u = rusage(); getrusage(RUSAGE_SELF, &u)
                return Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec) + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1e6
            }
            let a = cpu(), t = Date()
            await wait(20)
            let seen = NSApp.windows.filter { $0.isVisible && $0.occlusionState.contains(.visible) }.count
            print("load \(state)\t\(String(format: "%.1f", (cpu() - a) / Date().timeIntervalSince(t) * 100))%\twindows seen \(seen)")
            fflush(stdout)
        }
    }

    static func showPanel() {
        if panel == nil { panel = StatusPanel(); panel?.ignoresMouseEvents = true }
        let screen = NSScreen.main!.visibleFrame
        panel?.show(under: NSRect(x: screen.maxX - 240, y: screen.maxY, width: 30, height: 24))
    }

    private static func prepare(_ controller: FanController) {
        var settings = BreezeSettings()
        settings.controlEnabled = false
        settings.presetID = Preset.gentleID
        settings.refresh = .live
        controller.settings = settings
    }

    private static var windows: [String: NSWindow] = [:]

    /// The window on screen, over the others but never active: the person at the Mac keeps the keyboard and the mouse.
    private static func show(_ name: String, _ make: () -> NSWindow) -> NSWindow {
        for (other, window) in windows where other != name { window.close() }
        let window = windows[name] ?? make()
        windows[name] = window
        window.level = .floating
        window.ignoresMouseEvents = true
        if !window.isVisible {
            window.center()
            window.orderFrontRegardless()
        }
        return window
    }

    private static func key(_ code: UInt16, _ text: String = "") -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                         characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)!
    }

    private static func scenes(_ c: FanController) -> [Scene] {
        let panelWindow = { () -> NSWindow? in if panel?.isVisible != true { showPanel() }; return panel }
        let sensors = { () -> NSWindow? in panel?.dismiss(); return show("sensors", SensorsWindow.makeWindow) }
        let editor = { () -> NSWindow? in panel?.dismiss(); return show("editor", EditorWindow.makeWindow) }
        let analytics = { () -> NSWindow? in panel?.dismiss(); return show("analytics", AnalyticsWindow.makeWindow) }
        let settings = { () -> NSWindow? in panel?.dismiss(); return show("settings", SettingsWindow.makeWindow) }
        let s = SensorsState.shared, e = EditorState.shared
        let hotID = c.monitor.sensors(in: .cpuPerformance).first?.id ?? ""
        var copyID = ""
        let look = { (name: NSAppearance.Name) in NSApp.appearance = NSAppearance(named: name) }
        var scenes = [
            Scene(name: "panel warmup", window: panelWindow, seconds: 1.5) {},
            Scene(name: "panel preset full", window: panelWindow) { c.settings.presetID = Preset.fullID },
            Scene(name: "panel preset quiet", window: panelWindow) { c.settings.presetID = Preset.quietID },
            Scene(name: "panel preset fast", window: panelWindow, seconds: 1.2) {
                for (i, id) in [Preset.systemID, Preset.fullID, Preset.quietID, Preset.gentleID].enumerated() {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.09 * Double(i)) { c.settings.presetID = id }
                }
            },
            Scene(name: "panel warning in", window: panelWindow, seconds: 1.8) { c.settings.warnings[hotID] = 20; c.objectWillChange.send() },
            Scene(name: "panel warning out", window: panelWindow, seconds: 1.8) { c.settings.warnings[hotID] = -1 },
            Scene(name: "panel numbers live", window: panelWindow, seconds: 3) {},
            Scene(name: "panel dark", window: panelWindow) { look(.darkAqua) },
            Scene(name: "panel light", window: panelWindow) { look(.aqua) },
            Scene(name: "sensors warmup", window: sensors, seconds: 1.5) {},
            Scene(name: "sensors page", window: sensors) { s.page = .part(.cpuPerformance) },
            Scene(name: "sensors page back", window: sensors) { s.page = .all },
            Scene(name: "sensors arrows fast", window: sensors, seconds: 1.4) {
                for i in 0 ..< 5 { DispatchQueue.main.asyncAfter(deadline: .now() + 0.08 * Double(i)) { _ = s.handle(key(125)) } }
            },
            Scene(name: "sensors search", window: sensors) { s.query = "tp0" },
            Scene(name: "sensors search none", window: sensors) { s.query = "zzz" },
            Scene(name: "sensors search clear", window: sensors) { s.query = ""; s.page = .all },
            Scene(name: "sensors warning in", window: sensors, seconds: 1.8) { c.settings.warnings[hotID] = 20 },
            Scene(name: "sensors warning out", window: sensors, seconds: 1.8) { c.settings.warnings[hotID] = -1 },
            Scene(name: "sensors live", window: sensors, seconds: 5.5) {},
            Scene(name: "sensors dark", window: sensors) { look(.darkAqua) },
            Scene(name: "sensors light", window: sensors) { look(.aqua) },
            Scene(name: "editor warmup", window: editor, seconds: 1.5) {},
            Scene(name: "editor page", window: editor) { e.page = .preset(Preset.fullID) },
            Scene(name: "editor copy", window: editor) { e.page = .preset(Preset.gentleID); e.duplicate(); copyID = c.settings.customPresets.last?.id ?? "" },
            Scene(name: "editor mode fixed", window: editor) { edit(c) { $0.mode = .fixed } },
            Scene(name: "editor mode sensor", window: editor) { edit(c) { $0.mode = .sensor } },
            Scene(name: "editor curve", window: editor) { edit(c) { $0.startTemperature = 70; $0.fullTemperature = 100; $0.minimumRPM = 4000 } },
            Scene(name: "editor rules", window: editor) { e.page = .rules },
            Scene(name: "editor rule add", window: editor) { c.settings.rules.append(Rule(condition: .onBattery, presetID: copyID)) },
            Scene(name: "editor rule add2", window: editor) { c.settings.rules.append(Rule(condition: .batteryBelow(percent: 20), presetID: Preset.quietID)) },
            Scene(name: "editor rule move", window: editor) { c.settings.rules.swapAt(0, 1) },
            Scene(name: "editor rule remove", window: editor) { c.settings.rules.remove(at: 0) },
            Scene(name: "editor delete", window: editor, seconds: 1.4) {
                e.page = .preset(copyID)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { e.delete() }
            },
            Scene(name: "analytics warmup", window: analytics, seconds: 2) {},
            Scene(name: "analytics hour", window: analytics, seconds: 1.4) { AnalyticsModel.shared.period = .hour },
            Scene(name: "analytics week", window: analytics, seconds: 1.4) { AnalyticsModel.shared.period = .week },
            Scene(name: "analytics refresh", window: analytics, seconds: 1.4) { AnalyticsModel.shared.load() },
            Scene(name: "analytics off", window: analytics) { c.settings.analytics = false },
            Scene(name: "analytics on", window: analytics) { c.settings.analytics = true },
            Scene(name: "settings warmup", window: settings, seconds: 1.5) {},
            Scene(name: "settings switch", window: settings) { c.settings.analytics = false },
            Scene(name: "settings days", window: settings) { c.settings.analyticsDays = 365 },
            Scene(name: "settings refresh", window: settings) { c.settings.refresh = Refresh.allCases.last! },
            Scene(name: "settings dark", window: settings) { look(.darkAqua) },
            Scene(name: "settings light", window: settings) { look(.aqua) },
        ]
        scenes += [
            Scene(name: "touch panel warmup", window: panelWindow, seconds: 0.6) {},
            Scene(name: "touch panel pill", window: panelWindow) { drag(panel, CGPoint(x: 106, y: 316), CGPoint(x: 106, y: 316), seconds: 0.15) },
            Scene(name: "touch sensors warmup", window: sensors, seconds: 1) { s.page = .all },
            Scene(name: "touch sensors expand", window: sensors) { drag(sensors(), CGPoint(x: 559, y: 334), CGPoint(x: 559, y: 334), seconds: 0.1) },
            Scene(name: "touch sensors scroll", window: sensors, seconds: 1.1) { scroll(sensors()) },
            Scene(name: "touch sensors resize", window: sensors) { if let w = sensors() { w.setFrame(w.frame.insetBy(dx: -40, dy: 0), display: true, animate: true) } },
            Scene(name: "touch editor warmup", window: editor, seconds: 1) {
                e.page = .preset(Preset.gentleID); e.duplicate()
                // Dragging needs an active app: only with --active, when nobody is at the Mac.
                if CommandLine.arguments.contains("--active") { NSApp.activate(ignoringOtherApps: true); editor()?.makeKeyAndOrderFront(nil) }
            },
            Scene(name: "touch editor slider", window: editor, seconds: 1.1) { print("  before \(c.settings.customPresets.last!.fans[0])"); drag(editor(), CGPoint(x: 508, y: 173), CGPoint(x: 600, y: 173)) },
            // The slider follows only a real mouse; here its own action moves it, as the keyboard does.
            Scene(name: "touch editor slider action", window: editor) {
                func find(_ view: NSView) -> [NSSlider] { (view as? NSSlider).map { [$0] } ?? view.subviews.flatMap(find) }
                guard let slider = editor()?.contentView.flatMap({ find($0).first }) else { return print("  no slider") }
                slider.doubleValue = 80.4
                slider.sendAction(slider.action, to: slider.target)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { print("  knob \(slider.doubleValue) setting \(c.settings.customPresets.last!.fans[0].startTemperature)") }
            },
            Scene(name: "touch editor curve", window: editor, seconds: 1.1) {
                print("  slid \(c.settings.customPresets.last!.fans[0])")
                drag(editor(), CGPoint(x: 595, y: 319), CGPoint(x: 740, y: 350)) },
            Scene(name: "touch editor delete", window: editor) { print("  after \(c.settings.customPresets.last!.fans[0])"); e.delete() },
        ]
        // The same change many times: a flash of one frame does not show every time.
        for i in 0 ..< 4 {
            let one: NSAppearance.Name = i % 2 == 0 ? .darkAqua : .aqua, other: NSAppearance.Name = i % 2 == 0 ? .aqua : .darkAqua
            scenes.append(Scene(name: "theme settings \(i)", window: settings, seconds: 0.6) { look(one) })
            scenes.append(Scene(name: "theme sensors \(i)", window: sensors, seconds: 0.6) { look(other) })
            scenes.append(Scene(name: "theme panel \(i)", window: panelWindow, seconds: 0.6) { look(one) })
        }
        return scenes
    }

    /// The mouse as a person moves it, given to the window alone: down at one point, along to another in 0.5 s, up.
    /// Points from the top left of the window.
    private static func drag(_ window: NSWindow?, _ from: CGPoint, _ to: CGPoint, seconds: Double = 0.5) {
        guard let window else { return }
        let number = window.windowNumber, height = window.frame.height
        func event(_ type: NSEvent.EventType, _ p: CGPoint) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: NSPoint(x: p.x, y: height - p.y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                               windowNumber: number, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        NSApp.postEvent(event(.leftMouseDown, from), atStart: false)
        let steps = Int(seconds * 60)
        for i in 1 ... steps {
            let k = CGFloat(i) / CGFloat(steps)
            let moved = event(i == steps ? .leftMouseUp : .leftMouseDragged, CGPoint(x: from.x + (to.x - from.x) * k, y: from.y + (to.y - from.y) * k))
            nonisolated(unsafe) let next = moved
            DispatchQueue.global(qos: .userInteractive).asyncAfter(deadline: .now() + seconds * Double(k)) { NSApp.postEvent(next, atStart: false) }
        }
    }

    /// The biggest scroll view of the window goes down 600 points in 0.8 s.
    private static func scroll(_ window: NSWindow?) {
        func find(_ view: NSView) -> [NSScrollView] { (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap(find) }
        guard let view = window?.contentView, let area = find(view).max(by: { $0.frame.width < $1.frame.width }) else { return }
        let start = CACurrentMediaTime(), from = area.contentView.bounds.origin.y
        let timer = Timer(timeInterval: 1 / 120, repeats: true) { timer in
            MainActor.assumeIsolated {
                let t = min((CACurrentMediaTime() - start) / 0.8, 1)
                area.contentView.scroll(to: NSPoint(x: 0, y: from + 600 * t))
                area.reflectScrolledClipView(area.contentView)
                if t >= 1 { timer.invalidate() }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
    }

    private static func edit(_ c: FanController, _ change: (inout FanSetting) -> Void) {
        guard var preset = c.settings.customPresets.last else { return }
        change(&preset.fans[0])
        c.settings.customPresets[c.settings.customPresets.count - 1] = preset
    }
}

/// The photographs of one change, small and gray for judging, the pictures themselves for the strip.
private final class Film: @unchecked Sendable {
    private var shots: [(at: Date, image: CGImage)] = []
    private let lock = NSLock()
    var changedAt = Date()
    private var steps: [Double] = []

    /// The pictures on both sides of the biggest steps, with their times: what a jump looks like.
    func saveJumps(_ url: URL) {
        let total = steps.reduce(0, +)
        let worst = steps.indices.filter { steps[$0] > total * 0.12 && steps[$0] > 0.5 }.prefix(4)
        guard !worst.isEmpty else { return }
        print("  steps: " + worst.map { "\(Int(shots[$0 + 1].at.timeIntervalSince(changedAt) * 1000)) ms \(Int(steps[$0] / total * 100))%" }.joined(separator: ", "))
        let picks = worst.flatMap { [shots[$0].image, shots[$0 + 1].image] }
        Self.strip(picks, to: url)
    }

    func add(_ image: CGImage) {
        lock.lock(); defer { lock.unlock() }
        shots.append((Date(), image))
    }

    /// The picture as bytes, from the top left at its own size: a window that grows does not stretch.
    private static func bytes(_ image: CGImage, _ w: Int, _ h: Int) -> [UInt8] {
        var data = [UInt8](repeating: 0, count: w * h * 4)
        data.withUnsafeMutableBytes { buffer in
            let ctx = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                space: image.colorSpace ?? CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
            ctx.setBlendMode(.copy)
            ctx.interpolationQuality = .none
            ctx.draw(image, in: CGRect(x: 0, y: h - image.height, width: image.width, height: image.height))
        }
        return data
    }

    /// Frames that differ from the one before, the biggest single step as a part of all the steps, the whole change
    /// (the mean difference of a pixel, summed over the frames).
    func judge() -> (frames: Int, share: Double, total: Double) {
        guard shots.count > 2 else { return (0, 0, 0) }
        let w = shots.map(\.image.width).max()!, h = shots.map(\.image.height).max()!
        let shots = self.shots
        var steps = [Double](repeating: 0, count: shots.count - 1)
        steps.withUnsafeMutableBufferPointer { out in
            nonisolated(unsafe) let out = out
            DispatchQueue.concurrentPerform(iterations: 4) { part in
                let from = part * (shots.count - 1) / 4, to = (part + 1) * (shots.count - 1) / 4
                guard from < to else { return }
                var last = Self.bytes(shots[from].image, w, h)
                for i in from ..< to {
                    let now = Self.bytes(shots[i + 1].image, w, h)
                    var sum = 0
                    last.withUnsafeBufferPointer { a in
                        now.withUnsafeBufferPointer { b in
                            for k in 0 ..< a.count { sum &+= abs(Int(a[k]) &- Int(b[k])) }
                        }
                    }
                    out[i] = Double(sum) / Double(w * h * 4)
                    last = now
                }
            }
        }
        let total = steps.reduce(0, +)
        self.steps = steps
        return (steps.filter { $0 > 0.0005 }.count, total > 0 ? steps.max()! / total : 0, total)
    }

    /// For each photograph its time, the end of the arc and the tick, in degrees along the ring (0–270).
    func saveAngles(_ url: URL) {
        var text = "t,arc,tick\n"
        for shot in shots {
            let w = shot.image.width, h = shot.image.height, data = Self.bytes(shot.image, w, h)
            // The ring is 84 pt wide, its middle 60 pt from the top in the middle of the stage.
            let scale = Double(w) / 200, cx = 100 * scale, cy = 60 * scale
            func light(_ degrees: Double, _ radius: Double) -> Int {
                let a = (135 + degrees) * .pi / 180
                let x = Int(cx + cos(a) * radius * scale), y = Int(cy + sin(a) * radius * scale)
                return Int(data[(y * w + x) * 4 + 1])
            }
            var arc = 0.0, tick = -1.0
            // Along the outer edge of the line: the tick does not reach there.
            for i in 0 ... 1080 where light(Double(i) / 4, 44) > 150 { arc = Double(i) / 4 }
            let lit = (0 ... 1080).map { Double($0) / 4 }.filter { light($0, 35) > 128 }
            if !lit.isEmpty { tick = lit.reduce(0, +) / Double(lit.count) }
            text += String(format: "%.4f,%.2f,%.2f\n", shot.at.timeIntervalSince(changedAt), arc, tick)
        }
        try? text.write(to: url, atomically: true, encoding: .utf8)
    }

    /// Eight moments of the change side by side: before, then every 50 ms.
    func save(_ url: URL, at times: [Double] = [-0.05, 0.03, 0.08, 0.13, 0.18, 0.25, 0.35, 0.6]) {
        let picks = times.prefix(8).compactMap { t in
            shots.min { abs($0.at.timeIntervalSince(changedAt) - t) < abs($1.at.timeIntervalSince(changedAt) - t) }?.image
        }
        Self.strip(picks, to: url)
    }

    private static func strip(_ picks: [CGImage], to url: URL) {
        guard let h = picks.map(\.height).max(), let w = picks.map(\.width).max(),
              let ctx = CGContext(data: nil, width: (w + 10) * 4, height: (h + 10) * 2, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return }
        for (i, image) in picks.enumerated() {
            ctx.draw(image, in: CGRect(x: (i % 4) * (w + 10), y: (i < 4 ? h + 10 : 0) + h - image.height, width: image.width, height: image.height))
        }
        guard let image = ctx.makeImage() else { return }
        try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: url)
    }
}

@MainActor
private final class GaugeModel: ObservableObject {
    let speeds = FanSpeeds()
    @Published var target = 4000.0
    private var shown = -1
    private var raw = 3000.0

    func step(_ t: Double) {
        // The SMC renews the speeds every 0.2 s: every other pass reads the same again.
        let beat = Int(t / 0.2)
        if beat != shown {
            shown = beat
            let tremble = Double((beat * 37) % 21) - 10
            raw = tremble + (t < 2 ? 3000 : t < 6 ? 3000 + (t - 2) * 750 : t < 8 ? 6000 : t < 11 ? 6000 - (t - 8) * 1000 : 3000)
        }
        speeds.update([raw])
        let new = t < 3 ? 4000.0 : t < 5 ? 7442 : t < 9 ? 5911 : 3500
        if new != target { target = new }
    }
}

private struct GaugeStage: View {
    @ObservedObject var model: GaugeModel
    @ObservedObject var speeds: FanSpeeds

    var body: some View {
        FanGauge(fan: FanController.shared.fans.first!, rpm: speeds.rpm(0, or: 3000), target: model.target, simulated: false)
            .padding(.top, 18)
            .frame(width: 200, height: 170, alignment: .top)
            .foregroundStyle(Palette.text)
            .background(Color.black)
    }
}

/// The longest time between two ticks of the display on the main thread.
@MainActor
private final class Pacer: NSObject {
    private(set) var longest = 0.0
    private var last: Double?
    private var link: CADisplayLink?

    init(_ window: NSWindow) {
        super.init()
        link = window.displayLink(target: self, selector: #selector(tick))
        link?.add(to: .main, forMode: .common)
    }

    @objc private func tick(_ link: CADisplayLink) {
        let now = CACurrentMediaTime()
        if let last { longest = max(longest, now - last) }
        last = now
    }

    func stop() { link?.invalidate() }
}
#endif
