import BreezeCore
import BreezeHelperCore
import Foundation
import os

/// Takes the readings off the main thread for `FanController`. What it costs on an M4 Pro: each SMC key is one call
/// into the driver, about 15 µs of CPU and 150 µs of waiting; the 285 temperature keys together some 4 ms of CPU, the
/// 49 HID sensors some 2.5 ms. The SMC renews its temperatures once a second and the fan speeds every 0.2 s, so the
/// fan speeds are cheap to read often, and the temperatures are worth reading only after a renewal: one key (the
/// sentinel) tells when that happened.
final class Reader: @unchecked Sendable {
    struct Full {
        /// Seconds of uptime when the reading began.
        var time: TimeInterval
        var fans: [FanState]
        var values: [String: Double]
        var hid: [(info: SensorInfo, value: Double)]
        /// The catalog, when sensors asleep until now have joined it on this reading.
        var grown: SensorCatalog?
    }

    struct Reading {
        /// The speed of each fan now, RPM.
        var speeds: [Double]
        /// The temperatures and the whole fans, when it was their turn.
        var full: Full?
    }

    private let smc: SMC
    private let hid = HIDTemperatures()
    private let speedKeys: [SMC.Resolved]
    private let lock = NSLock()
    private var growing: GrowingCatalog?
    private var keys: [SMC.Resolved] = []
    private var sentinel: SMC.Resolved?
    private var sentinelValue: Double?
    private var fullAt: TimeInterval = -.infinity
    private var hidValues: [(info: SensorInfo, value: Double)] = []
    private var hidAt: TimeInterval = -.infinity
    /// The HID sensors cost five times an SMC key each (a message to the HID server): they are read every
    /// `hidInterval` at most, every other reading of the SMC keys.
    static let hidInterval: TimeInterval = 1.9

    init(smc: SMC) {
        self.smc = smc
        speedKeys = (0 ..< min(Fans(smc: smc).count, 8)).compactMap { smc.resolve("F\($0)Ac") }
    }

    func use(_ growing: GrowingCatalog) {
        lock.lock()
        defer { lock.unlock() }
        self.growing = growing
        follow(growing.catalog)
    }

    private func follow(_ catalog: SensorCatalog) {
        keys = catalog.keys.compactMap(smc.resolve)
        sentinel = (catalog.groups[Sensor.cpu]?.first ?? catalog.keys.first).flatMap(smc.resolve)
    }

    /// One pass. `followingSMC`: the temperatures only once the sentinel has changed (at least 0.8 s after the last
    /// reading: some keys change twice within a second now and then; at most 1.5 s), otherwise every time.
    func read(followingSMC: Bool, hidInterval: TimeInterval = Reader.hidInterval) -> Reading {
        lock.lock()
        defer { lock.unlock() }
        let now = ProcessInfo.processInfo.systemUptime
        let since = now - fullAt
        let checkSentinel = followingSMC && since >= 0.8 && since < 1.5 && sentinel != nil
        let quick = smc.numbers(checkSentinel ? speedKeys + [sentinel!] : speedKeys)
        let speeds = quick.prefix(speedKeys.count).map { max($0 ?? 0, 0) }
        if followingSMC {
            if since < 0.8 { return Reading(speeds: speeds, full: nil) }
            if checkSentinel, quick.last! == sentinelValue { return Reading(speeds: speeds, full: nil) }
        }
        let fans = Fans(smc: smc).read()
        var values: [String: Double] = [:]
        values.reserveCapacity(keys.count)
        for (key, value) in zip(keys, smc.numbers(keys)) {
            if let value, Sensor.plausible(value) { values[key.key] = value }
        }
        let grown = wake(at: now, into: &values)
        sentinelValue = sentinel.flatMap { values[$0.key] }
        fullAt = now
        if now - hidAt >= hidInterval - 0.3 {
            hidValues = hid?.read() ?? []
            hidAt = now
        }
        let full = Full(time: now, fans: fans, values: values, hid: hidValues, grown: grown)
        return Reading(speeds: fans.isEmpty ? speeds : fans.map(\.rpm), full: full)
    }

    /// Reads the keys that gave nothing believable so far (`GrowingCatalog.wake`). Returns the new catalog, if it grew.
    private func wake(at now: TimeInterval, into values: inout [String: Double]) -> SensorCatalog? {
        guard var growing = self.growing else { return nil }
        let joined = growing.wake(at: now, into: &values) { due in
            let keys = due.compactMap(smc.resolve)
            return zip(keys, smc.numbers(keys)).reduce(into: [:]) { $0[$1.0.key] = $1.1 }
        }
        self.growing = growing
        guard !joined.isEmpty else { return nil }
        follow(growing.catalog)
        Self.log(growing, joined: joined)
        return growing.catalog
    }

    private static let logger = Logger(subsystem: "com.breeze.app", category: "sensors")

    /// `log show --last 10m --predicate 'subsystem == "com.breeze.app"'` tells how the catalog filled.
    static func log(_ growing: GrowingCatalog, joined: [String]? = nil) {
        let groups = growing.catalog.available.map { "\($0) \(growing.catalog.groups[$0]!.count)" }.joined(separator: ", ")
        logger.notice("""
            \(joined.map { "woke \($0.count) (\($0.prefix(8).joined(separator: " ")))" } ?? "start", privacy: .public): \
            \(growing.catalog.keys.count) SMC keys, \(growing.waiting.count) waiting; \(groups, privacy: .public)
            """)
    }
}

/// The fan speeds as the panel shows them. The SMC renews them five times a second and they tremble by some tens of
/// RPM: each new value is smoothed over a third of a second, and the number shown (rounded to 10) moves only when the
/// smoothed speed has gone `hysteresis` away from it, so a steady fan shows a steady number.
@MainActor
final class FanSpeeds: ObservableObject {
    @Published private(set) var rpm: [Double] = []
    private var raw: [Double] = []
    private var smoothed: [Double] = []
    private var at: TimeInterval?
    static let smoothing: TimeInterval = 0.3
    static let hysteresis = 15.0

    func update(_ raw: [Double]) {
        // The same reading again (polled faster than the SMC renews it): nothing new to draw.
        guard raw != self.raw else { return }
        self.raw = raw
        let now = ProcessInfo.processInfo.systemUptime
        if let at, smoothed.count == raw.count {
            let k = 1 - exp(-(now - at) / Self.smoothing)
            smoothed = zip(smoothed, raw).map { $0 + ($1 - $0) * k }
        } else {
            smoothed = raw
        }
        at = now
        guard smoothed.count == rpm.count else {
            rpm = smoothed.map { ($0 / 10).rounded() * 10 }
            return
        }
        let shown = zip(smoothed, rpm).map { abs($0 - $1) >= Self.hysteresis ? ($0 / 10).rounded() * 10 : $1 }
        if shown != rpm { rpm = shown }
    }

    /// Starts again from these fans, when a window opens after a while.
    func show(_ fans: [FanState]) {
        at = nil
        raw = []
        rpm = []
        update(fans.map(\.rpm))
    }

    func rpm(_ index: Int, or fallback: Double) -> Double {
        index < rpm.count ? rpm[index] : fallback
    }
}
