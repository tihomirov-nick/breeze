import BreezeCore
import BreezeHelperCore
import Foundation

extension CommandLine {
    /// `Breeze --sensors`: the fans and every sensor Breeze finds, as it reads them.
    static func printSensors() {
        guard let smc = try? SMC() else {
            print("the SMC cannot be opened")
            return
        }
        let fans = Fans(smc: smc)
        print("fans: \(fans.count), unlock key Ftst: \(fans.hasTestMode ? (fans.testMode ? "1" : "0") : "none")")
        for fan in fans.read() {
            print(String(format: "  %@ (F%dAc): %.0f rpm, range %.0f–%.0f, target %.0f, %@", Names.fan(fan.index), fan.index,
                         fan.rpm, fan.minimum, fan.maximum, fan.target, fan.forced ? "forced" : "system"))
        }
        let growing = GrowingCatalog.discover(smc)
        let catalog = growing.catalog
        let values = catalog.read(smc)
        print("sensors:")
        for id in catalog.available {
            print(String(format: "  %-28@ %5.1f °C  (%d keys: %@)", Names.sensor(id) as NSString, values[id] ?? .nan,
                         catalog.groups[id]?.count ?? 0, (catalog.groups[id] ?? []).prefix(6).joined(separator: " ")))
        }
        var all: [(info: SensorInfo, value: Double)] = catalog.keys.compactMap { key in
            smc.number(key).map { (SensorInfo.smc(key), $0) }
        }
        all += HIDTemperatures()?.read() ?? []
        print("every sensor: \(all.count) (SMC \(catalog.keys.count), HID \(all.count - catalog.keys.count))")
        print("no believable value now: \(growing.waiting.count) (\(growing.waiting.joined(separator: " ")))")
        for part in Part.allCases {
            let members = all.filter { $0.info.part == part }.sorted { $0.value > $1.value }
            guard !members.isEmpty else { continue }
            print(String(format: "  %@: %d, hottest %.1f °C", part.title, members.count, members[0].value))
            for (info, value) in members.prefix(4) {
                print(String(format: "      %-32@ %-16@ %5.1f", info.title as NSString, info.code as NSString, value))
            }
        }
    }

    /// `Breeze --simulate`: the demo scenario through the engine with a few settings, as a table.
    static func printSimulation() {
        var gentle = BreezeSettings(presetID: Preset.gentleID)
        gentle.emergency = 95
        var rules = BreezeSettings(presetID: Preset.quietID,
                                   rules: [Rule(condition: .appRunning(bundleID: "com.example.game", name: "Game"),
                                                presetID: Preset.fullID),
                                           Rule(condition: .temperatureAbove(sensor: Sensor.cpu, celsius: 75),
                                                presetID: Preset.gentleID),
                                           Rule(condition: .onBattery, presetID: Preset.systemID)],
                                   rulesEnabled: true)
        rules.emergency = 100
        for (title, settings) in [("«Щадящий», emergency 95 °C", gentle), ("rules: game → Максимум, CPU ≥ 75 → Щадящий, battery → Система, else Тихий", rules)] {
            print("== \(title)")
            print("   t    CPU   GPU  power  preset      left        right       emergency")
            var simulation = Simulation(settings: settings)
            for (i, surroundings) in Simulation.demoScenario().enumerated() {
                let step = simulation.step(surroundings)
                guard i % 3 == 0 else { continue }
                let targets = step.output.targets.map { target -> String in
                    switch target {
                    case .system: return "system"
                    case .rpm(let rpm): return "\(rpm)"
                    }
                }
                let preset = Preset.builtIns().first { $0.id == step.output.presetID }?.name ?? step.output.presetID
                print(String(format: "%4.0fs  %4.0f  %4.0f  %@  %-10@  %-6@ %4.0f  %-6@ %4.0f  %@", step.seconds,
                             surroundings.temperatures[Sensor.cpu] ?? 0, surroundings.temperatures[Sensor.gpu] ?? 0,
                             surroundings.onPower == true ? "AC " : "bat", preset as NSString,
                             targets[0] as NSString, step.fans[0].rpm, targets[1] as NSString, step.fans[1].rpm,
                             step.output.emergency ? "EMERGENCY" : ""))
            }
        }
    }

    /// `Breeze.app/Contents/MacOS/Breeze --install-helper`: installs the helper the way the switch in Settings does,
    /// with the password dialog of macOS. Only from the signed app bundle.
    static func installHelper() {
        guard let installer = HelperInstaller.forThisApp() else {
            print("this copy is not signed with a certificate: run the one in build/Breeze.app")
            return
        }
        print("waiting for the password dialog…")
        switch installer.install(prompt: L("Breeze ставит помощника для управления вентиляторами")) {
        case .installed: print("installed, version \(HelperInstaller.installedVersion().map(String.init) ?? "?")")
        case .cancelled: print("cancelled")
        case .failed(let reason): print("failed: \(reason)")
        }
    }

