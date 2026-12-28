import BreezeHelperCore
import Foundation

/// The parts of the computer the sensors belong to, in the order they are shown.
public enum Part: String, CaseIterable, Codable, Sendable {
    case cpuPerformance, cpuEfficiency, cpuSummary, gpu, soc, power, storage, battery, charging, wireless, airflow,
         surface, other

    public var title: String {
        switch self {
        case .cpuPerformance: return L("CPU, производительные ядра")
        case .cpuEfficiency: return L("CPU, эффективные ядра")
        case .cpuSummary: return L("CPU, сводные")
        case .gpu: return "GPU"
        case .soc: return L("Кристалл SoC")
        case .power: return L("Чип, прочие датчики")
        case .storage: return "SSD"
        case .battery: return L("Батарея")
        case .charging: return L("Зарядка")
        case .wireless: return "Wi-Fi"
        case .airflow: return L("Воздух у вентиляторов")
        case .surface: return L("Корпус")
        case .other: return L("Другие датчики платы")
        }
    }

    /// What the part covers, for the tooltip.
    public var note: String {
        switch self {
        case .cpuPerformance: return L("Датчики в кластерах производительных ядер. Их больше, чем ядер: по несколько на ядро и кэш")
        case .cpuEfficiency: return L("Датчики в кластере эффективных ядер")
        case .cpuSummary: return L("Сводные значения, которые SMC считает сам по датчикам ядер")
        case .gpu: return L("Датчики графического ядра")
        case .soc: return L("Датчики самого кристалла M4 Pro и его блока питания (PMU). Нейродвижок и память встроены в кристалл, отдельных датчиков для них macOS не отдает")
        case .power: return L("Датчики чипа и его питания, назначение которых Apple не описывает (ключи TV, TM, TP). Показаны с кодом SMC")
        case .storage: return L("Встроенный SSD: контроллер и флеш-память. Температуру внешних дисков macOS без их драйверов не отдает")
        case .battery: return L("Ячейки батареи и ее контроллер заряда")
        case .charging: return L("Цепь зарядки")
        case .wireless: return L("Модуль Wi-Fi и Bluetooth")
        case .airflow: return L("Воздух у левого и правого вентилятора")
        case .surface: return L("Поверхность корпуса у подставки для рук")
        case .other: return L("Датчики, назначение которых Apple не описывает. Показаны с кодом SMC")
        }
    }

    /// The warning threshold a sensor of this part gets unless the user set another one, °C; nil: none.
    public var defaultWarning: Double? {
        switch self {
        // Single points of the CPU cores jump past 110 °C under normal load on an M4 Pro: a warning there would be noise.
        // The CPU is watched through its average (the emergency threshold) instead.
        case .cpuPerformance, .cpuEfficiency, .cpuSummary, .power, .airflow, .other: return nil
        case .gpu, .soc: return 105
        case .storage: return 70
        case .battery: return 40
        case .charging: return 75
        case .wireless: return 85
        case .surface: return 42
        }
    }

    /// A short name for the panel.
    public var shortTitle: String {
        switch self {
        case .cpuPerformance: return L("CPU, P-ядра")
        case .cpuEfficiency: return L("CPU, E-ядра")
        case .power: return L("Чип, прочие")
        case .airflow: return L("Воздух")
        case .other: return L("Плата, прочие")
        default: return title
        }
    }
}

/// One temperature sensor: an SMC key (`smc:KEY`) or a sensor of the HID event system (`hid:Name` or `hid:Name#n`).
public struct SensorInfo: Equatable, Identifiable, Sendable {
    public var id: String
    public var part: Part
    /// The SMC key or the HID name, as the system calls it.
    public var code: String
    public var title: String

