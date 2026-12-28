import Foundation

/// The temperatures Breeze works with. The SMC of an Apple silicon Mac has hundreds of temperature keys with no names;
/// Breeze groups the ones whose meaning is known into a few sensors a person can choose: the CPU cores (their average
/// and the hottest), the GPU, the SSD, the battery, Wi-Fi and the palm rest. Any single key can be chosen too, as
/// `smc:KEY`. The groups are found on each Mac by looking at its keys, so a group the Mac lacks is simply not offered.
public enum Sensor {
    public static let cpu = "cpu"
    public static let cpuHottest = "cpu.max"
    public static let gpu = "gpu"
    public static let gpuHottest = "gpu.max"
    public static let ssd = "ssd"
    public static let battery = "battery"
    public static let wifi = "wifi"
    public static let palmRest = "palm"

    /// The groups in the order they are shown.
    public static let groups = [cpu, cpuHottest, gpu, gpuHottest, ssd, battery, wifi, palmRest]

    /// The sensors the emergency guard watches: whichever of them is hotter counts.
    public static let guarded = [cpu, gpu]

    /// A single SMC key as a sensor.
    public static func raw(_ key: String) -> String { "smc:" + key }

    public static func rawKey(_ id: String) -> String? {
        id.hasPrefix("smc:") && id.count == 8 ? String(id.dropFirst(4)) : nil
    }

    enum Aggregate { case average, maximum }

    static func aggregate(of group: String) -> Aggregate {
        [cpuHottest, gpuHottest, ssd, battery].contains(group) ? .maximum : .average
    }

    /// Whether `key` belongs to `group`. Apple silicon: Tp and Te with a digit are the cores (Tpx… and Tex… are
    /// summaries the SMC makes itself), Tg with a digit the GPU, THn the SSD, TBnT the battery cells. Intel: TCnC are
    /// the cores, TGnP and TGnD the GPU.
    static func key(_ key: String, isIn group: String) -> Bool {
        let c = Array(key)
        guard c.count == 4, c[0] == "T" else { return false }
        let digit = c[2].isNumber
        switch group {
        case cpu, cpuHottest:
            return ((c[1] == "p" || c[1] == "e") && digit) || (c[1] == "C" && digit && c[3] == "C")
        case gpu, gpuHottest:
            return (c[1] == "g" && digit) || (c[1] == "G" && digit && (c[3] == "P" || c[3] == "D"))
        case ssd:
            return c[1] == "H" && digit
        case battery:
            return c[1] == "B" && digit && c[3] == "T"
        case wifi:
            return key == "TW0P"
        case palmRest:
            return key == "Ts0P"
        default:
            return false
        }
    }

    /// A believable temperature, °C: the SMC keeps some keys at 0 or at a constant for parts the Mac lacks.
    public static func plausible(_ value: Double) -> Bool {
        value > 10 && value < 130
    }
}

/// The temperature keys of this Mac and how they group. Found once: a look through every SMC key takes a second or two.
public struct SensorCatalog: Sendable, Equatable {
    /// Each group with its keys; a group without keys is missing.
    public var groups: [String: [String]]
    /// Every temperature key that gave a believable value, sorted.
    public var keys: [String]

    public init(groups: [String: [String]], keys: [String]) {
        self.groups = groups
        self.keys = keys
    }

    public static func discover(_ smc: SMC) -> SensorCatalog {
        var keys: [String] = []
        for key in smc.allKeys() where key.hasPrefix("T") {
            guard let info = try? smc.info(key), ["flt ", "sp78", "fpe2"].contains(info.type),
                  let value = smc.number(key), Sensor.plausible(value) else { continue }
            keys.append(key)
        }
        return SensorCatalog(keys: keys.sorted())
    }

    public init(keys: [String]) {
        self.keys = keys
        var groups: [String: [String]] = [:]
        for group in Sensor.groups {
            let members = keys.filter { Sensor.key($0, isIn: group) }
            if !members.isEmpty { groups[group] = members }
        }
        self.groups = groups
    }

    /// The groups this Mac has, in their order.
    public var available: [String] {
        Sensor.groups.filter { groups[$0] != nil }
    }

    /// Reads the groups and the keys asked for in `extra` (sensor ids): °C by sensor id. A sensor whose keys all fail is
    /// left out.
    public func read(_ smc: SMC, extra: Set<String> = []) -> [String: Double] {
        var values: [String: Double] = [:]
        for key in Set(groups.values.joined()) {
            if let value = smc.number(key), Sensor.plausible(value) { values[key] = value }
        }
        var result = summarize(values)
        for id in extra {
            if let key = Sensor.rawKey(id), let value = values[key] ?? smc.number(key), Sensor.plausible(value) {
                result[id] = value
            }
        }
        return result
    }

    /// The groups from the values of single keys.
    public func summarize(_ values: [String: Double]) -> [String: Double] {
        var result: [String: Double] = [:]
        for (group, keys) in groups {
            let found = keys.compactMap { values[$0] }
            guard !found.isEmpty else { continue }
            switch Sensor.aggregate(of: group) {
            case .average: result[group] = found.reduce(0, +) / Double(found.count)
            case .maximum: result[group] = found.max()
            }
        }
        return result
    }
}
