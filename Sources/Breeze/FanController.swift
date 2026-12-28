import AppKit
import BreezeCore
import BreezeHelperCore
import IOKit.ps

/// The heart of the app, on two paces. The reader takes the fans and the temperatures from the SMC and the HID sensors:
/// while the panel or a window shows them, as often as `Refresh` says (the fan speeds up to ten times a second, the
/// temperatures each time the SMC renews them); with nothing on screen every two seconds, and nothing is redrawn. The
/// engine runs every two seconds on the latest readings with the power source and the running apps, and, if
/// controlling is on and the helper is installed, hands the targets to the helper in a request. Otherwise it only shows
/// them: the simulation. Before the Mac sleeps and when Breeze quits the request goes away, and the helper gives the
/// fans back to the system.
@MainActor
final class FanController: ObservableObject {
    static let shared = FanController()

    enum Status: Equatable {
        /// The SMC cannot be read on this Mac.
        case noSMC
        /// Computing, not writing: controlling is off, or the helper is not installed.
        case simulation
        /// The helper follows Breeze's request.
        case controlling
    }

    enum HelperState: Equatable {
        case missing
        /// Installed, but another version than this Breeze ships; `usable`: it can go on until it is updated.
        case outdated(usable: Bool)
        case installed

        /// It follows this Breeze's requests.
        var isUsable: Bool { self == .installed || self == .outdated(usable: true) }
    }

    @Published var settings: BreezeSettings {
        didSet {
            guard settings != oldValue else { return }
            settings.save()
            if settings.refresh != oldValue.refresh { schedule() }
            tick()
        }
    }
    // The readings change on every pass: they are not @Published but announced by `changed()`, only while the panel or
    // a window shows them.
    private(set) var fans: [FanState] = []
    private(set) var temperatures: [String: Double] = [:]
    private(set) var output: EngineOutput?
    /// Every sensor with its history, for the window «Датчики» and the parts in the panel.
    private(set) var monitor = Monitor()
    /// The sensors at or above their warning threshold now.
    private(set) var warnings: [SensorInfo] = []
    @Published private(set) var helper: HelperState = .missing
    @Published private(set) var catalog: SensorCatalog?
    @Published private(set) var onPower: Bool?
    @Published private(set) var batteryPercent: Int?
    @Published var installing = false
    /// The fan speeds as the panel shows them, ten times a second at most.
    let speeds = FanSpeeds()
    /// Reads and computes, never touches the request to the helper: `--render-previews`, which runs beside the real
    /// Breeze and would otherwise take the fans from it.
    var readOnly = false
    /// The panel or a window that shows readings is on screen.
    private(set) var watched = false

    /// The pace of the engine and of the request to the helper.
    static let interval: TimeInterval = 2

    private let smc: SMC?
    private let reader: Reader?
    private var engine = Engine()
    private var engineAt: TimeInterval?
    private var timer: Timer?
    private var sleeping = false
    private let installedHelper = InstalledHelper()
    private var lastRequest: FanRequest?
    private var reading = false
    private var warned: Set<String> = []

    private init() {
        settings = BreezeSettings.load()
        smc = try? SMC()
        reader = smc.map { Reader(smc: $0) }
    }

    var status: Status {
        if smc == nil { return .noSMC }
        return settings.controlEnabled && helper.isUsable ? .controlling : .simulation
    }

    var presets: [Preset] {
        let minimum = Int(fans.map(\.minimum).min() ?? 2317), maximum = Int(fans.map(\.maximum).max() ?? 7826)
        return settings.presets(minimum: minimum, maximum: maximum)
    }

    func preset(_ id: String) -> Preset? {
        presets.first { $0.id == id }
    }

    /// The sensors this Mac has: the groups first, then every single key.
    var sensors: [String] {
        guard let catalog else { return Sensor.groups }
        return catalog.available
    }