    /// Where an SMC key belongs. The meaning of Apple silicon keys is not documented; what is known from open
    /// descriptions of the SMC and from the values on an M4 Pro is named, the rest keeps its code.
    public static func smc(_ key: String) -> SensorInfo {
        let c = Array(key)
        let digit = c.count == 4 && c[2].isNumber
        let id = Sensor.raw(key)
        func info(_ part: Part, _ title: String) -> SensorInfo { SensorInfo(id: id, part: part, code: key, title: title) }
        switch key {
        case "TB0T", "TB1T", "TB2T": return info(.battery, L("Ячейка %@", String(Int(String(c[2]))! + 1)))
        case "TW0P": return info(.wireless, L("Модуль Wi-Fi"))
        case "TH0a": return info(.storage, L("SSD, датчик A"))
        case "TH0b": return info(.storage, L("SSD, датчик B"))
        case "TH0x": return info(.storage, L("SSD, самый горячий"))
        case "Ts0P": return info(.surface, L("Подставка для рук, датчик 1"))
        case "Ts1P": return info(.surface, L("Подставка для рук, датчик 2"))
        case "TCHP": return info(.charging, L("Цепь зарядки"))
        case "TaLP", "TaLT", "TaLW": return info(.airflow, L("Слева, %@", key))
        case "TaRF", "TaRT", "TaRW": return info(.airflow, L("Справа, %@", key))
        default: break
        }
        guard c.count == 4 else { return info(.other, key) }
        switch c[1] {
        case "p" where digit, "C" where digit && c[3] == "C": return info(.cpuPerformance, key)
        case "e" where digit: return info(.cpuEfficiency, key)
        case "p", "e": return info(.cpuSummary, key)
        case "C" where c[2] == "M": return info(.cpuSummary, key)
        case "g" where digit, "G" where digit: return info(.gpu, key)
        case "H": return info(.storage, key)
        case "B": return info(.battery, key)
        case "s" where digit, "s" where c[2] == "x", "P" where c[2] == "D", "R" where c[2] == "D", "U" where c[2] == "D":
            return info(.soc, key)
        case "V", "M", "P": return info(.power, key)
        default: return info(.other, key)
        }
    }

    /// A sensor of the HID event system. Its names: "PMU tdie5" (the die), "NAND CH0 temp", "gas gauge battery".
    public static func hid(_ name: String, occurrence: Int) -> SensorInfo {
        let id = "hid:" + name + (occurrence > 1 ? "#\(occurrence)" : "")
        let suffix = occurrence > 1 ? " (\(occurrence))" : ""
        if name.hasPrefix("PMU tdie"), let n = Int(name.dropFirst(8)) {
            return SensorInfo(id: id, part: .soc, code: name, title: L("Зона кристалла %@", "\(n)") + suffix)
        }
        if name.hasPrefix("NAND") {
            return SensorInfo(id: id, part: .storage, code: name, title: L("Флеш-память NAND") + suffix)
        }
        if name.lowercased().contains("battery") {
            return SensorInfo(id: id, part: .battery, code: name, title: L("Контроллер заряда") + suffix)
        }
        return SensorInfo(id: id, part: .other, code: name, title: name + suffix)
    }
}

/// The temperature sensors of the HID event system, through IOKit's private client functions (looked up at run
/// time, so a macOS without them simply has no HID sensors). Anyone may read them.
public final class HIDTemperatures: @unchecked Sendable {
    private typealias Create = @convention(c) (CFAllocator?) -> Unmanaged<AnyObject>?
    private typealias SetMatching = @convention(c) (AnyObject, CFDictionary) -> Int32
    private typealias CopyServices = @convention(c) (AnyObject) -> Unmanaged<CFArray>?
    private typealias CopyProperty = @convention(c) (AnyObject, CFString) -> Unmanaged<AnyObject>?
    private typealias CopyEvent = @convention(c) (AnyObject, Int64, Int32, Int64) -> Unmanaged<AnyObject>?
    private typealias GetFloat = @convention(c) (AnyObject, Int32) -> Double

    private let client: AnyObject
    private let copyServices: CopyServices
    private let copyProperty: CopyProperty
    private let copyEvent: CopyEvent
    private let getFloat: GetFloat
    /// kIOHIDEventTypeTemperature and its value field.
    private static let temperatureEvent: Int64 = 15
    private static let temperatureField: Int32 = 15 << 16

