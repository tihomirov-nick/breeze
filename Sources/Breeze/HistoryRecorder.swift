import AppKit
import BreezeCore
import BreezeHelperCore
import Darwin
import IOKit

/// Writes the history of the Mac for «Аналитика» (`AnalyticsStore`), on the engine's step: a sample every 10 s, every
/// sensor every minute, events as they happen. What the controller already knows is taken on the main thread; the
/// rest (the load of the CPU and the GPU, the power, the busiest processes) and the writing happen on a queue of its
/// own. Nothing leaves the Mac.
@MainActor
final class HistoryRecorder {
    static let shared = HistoryRecorder()

    /// ~/Library/Application Support/Breeze/History.sqlite
    nonisolated static let url: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Breeze", isDirectory: true).appendingPathComponent("History.sqlite")
    }()

    /// Off for `--render-previews`, whose readings are not the Mac's history.
    var recording = true
    private let queue = DispatchQueue(label: "com.breeze.app.history", qos: .utility)
    private let worker = Worker()
    private var sampleAt = 0.0
    private var sensorsAt = 0.0
    private var last: (preset: String?, rule: String?, emergency: Bool, controlling: Bool, onPower: Bool?)?

    /// One step of the engine: the changes as events, and a sample when its time has come.
    func step(_ controller: FanController) {
        let settings = controller.settings
        guard recording, settings.analytics, let output = controller.output else { return }
        let now = Date().timeIntervalSince1970
        noteChanges(controller, output: output)
        guard now - sampleAt >= AnalyticsStore.interval - 1 else { return }
        sampleAt = now

        var sample = AnalyticsSample(time: now.rounded())
        let t = controller.temperatures
        sample.cpu = t[Sensor.cpu]
        sample.cpuMax = t[Sensor.cpuHottest]
        sample.gpu = t[Sensor.gpu]
        sample.gpuMax = t[Sensor.gpuHottest]
        sample.ssd = t[Sensor.ssd]
        sample.battery = t[Sensor.battery]
        for (part, history) in controller.monitor.parts { sample.parts[part.rawValue] = history.current }
        sample.fans = controller.fans.map(\.rpm)
        sample.targets = controller.fans.indices.map { i in
            guard i < output.targets.count, case .rpm(let rpm) = output.targets[i] else { return nil }
            return rpm
        }
        sample.modes = controller.fans.indices.map { Self.mode(controller, output: output, fan: $0) }
        sample.preset = controller.preset(output.presetID)?.title ?? output.presetID
        sample.rule = output.ruleID.flatMap { id in settings.rules.first { $0.id == id } }.map { Names.condition($0.condition) }
        sample.emergency = output.emergency
        sample.onPower = controller.onPower
        sample.batteryPercent = controller.batteryPercent
        sample.app = NSWorkspace.shared.frontmostApplication?.localizedName

        var sensors: [(id: String, title: String, value: Double)]?
        if now - sensorsAt >= AnalyticsStore.sensorsInterval - 1 {
            sensorsAt = now
            sensors = controller.monitor.histories.compactMap { id, history in
                controller.monitor.sensors[id].map { (id, $0.title == $0.code ? $0.code : "\($0.title) \($0.code)", history.current) }
            }
        }
        let days = settings.analyticsDays
        let worker = self.worker
        queue.async {
            worker.write(sample, sensors: sensors, days: days)
        }
    }

    /// The mode of a fan as the history keeps it.
    static func mode(_ controller: FanController, output: EngineOutput, fan i: Int) -> String {
        if output.emergency { return "emergency" }
        guard i < output.targets.count, case .rpm = output.targets[i] else {
            return i < controller.fans.count && controller.fans[i].forced ? "held" : "system"
        }
        return controller.status == .controlling ? "manual" : "simulation"
    }

    private func noteChanges(_ controller: FanController, output: EngineOutput) {
        let now = (preset: controller.preset(output.presetID)?.title ?? output.presetID,
                   rule: output.ruleID.flatMap { id in controller.settings.rules.first { $0.id == id } }
                       .map { Names.condition($0.condition) },
                   emergency: output.emergency, controlling: controller.status == .controlling,
                   onPower: controller.onPower)
        defer { last = now }
        guard let last else {
            event("start", "Breeze \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")")
            return
        }
        if now.preset != last.preset { event("preset", now.preset) }
        if now.rule != last.rule { event("rule", now.rule ?? "—") }
        if now.emergency != last.emergency { event(now.emergency ? "emergency" : "emergency_end") }
        if now.controlling != last.controlling { event(now.controlling ? "control_on" : "control_off") }
        if now.onPower != last.onPower, let power = now.onPower { event(power ? "power_adapter" : "power_battery") }
    }

    /// An event at once: sleep, wake, a preset, an emergency…
    func event(_ kind: String, _ detail: String? = nil) {
        guard recording, FanController.shared.settings.analytics else { return }
        let time = Date().timeIntervalSince1970
        let worker = self.worker
        queue.async { worker.event(kind, detail, at: time) }
    }

    /// Waits until everything asked is written: at quit.
    func flush() {
        queue.sync {}
    }

    /// Runs `work` with the store on the queue, then `done` on the main thread.
    func perform<T: Sendable>(_ work: @escaping @Sendable (AnalyticsStore) throws -> T,
                              done: @escaping @MainActor @Sendable (T?) -> Void) {
        let worker = self.worker
        queue.async {
            let result = worker.store.flatMap { try? work($0) }
            DispatchQueue.main.async { done(result) }
        }
    }
}