    func start() {
        guard let smc, let reader else { return }
        fans = Fans(smc: smc).read()
        // The look through every key takes a second or two: off the main thread, once. The sensors asleep now join later,
        // as the reader sees them wake (`GrowingCatalog`).
        Task.detached(priority: .userInitiated) {
            let found = GrowingCatalog.discover(smc)
            reader.use(found)
            Reader.log(found)
            await MainActor.run {
                self.catalog = found.catalog
                self.sample()
            }
        }
        schedule()
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { FanController.shared.willSleep() }
        }
        center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { FanController.shared.didWake() }
        }
        // A window shown, hidden, covered, minimized, or the screen asleep: the pace follows.
        NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: nil,
                                               queue: .main) { _ in
            MainActor.assumeIsolated { FanController.shared.visibilityChanged() }
        }
    }

    /// Quitting: the fans go back to the system (the helper sees the request go).
    func stop() {
        timer?.invalidate()
        HelperRequest.remove()
        HistoryRecorder.shared.event("quit")
        HistoryRecorder.shared.flush()
    }

    private func willSleep() {
        sleeping = true
        HelperRequest.remove()
        HistoryRecorder.shared.event("sleep")
        lastRequest = nil
    }

    private func didWake() {
        sleeping = false
        HistoryRecorder.shared.event("wake")
        engine = Engine()
        engineAt = nil
        sample()
    }

    // MARK: Reading

    /// The identifier of the windows whose readings should be live: the panel, «Датчики», «Пресеты и условия».
    static let liveWindow = NSUserInterfaceItemIdentifier("breeze.live")

    /// Called when a window changes visibility, and by the panel when it opens or closes.
    func visibilityChanged() {
        let now = NSApp.windows.contains {
            $0.identifier == Self.liveWindow && $0.isVisible && $0.occlusionState.contains(.visible)
        }
        guard now != watched else { return }
        watched = now
        schedule()
        if now {
            // What was read while nothing showed it, at once.
            objectWillChange.send()
            speeds.show(fans)
            sample()
        }
    }

    private var pace: TimeInterval {
        watched ? settings.refresh.interval : Refresh.hiddenInterval
    }

    private func schedule() {
        guard smc != nil else { return }
        let pace = self.pace
        if let timer, timer.isValid, timer.timeInterval == pace { return }
        timer?.invalidate()
        let timer = Timer(timeInterval: pace, repeats: true) { _ in
            MainActor.assumeIsolated { FanController.shared.sample() }
        }
        timer.tolerance = pace * 0.1
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// One pass of the reader, off the main thread: the fan speeds always; the temperatures (a few hundred SMC keys and
    /// the HID sensors, some tens of milliseconds) when the SMC has renewed them or the pace is slow anyway.
    private func sample() {
        guard let reader, catalog != nil, !sleeping, !reading else { return }
        reading = true
        let followsSMC = watched && settings.refresh.followsSMC
        // The HID sensors every other reading: 2 s while shown, 4 s with nothing on screen.
        let hidInterval = 2 * (watched ? max(settings.refresh.interval, 1) : Refresh.hiddenInterval)
        Task.detached(priority: .utility) {
            let reading = reader.read(followingSMC: followsSMC, hidInterval: hidInterval)
            await MainActor.run { FanController.shared.apply(reading) }
        }
    }

    private func apply(_ reading: Reader.Reading) {
        self.reading = false
        guard !sleeping else { return }
        if watched { speeds.update(reading.speeds) }
        guard let full = reading.full else { return }
        if let grown = full.grown { catalog = grown }
        guard let catalog else { return }
        fans = full.fans
        var temperatures = catalog.summarize(full.values)
        var readings: [(info: SensorInfo, value: Double)] = []
        readings.reserveCapacity(full.values.count + full.hid.count)
        for (key, value) in full.values {
            let info = SensorInfo.smc(key)
            temperatures[info.id] = value
            readings.append((info, value))
        }
        for (info, value) in full.hid {
            temperatures[info.id] = value
            readings.append((info, value))
        }
        self.temperatures = temperatures
        monitor.record(readings, at: full.time)
        monitor.recordGroups(temperatures, at: full.time)
        checkWarnings()
        // The engine on its own pace, a little early rather than a whole pass late.
        if engineAt.map({ full.time - $0 >= Self.interval - 0.3 }) ?? true {
            tick()
        } else {
            changed()
        }
    }

    /// The readings are new: the views that show them redraw, if anything shows them.
    private func changed() {
        if watched { objectWillChange.send() }
    }

    // MARK: The engine

    /// One step of the engine on the latest readings; also when the settings change.
    func tick() {
        guard smc != nil, !sleeping else { return }
        let helper = installedHelper.check()
        // Set only when it changes: every set of a published value redraws every view of the controller.
        if helper != self.helper { self.helper = helper }
        readPower()
        guard catalog != nil, !fans.isEmpty else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let seconds = engineAt.map { min(max(now - $0, 0.5), 4) } ?? Self.interval
        engineAt = now
        let surroundings = Surroundings(temperatures: temperatures, onPower: onPower, batteryPercent: batteryPercent,
                                        runningApps: runningApps())
        let output = engine.step(settings: settings, surroundings: surroundings, fans: fans, seconds: seconds)
        if output.presetID != self.output?.presetID, self.output != nil, output.ruleID != nil {
            SoundEffects.play(.mark)
        }
        self.output = output
        send(output)
        HistoryRecorder.shared.step(self)
        changed()
    }

    /// A sensor that crosses its warning threshold sounds once; it may sound again after it has cooled 3 °C below.
    private func checkWarnings() {
        warnings = monitor.warnings(settings)
        let now = Set(warnings.map(\.id))
        if !now.subtracting(warned).isEmpty { SoundEffects.play(.failure) }
        warned = warned.union(now).filter { id in
            guard now.contains(id) else {
                guard let info = monitor.sensors[id], let threshold = Monitor.warning(for: info, in: settings),
                      let value = monitor.histories[id]?.current else { return false }
                return value > threshold - 3
            }
            return true
        }
    }

    private func send(_ output: EngineOutput) {
        guard !readOnly else { return }
        guard status == .controlling,
              let request = output.request(pid: getpid(), emergency: settings.emergency) else {
            if lastRequest != nil || FileManager.default.fileExists(atPath: Helper.requests + "/\(getuid())") {
                HelperRequest.remove()
            }
            lastRequest = nil
            return
        }
        // Written when it changes, renewed (touched) on every step: the helper drops a request that stops being renewed.
        HelperRequest.write(request)
        lastRequest = request
    }

    /// The apps a rule asks about that are running. Asking for every app's bundle identifier is a call to Launch
    /// Services for each, so only the ones the rules name are looked for, and only while the rules are on.
    private func runningApps() -> Set<String> {
        guard settings.rulesEnabled else { return [] }
        let wanted = Set(settings.rules.compactMap { rule -> String? in
            if case .appRunning(let bundleID, _) = rule.condition { return bundleID }
            return nil
        })
        guard !wanted.isEmpty else { return [] }
        return Set(wanted.filter { !NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty })
    }

    private func readPower() {
        let (onPower, batteryPercent) = Self.power()
        if onPower != self.onPower { self.onPower = onPower }
        if batteryPercent != self.batteryPercent { self.batteryPercent = batteryPercent }
    }

    private static func power() -> (onPower: Bool?, batteryPercent: Int?) {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else {
            return (nil, nil)
        }
        let providing = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String?
        let onPower = providing.map { $0 == kIOPMACPowerKey } ?? true
        var batteryPercent: Int?
        for source in list {
            guard let description = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                  description[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  let current = description[kIOPSCurrentCapacityKey] as? Int,
                  let maximum = description[kIOPSMaxCapacityKey] as? Int, maximum > 0 else { continue }
            batteryPercent = current * 100 / maximum
        }
        return (onPower, batteryPercent)
    }

    // MARK: The helper

    /// Switches controlling on or off. On without the helper: asks first, then installs it with the password.
    func setControl(_ on: Bool) {
        guard on else {
            settings.controlEnabled = false
            HelperRequest.remove()
            return
        }
        if helper.isUsable {
            settings.controlEnabled = true
            SoundEffects.play(.start)
            return
        }
        installHelper { ok in
            if ok { FanController.shared.settings.controlEnabled = true }
        }
    }

    func installHelper(_ done: @escaping @MainActor (Bool) -> Void = { _ in }) {
        guard !installing else { return }
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = L("Чтобы управлять вентиляторами, Breeze ставит помощника. macOS один раз спросит пароль администратора")
        alert.informativeText = L("Помощник работает от имени системы и пишет в SMC только обороты, которые просит Breeze. Если Breeze закрыт, завис или Mac уходит в сон, помощник возвращает вентиляторы системе")
        alert.addButton(withTitle: L("Продолжить"))
        alert.addButton(withTitle: L("Не сейчас"))
        guard alert.runModal() == .alertFirstButtonReturn else {
            done(false)
            return
        }
        guard let installer = HelperInstaller.forThisApp() else {
            fail(L("Эта копия Breeze подписана без сертификата, поэтому ее помощника нельзя проверить. Соберите Breeze с сертификатом tihomirov-nick"))
            done(false)
            return
        }
        installing = true
        let prompt = L("Breeze ставит помощника для управления вентиляторами")
        Task.detached(priority: .userInitiated) {
            let outcome = installer.install(prompt: prompt)
            await MainActor.run {
                let controller = FanController.shared
                controller.installing = false
                controller.installedHelper.forget()
                controller.tick()
                switch outcome {
                case .installed:
                    SoundEffects.play(.success)
                    done(true)
                case .cancelled:
                    done(false)
                case .failed(let reason):
                    controller.fail(L("Помощник не установился: %@", reason))
                    done(false)
                }
            }
        }
    }

    func uninstallHelper() {
        guard !installing else { return }
        let installer = HelperInstaller.forThisApp() ?? HelperInstaller.anyCopy()
        installing = true
        settings.controlEnabled = false
        HelperRequest.remove()
        let prompt = L("Breeze удаляет своего помощника")
        Task.detached(priority: .userInitiated) {
            let outcome = installer.uninstall(prompt: prompt)
            await MainActor.run {
                let controller = FanController.shared
                controller.installing = false
                controller.installedHelper.forget()
                controller.tick()
                if case .installed = outcome { SoundEffects.play(.delete) }
            }
        }
    }

    private func fail(_ message: String) {
        SoundEffects.play(.failure)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = message
        alert.runModal()
    }
}

extension HelperInstaller {
    /// An installer good for removing only: removal checks no signature.
    static func anyCopy() -> HelperInstaller {
        HelperInstaller(source: Bundle.main.bundleURL.appendingPathComponent(Helper.bundledPath), requirement: "")
    }
}

/// Whether the installed helper is of this version. Cheap to ask often: the helper is run for its version only when its
/// file has changed since the last look.
@MainActor
private final class InstalledHelper {
    private var seen: (file: [Int]?, version: Int?)?

    func check() -> FanController.HelperState {
        let file = Self.identity(Helper.executable)
        if seen == nil || file != seen?.file {
            seen = (file, file == nil ? nil : HelperInstaller.installedVersion())
        }
        guard let version = seen?.version, FileManager.default.fileExists(atPath: Helper.launchDaemon),
              FileManager.default.fileExists(atPath: Helper.requests) else { return .missing }
        return version == Helper.version ? .installed : .outdated(usable: Helper.isUsable(version))
    }

    func forget() {
        seen = nil
    }

    private static func identity(_ path: String) -> [Int]? {
        var info = stat()
        guard stat(path, &info) == 0 else { return nil }
        return [Int(info.st_ino), info.st_ctimespec.tv_sec, info.st_ctimespec.tv_nsec, Int(info.st_size)]
    }
}
