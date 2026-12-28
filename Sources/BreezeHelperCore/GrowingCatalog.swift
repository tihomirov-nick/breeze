import Foundation

/// The temperature keys of this Mac, found while Breeze and its helper run rather than once at
/// their start. The parts of the chip that
/// sleep at that moment (idle cores, the GPU) give values no thermometer would, such as 0, so one look misses their
/// keys: on an M4 Pro 232 to 283 sensors of 334 were found on a cool Mac. A key that gives no believable value yet
/// waits here and joins the catalog with its first believable one. A key that joined stays; its unbelievable values
/// are left out of the readings (`Sensor.plausible`), so a part asleep never spoils an average.
///
/// Some keys wait forever: the SMC keeps them at a constant for parts the Mac lacks (24 on an M4 Pro).
public struct GrowingCatalog: Sendable, Equatable {
    public private(set) var catalog: SensorCatalog
    /// The keys that have not given a believable value yet, sorted.
    public private(set) var waiting: [String]
    private var askedAt: TimeInterval = -.infinity

    /// How often the waiting keys outside every group are read. The presets do not follow them, and the ones that wait
    /// forever are among them. The waiting keys of a group (the cores, the GPU…) are read on every pass.
    public static let interval: TimeInterval = 10

    /// `keys`: every numeric temperature key of the Mac; `values`: what they gave at first.
    public init(keys: [String], values: [String: Double]) {
        catalog = SensorCatalog(keys: [])
        waiting = Set(keys).sorted()
        admit(values)
    }

    /// The waiting keys to read on the pass at `time` (seconds of uptime).
    public mutating func due(at time: TimeInterval) -> [String] {
        guard !waiting.isEmpty else { return [] }
        if time - askedAt >= Self.interval {
            askedAt = time
            return waiting
        }
        return waiting.filter(Self.isInGroup)
    }

    /// The waiting keys with a believable value in `values` join the catalog. Returns the ones that joined.
    @discardableResult
    public mutating func admit(_ values: [String: Double]) -> [String] {
        let joined = waiting.filter { values[$0].map(Sensor.plausible) ?? false }
        guard !joined.isEmpty else { return [] }
        let new = Set(joined)
        waiting.removeAll(where: new.contains)
        catalog = SensorCatalog(keys: (catalog.keys + joined).sorted())
        return joined
    }

    /// One pass over the waiting keys that are due: `read` gives what they say now. The ones awake join the catalog, and
    /// their values go into `values` at once, so an average never counts fewer sensors than are awake. Returns the ones
    /// that joined.
    public mutating func wake(at time: TimeInterval, into values: inout [String: Double],
                              read: ([String]) -> [String: Double]) -> [String] {
        let due = self.due(at: time)
        guard !due.isEmpty else { return [] }
        let found = read(due)
        let joined = admit(found)
        for key in joined { values[key] = found[key] }
        return joined
    }

    private static func isInGroup(_ key: String) -> Bool {
        !SensorCatalog(keys: [key]).groups.isEmpty
    }

    /// A look through every key of the SMC: a second or two.
    public static func discover(_ smc: SMC) -> GrowingCatalog {
        let keys = smc.allKeys().filter { key in
            guard key.hasPrefix("T") else { return false }
            // A key the SMC does not describe now may be described later: it waits too.
            guard let info = try? smc.info(key) else { return true }
            return ["flt ", "sp78", "fpe2"].contains(info.type)
        }
        var values: [String: Double] = [:]
        for key in keys { values[key] = smc.number(key) }
        return GrowingCatalog(keys: keys, values: values)
    }
}

/// The temperatures the helper guards the Mac by, once a second: every awake sensor of the groups, whenever it woke.
/// The helper starts with the Mac, when most cores may be asleep, and runs for weeks.
public struct SensorWatch: Sendable {
    public private(set) var growing: GrowingCatalog

    public init(_ growing: GrowingCatalog) {
        self.growing = growing
    }

    /// The groups' temperatures and the keys that woke on this pass; `number` reads one key.
    public mutating func read(at time: TimeInterval, _ number: (String) -> Double?) -> (temperatures: [String: Double], woke: [String]) {
        var values: [String: Double] = [:]
        for key in Set(growing.catalog.groups.values.joined()) {
            if let value = number(key), Sensor.plausible(value) { values[key] = value }
        }
        let woke = growing.wake(at: time, into: &values) { due in
            due.reduce(into: [:]) { $0[$1] = number($1) }
        }
        return (growing.catalog.summarize(values), woke)
    }
}