    public init?() {
        guard let iokit = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_NOW),
              let create = dlsym(iokit, "IOHIDEventSystemClientCreate"),
              let setMatching = dlsym(iokit, "IOHIDEventSystemClientSetMatching"),
              let copyServices = dlsym(iokit, "IOHIDEventSystemClientCopyServices"),
              let copyProperty = dlsym(iokit, "IOHIDServiceClientCopyProperty"),
              let copyEvent = dlsym(iokit, "IOHIDServiceClientCopyEvent"),
              let getFloat = dlsym(iokit, "IOHIDEventGetFloatValue"),
              let client = unsafeBitCast(create, to: Create.self)(kCFAllocatorDefault)?.takeRetainedValue() else { return nil }
        // Apple's vendor page and the usage of temperature sensors.
        _ = unsafeBitCast(setMatching, to: SetMatching.self)(client, ["PrimaryUsagePage": 0xff00, "PrimaryUsage": 5] as CFDictionary)
        self.client = client
        self.copyServices = unsafeBitCast(copyServices, to: CopyServices.self)
        self.copyProperty = unsafeBitCast(copyProperty, to: CopyProperty.self)
        self.copyEvent = unsafeBitCast(copyEvent, to: CopyEvent.self)
        self.getFloat = unsafeBitCast(getFloat, to: GetFloat.self)
    }

    /// The temperature services with their names and ids, found once and again every minute: asking for the list
    /// and every name on each read cost as much as the readings themselves.
    private var services: [(service: AnyObject, info: SensorInfo)] = []
    private var foundAt: TimeInterval = -.infinity
    private let lock = NSLock()

    /// Every believable reading, °C by sensor id. Names that repeat (three PMUs report tdie1…tdie14 each) get #2, #3.
    /// Calibration sensors (tcal) and unwired ones (tdev, far below zero) are left out.
    public func read() -> [(info: SensorInfo, value: Double)] {
        lock.lock()
        defer { lock.unlock() }
        let now = ProcessInfo.processInfo.systemUptime
        if now - foundAt > 60 || services.isEmpty {
            services = find()
            foundAt = now
        }
        return services.compactMap { service, info in
            guard let event = copyEvent(service, Self.temperatureEvent, 0, 0)?.takeRetainedValue() else { return nil }
            let value = getFloat(event, Self.temperatureField)
            return Sensor.plausible(value) ? (info, value) : nil
        }
    }

    private func find() -> [(service: AnyObject, info: SensorInfo)] {
        guard let list = copyServices(client)?.takeRetainedValue() as? [AnyObject] else { return [] }
        var named: [(String, AnyObject)] = []
        for service in list {
            guard let name = copyProperty(service, "Product" as CFString)?.takeRetainedValue() as? String,
                  !name.contains("tcal") else { continue }
            named.append((name, service))
        }
        // The services come in no fixed order: sorted by name and then by their registry id, so the same sensor keeps
        // its number between looks.
        named.sort { $0.0 != $1.0 ? $0.0 < $1.0 : registryID($0.1) < registryID($1.1) }
        var seen: [String: Int] = [:]
        return named.map { name, service in
            seen[name, default: 0] += 1
            return (service, SensorInfo.hid(name, occurrence: seen[name]!))
        }
    }

    private func registryID(_ service: AnyObject) -> Int {
        (copyProperty(service, "RegistryID" as CFString)?.takeRetainedValue() as? NSNumber)?.intValue ?? 0
    }
}

/// What has been seen of one sensor since Breeze started: the lowest and highest values and the last few minutes.
public struct SensorHistory: Equatable, Sendable {
    /// Three minutes, a sample a second.
    public static let capacity = 180

    public private(set) var minimum: Double
    public private(set) var maximum: Double
    /// One value a second, the last one the newest reading. With `add(_:at:)` a second missed (a slower pace) repeats
    /// the value before it, so the graph always spans the same time.
    public private(set) var samples: [Double]
    private var second: Int?

    public init(_ value: Double, at time: TimeInterval? = nil) {
        minimum = value
        maximum = value
        samples = [value]
        second = time.map { Int($0.rounded(.down)) }
    }

    /// One more sample, whatever the time.
    public mutating func add(_ value: Double) {
        minimum = min(minimum, value)
        maximum = max(maximum, value)
        samples.append(value)
        trim()
    }