    /// `Breeze.app/Contents/MacOS/Breeze --fan-test <fan> <rpm> <seconds>`: asks the installed helper for one fan at one
    /// speed (the other fans stay the system's, the emergency threshold 105 °C, the helper's highest), prints the fans every two seconds, then
    /// takes the request back and shows that the fans are the system's again. Only from the app bundle: the helper
    /// believes requests of a Breeze.app alone.
    static func fanTest(fan: Int, rpm: Int, seconds: Int) {
        guard let smc = try? SMC() else { return print("no SMC") }
        let fans = Fans(smc: smc)
        func show(_ label: String) {
            let states = fans.read().map { String(format: "F%d %.0f rpm (target %.0f, %@)", $0.index, $0.rpm, $0.target, $0.forced ? "forced" : "system") }
            print(String(format: "%@  Ftst=%@  %@", label, fans.testMode ? "1" : "0", states.joined(separator: "  ")))
        }
        let targets = (0 ..< fans.count).map { $0 == fan ? FanTarget.rpm(rpm) : .system }
        let request = FanRequest(pid: getpid(), emergency: 105, targets: targets)
        show("before")
        guard HelperRequest.write(request) else { return print("no helper: the folder of requests is missing") }
        var elapsed = 0
        while elapsed < seconds {
            sleep(2)
            elapsed += 2
            HelperRequest.write(request)
            show(String(format: "%3ds", elapsed))
        }
        HelperRequest.remove()
        for t in [2, 4, 6] {
            sleep(2)
            show("released +\(t)s")
        }
    }

    /// `Breeze --benchmark`: what one reading costs (wall time and CPU time of the process, kernel included) and how
    /// often the SMC renews its values. Found on an M4 Pro: a temperature key about 0.2 ms of waiting and 0.02 ms of CPU
    /// on a performance core (four times that on an efficiency core, where the reader of the app runs), an HID sensor
    /// five times a key; temperatures renew once a second, fan speeds every 0.2 s.
    static func benchmark() {
        guard let smc = try? SMC() else { return print("no SMC") }
        let catalog = SensorCatalog.discover(smc)
        let hid = HIDTemperatures()
        func cpu() -> Double {
            var usage = rusage()
            getrusage(RUSAGE_SELF, &usage)
            return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) * 1000
                + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1000
        }
        func time(_ label: String, _ runs: Int = 20, _ work: () -> Void) {
            let start = DispatchTime.now().uptimeNanoseconds, used = cpu()
            for _ in 0 ..< runs { work() }
            let ms = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6 / Double(runs)
            print(String(format: "%-34@ %7.2f ms, CPU %6.2f ms", label as NSString, ms, (cpu() - used) / Double(runs)))
        }
        let keys = catalog.keys.compactMap(smc.resolve)
        time("SMC temperature keys (\(keys.count))") { _ = smc.numbers(keys) }
        time("HID sensors") { _ = hid?.read() }
        time("fans") { _ = Fans(smc: smc).read() }
        let load = SystemLoad()
        _ = load.busiest()
        _ = load.cpuLoad()
        let spin = Date().addingTimeInterval(1)
        var x = 0.0
        while Date() < spin { x += sin(x) }
        print(String(format: "busiest after 1 s of spinning one core (Breeze should be ~100): %@, CPU %.0f %%, GPU %.0f %%, power %.1f W",
                     load.busiest().map { "\($0.name) \($0.cpu)" }.joined(separator: ", "), load.cpuLoad() ?? -1,
                     SystemLoad.gpuLoad() ?? -1, SystemLoad.power() ?? -1, x > 0 ? 0 : 1))
        time("history: load, GPU, power, processes") {
            _ = load.cpuLoad()
            _ = SystemLoad.gpuLoad()
            _ = SystemLoad.power()
            _ = load.busiest()
        }
        time("helper's pass, a catalog of one look", 40) { _ = catalog.read(smc) }
        var watch = SensorWatch(.discover(smc)), second = 0.0
        time("helper's pass, a growing catalog", 40) {
            _ = watch.read(at: second, smc.number)
            second += 1
        }
        let reader = Reader(smc: smc)
        reader.use(GrowingCatalog.discover(smc))
        var full = 0
        time("reader, live pace, 5 s", 1) {
            for _ in 0 ..< 50 {
                if reader.read(followingSMC: true).full != nil { full += 1 }
                usleep(100_000)
            }
        }
        print("  temperatures read \(full) times in 5 s")
        for key in [catalog.groups[Sensor.cpu]?.first, catalog.groups[Sensor.gpu]?.first, "TH0x", "F0Ac"].compactMap({ $0 }) {
            var last: Double?, changes = 0
            for _ in 0 ..< 300 {
                let value = smc.number(key)
                if value != last { changes += 1 }
                last = value
                usleep(10_000)
            }
            print("  \(key) changed \(changes - 1) times in 3 s")
        }
    }
}