/// The part of the recorder that lives on its queue: the store and what is measured there.
private final class Worker: @unchecked Sendable {
    private var opened = false
    private var _store: AnalyticsStore?
    private let system = SystemLoad()
    private var prunedAt = 0.0

    var store: AnalyticsStore? {
        if !opened {
            opened = true
            _store = try? AnalyticsStore(url: HistoryRecorder.url)
        }
        return _store
    }

    func write(_ sample: AnalyticsSample, sensors: [(id: String, title: String, value: Double)]?, days: Int) {
        guard let store else { return }
        var sample = sample
        sample.cpuLoad = system.cpuLoad()
        sample.gpuLoad = SystemLoad.gpuLoad()
        sample.power = SystemLoad.power()
        sample.processes = system.busiest()
        try? store.record(sample)
        if let sensors { try? store.recordSensors(sensors, at: sample.time) }
        // Once a day, and at the first sample: the old history goes.
        if sample.time - prunedAt > 86400 {
            prunedAt = sample.time
            try? store.prune(days: days, now: sample.time)
        }
    }

    func event(_ kind: String, _ detail: String?, at time: Double) {
        try? store?.event(kind, detail, at: time)
    }
}

/// The load of the Mac between two looks: the CPU from the kernel's tick counters, the processes from their CPU time
/// (only this user's: the system's own, run as root, are not open to Breeze), the GPU and the power from IOKit.
final class SystemLoad {
    private var ticks: (busy: UInt64, total: UInt64)?
    private var cpuTimes: [pid_t: UInt64] = [:]
    private var names: [pid_t: String] = [:]
    private var lookedAt: UInt64?

    /// Busy share of all cores since the last call, %.
    func cpuLoad() -> Double? {
        var count: natural_t = 0
        var info: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0
        guard host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &count, &info, &infoCount) == KERN_SUCCESS,
              let info else { return nil }
        defer { vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), vm_size_t(Int(infoCount) * MemoryLayout<integer_t>.stride)) }
        var busy: UInt64 = 0, total: UInt64 = 0
        for cpu in 0 ..< Int(count) {
            let base = cpu * Int(CPU_STATE_MAX)
            let user = UInt64(info[base + Int(CPU_STATE_USER)]), system = UInt64(info[base + Int(CPU_STATE_SYSTEM)])
            let nice = UInt64(info[base + Int(CPU_STATE_NICE)]), idle = UInt64(info[base + Int(CPU_STATE_IDLE)])
            busy += user + system + nice
            total += user + system + nice + idle
        }
        defer { ticks = (busy, total) }
        guard let last = ticks, total > last.total else { return nil }
        return Double(busy - last.busy) / Double(total - last.total) * 100
    }

    /// The busiest processes since the last call, by name (the helpers of one app add up), % of one core, the top 5
    /// above 1 %.
    func busiest(limit: Int = 5) -> [(name: String, cpu: Double)] {
        let now = mach_absolute_time()
        var pids = [pid_t](repeating: 0, count: 4096)
        let found = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size)))
        guard found > 0 else { return [] }
        var times: [pid_t: UInt64] = [:]
        var byName: [String: UInt64] = [:]
        for pid in pids.prefix(found) where pid > 0 {
            var usage = rusage_info_v2()
            let ok = withUnsafeMutablePointer(to: &usage) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V2, $0) }
            }
            guard ok == 0 else { continue }
            let time = usage.ri_user_time + usage.ri_system_time
            times[pid] = time
            guard let before = cpuTimes[pid], time > before else { continue }
            byName[name(pid), default: 0] += time - before
        }
        names = names.filter { times[$0.key] != nil }
        cpuTimes = times
        defer { lookedAt = now }
        guard let lookedAt, now > lookedAt else { return [] }
        let span = Double(now - lookedAt)
        return byName.map { (name: $0.key, cpu: Double($0.value) / span * 100) }
            .filter { $0.cpu >= 1 }
            .sorted { $0.cpu > $1.cpu }
            .prefix(limit)
            .map { (name: $0.name, cpu: ($0.cpu * 10).rounded() / 10) }
    }

    private func name(_ pid: pid_t) -> String {
        if let known = names[pid] { return known }
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let name: String
        if proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 {
            name = URL(fileURLWithPath: String(cString: buffer)).lastPathComponent
        } else {
            var short = [CChar](repeating: 0, count: 64)
            proc_name(pid, &short, UInt32(short.count))
            name = String(cString: short)
        }
        names[pid] = name
        return name
    }

    /// The busy share of the GPU now, %.
    static func gpuLoad() -> Double? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }
        var result: Double?
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            if let stats = IORegistryEntryCreateCFProperty(service, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? [String: Any], let busy = stats["Device Utilization %"] as? NSNumber {
                result = max(result ?? 0, busy.doubleValue)
            }
        }
        return result
    }

    /// What the whole Mac draws now, W: the battery's power telemetry, else the battery's own current.
    static func power() -> Double? {
        let battery = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard battery != 0 else { return nil }
        defer { IOObjectRelease(battery) }
        func value(_ key: String) -> Any? {
            IORegistryEntryCreateCFProperty(battery, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
        }
        if let telemetry = value("PowerTelemetryData") as? [String: Any], let load = telemetry["SystemLoad"] as? NSNumber,
           load.doubleValue > 0 {
            return (load.doubleValue / 100).rounded() / 10
        }
        if let volts = value("Voltage") as? NSNumber, let amps = value("Amperage") as? NSNumber, amps.intValue < 0 {
            return (volts.doubleValue * -amps.doubleValue / 1e5).rounded() / 10
        }
        return nil
    }
}