    /// A reading at `time` (seconds of uptime): it replaces the last sample within the same second, and fills the
    /// seconds missed since.
    public mutating func add(_ value: Double, at time: TimeInterval) {
        let now = Int(time.rounded(.down))
        guard let last = second, now >= last else {
            second = now
            add(value)
            return
        }
        minimum = min(minimum, value)
        maximum = max(maximum, value)
        if now == last, !samples.isEmpty {
            samples[samples.count - 1] = value
        } else {
            let previous = samples.last ?? value
            samples.append(contentsOf: repeatElement(previous, count: min(now - last - 1, Self.capacity)))
            samples.append(value)
            trim()
        }
        second = now
    }

    private mutating func trim() {
        if samples.count > Self.capacity { samples.removeFirst(samples.count - Self.capacity) }
    }

    public var current: Double { samples.last ?? minimum }

    /// The second (of uptime) of the last sample when the readings carry their time; the graph scrolls by it.
    public var lastSecond: Int? { second }
}

/// Every sensor of this Mac with its history and its warning: what the window «Датчики» shows.
public struct Monitor: Sendable {
    public private(set) var sensors: [String: SensorInfo] = [:]
    public private(set) var histories: [String: SensorHistory] = [:]
    /// The hottest sensor of each part, step by step.
    public private(set) var parts: [Part: SensorHistory] = [:]
    /// The groups of `Sensor` (CPU average, GPU, SSD…), step by step.
    public private(set) var groups: [String: SensorHistory] = [:]
    /// The sensors of each part, hottest first, sorted again every `resortInterval` only: lines that changed places on
    /// every reading would jump under the eye.
    private var order: [Part: [String]] = [:]
    private var sortedAt: TimeInterval?

    public static let resortInterval: TimeInterval = 5

    public init() {}

    public mutating func recordGroups(_ values: [String: Double], at time: TimeInterval? = nil) {
        for (id, value) in values where Sensor.groups.contains(id) {
            Self.add(value, at: time, to: &groups[id])
        }
    }

    public mutating func record(_ readings: [(info: SensorInfo, value: Double)], at time: TimeInterval? = nil) {
        var added = false
        for (info, value) in readings {
            if sensors[info.id] == nil {
                sensors[info.id] = info
                added = true
            }
            Self.add(value, at: time, to: &histories[info.id])
        }
        var hottest: [Part: Double] = [:]
        for (info, value) in readings { hottest[info.part] = max(hottest[info.part] ?? -.infinity, value) }
        for (part, value) in hottest {
            Self.add(value, at: time, to: &parts[part])
        }
        if added || time == nil || sortedAt == nil || time! - sortedAt! >= Self.resortInterval {
            resort()
            sortedAt = time
        }
    }

    private static func add(_ value: Double, at time: TimeInterval?, to history: inout SensorHistory?) {
        if history == nil {
            history = SensorHistory(value, at: time)
        } else if let time {
            history!.add(value, at: time)
        } else {
            history!.add(value)
        }
    }

    private mutating func resort() {
        var byPart: [Part: [SensorInfo]] = [:]
        for info in sensors.values { byPart[info.part, default: []].append(info) }
        order = byPart.mapValues { infos in
            infos.sorted {
                let a = histories[$0.id]?.current ?? 0, b = histories[$1.id]?.current ?? 0
                return a != b ? a > b : $0.id < $1.id
            }
            .map(\.id)
        }
    }

    /// The sensors of a part that has any, hottest first as of the last sort.
    public func sensors(in part: Part) -> [SensorInfo] {
        (order[part] ?? []).compactMap { sensors[$0] }
    }

    public var presentParts: [Part] {
        Part.allCases.filter { parts[$0] != nil }
    }

    /// The warning threshold of a sensor: the user's, or its part's.
    public static func warning(for info: SensorInfo, in settings: BreezeSettings) -> Double? {
        if let own = settings.warnings[info.id] { return own < 0 ? nil : own }
        return info.part.defaultWarning
    }

    /// The sensors at or above their warning threshold now.
    public func warnings(_ settings: BreezeSettings) -> [SensorInfo] {
        sensors.values.filter { info in
            guard let threshold = Self.warning(for: info, in: settings), let now = histories[info.id]?.current else { return false }
            return now >= threshold
        }
        .sorted { $0.title < $1.title }
    }
}
