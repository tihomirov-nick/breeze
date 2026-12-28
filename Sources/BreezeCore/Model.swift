import BreezeHelperCore
import Foundation

/// How one fan runs in a preset.
public struct FanSetting: Codable, Equatable, Sendable {
    public enum Mode: String, Codable, CaseIterable, Sendable {
        /// The system's own control.
        case system
        /// A constant speed.
        case fixed
        /// Follows a sensor along a curve.
        case sensor
    }

    public var mode: Mode
    /// The speed of `fixed`, RPM.
    public var rpm: Int
    /// The sensor of `sensor` (see `Sensor`).
    public var sensor: String
    /// Up to this temperature the fan runs at `minimumRPM`, °C.
    public var startTemperature: Double
    /// From this temperature on it runs at `maximumRPM`, °C.
    public var fullTemperature: Double
    public var minimumRPM: Int
    public var maximumRPM: Int

    public init(mode: Mode = .system, rpm: Int = 3000, sensor: String = Sensor.cpu, startTemperature: Double = 60,
                fullTemperature: Double = 85, minimumRPM: Int = 2300, maximumRPM: Int = 7800) {
        self.mode = mode
        self.rpm = rpm
        self.sensor = sensor
        self.startTemperature = startTemperature
        self.fullTemperature = fullTemperature
        self.minimumRPM = minimumRPM
        self.maximumRPM = maximumRPM
    }

    public static let system = FanSetting()

    /// The speed the curve gives at `temperature`: `minimumRPM` up to the start, `maximumRPM` from the full temperature
    /// on, and between them a smooth S (smoothstep), so the fan eases in and out of its range instead of jumping at
    /// its ends.
    public func curve(at temperature: Double) -> Double {
        let low = Double(min(minimumRPM, maximumRPM)), high = Double(max(minimumRPM, maximumRPM))
        let span = fullTemperature - startTemperature
        guard span > 0.5 else { return temperature >= fullTemperature ? high : low }
        let t = min(max((temperature - startTemperature) / span, 0), 1)
        return low + t * t * (3 - 2 * t) * (high - low)
    }
}

/// A set of settings for every fan. The first fan is the left one, the second the right one.
public struct Preset: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var fans: [FanSetting]
    /// Shipped with Breeze: it cannot be changed or deleted, only copied.
    public var builtIn: Bool

    public init(id: String = UUID().uuidString, name: String, fans: [FanSetting], builtIn: Bool = false) {
        self.id = id
        self.name = name
        self.fans = fans
        self.builtIn = builtIn
    }

    public func fan(_ index: Int) -> FanSetting {
        index < fans.count ? fans[index] : (fans.last ?? .system)
    }

    /// The display name: the built-in ones are translated, the user's as typed.
    public var title: String {
        guard builtIn else { return name }
        switch id {
        case Preset.systemID: return L("Система")
        case Preset.quietID: return L("Тихий")
        case Preset.gentleID: return L("Щадящий")
        case Preset.fullID: return L("Максимум")
        default: return name
        }
    }
}

extension Preset {
    public static let systemID = "system"
    public static let quietID = "quiet"
    public static let gentleID = "gentle"
    public static let fullID = "full"

    /// The built-in presets, for fans of `minimum`…`maximum` RPM (the speeds are clamped to each fan's own range anyway).
    /// - «Система»: macOS decides, as without Breeze.
    /// - «Тихий»: starts late and stays below two thirds of the range; the emergency threshold still runs everything
    ///   at full speed when it is reached.
    /// - «Щадящий»: kind to the hardware. Starts early and reaches full speed while the chip is still far from its
    ///   limit: the left fan follows the CPU, the right one the GPU, the hotter of the two parts of the chip.
    /// - «Максимум»: both fans at full speed.
    public static func builtIns(minimum: Int = 2317, maximum: Int = 7826) -> [Preset] {
        let quiet = FanSetting(mode: .sensor, sensor: Sensor.cpu, startTemperature: 70, fullTemperature: 98,
                               minimumRPM: minimum, maximumRPM: minimum + (maximum - minimum) * 2 / 3)
        let gentleLeft = FanSetting(mode: .sensor, sensor: Sensor.cpu, startTemperature: 55, fullTemperature: 85,
                                    minimumRPM: max(minimum, 2500), maximumRPM: maximum)
        var gentleRight = gentleLeft
        gentleRight.sensor = Sensor.gpu
        let full = FanSetting(mode: .fixed, rpm: maximum)
        return [
            Preset(id: systemID, name: "Система", fans: [.system, .system], builtIn: true),
            Preset(id: quietID, name: "Тихий", fans: [quiet, quiet], builtIn: true),
            Preset(id: gentleID, name: "Щадящий", fans: [gentleLeft, gentleRight], builtIn: true),
            Preset(id: fullID, name: "Максимум", fans: [full, full], builtIn: true),
        ]
    }
}

/// When a rule applies.
public enum Condition: Codable, Equatable, Sendable {
    /// The sensor is at or above the temperature (it lets go `Rules.hysteresis` lower).
    case temperatureAbove(sensor: String, celsius: Double)
    /// The sensor is below the temperature (it lets go `Rules.hysteresis` higher).
    case temperatureBelow(sensor: String, celsius: Double)
    /// On the power adapter.
    case onPower
    /// On battery.
    case onBattery
    /// The battery's charge is at or below this, percent.
    case batteryBelow(percent: Int)
    /// An app with this bundle identifier runs.
    case appRunning(bundleID: String, name: String)

    public enum Kind: String, CaseIterable, Sendable {
        case temperatureAbove, temperatureBelow, onPower, onBattery, batteryBelow, appRunning
    }

    public var kind: Kind {
        switch self {
        case .temperatureAbove: return .temperatureAbove
        case .temperatureBelow: return .temperatureBelow
        case .onPower: return .onPower
        case .onBattery: return .onBattery
        case .batteryBelow: return .batteryBelow
        case .appRunning: return .appRunning
        }
    }
}

/// «Если условие, то пресет». The rules are looked at from the top; the first that applies wins.
public struct Rule: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var enabled: Bool
    public var condition: Condition
    public var presetID: String

    public init(id: String = UUID().uuidString, enabled: Bool = true, condition: Condition, presetID: String) {
        self.id = id
        self.enabled = enabled
        self.condition = condition
        self.presetID = presetID
    }
}

/// How often Breeze reads the sensors while the panel or a window shows them. The SMC of Apple silicon renews its
/// temperatures once a second and the fan speeds five times a second, so reading the temperatures faster gives nothing
/// new: «Живая» reads them right after each renewal and the fans ten times a second. With nothing on screen Breeze reads
/// every `hiddenInterval` whatever the choice, the pace of the engine, and redraws nothing.
public enum Refresh: String, Codable, CaseIterable, Sendable {
    case live, normal, saver

    public static let hiddenInterval: TimeInterval = 2

    /// The pace of the reader while something is shown: the fan speeds each time.
    public var interval: TimeInterval {
        switch self {
        case .live: return 0.1
        case .normal: return 1
        case .saver: return 2
        }
    }

    /// Whether the temperatures are read only when the SMC has renewed them (seen on one key read each time), rather
    /// than on every pass.
    public var followsSMC: Bool { self == .live }

    public var title: String {
        switch self {
        case .live: return L("Живая")
        case .normal: return L("Обычная")
        case .saver: return L("Экономная")
        }
    }

    public var detail: String {
        switch self {
        case .live: return L("Обороты 10 раз в секунду, температуры сразу, как SMC их обновит, раз в секунду")
        case .normal: return L("Все раз в секунду")
        case .saver: return L("Все раз в две секунды")
        }
    }
}

/// Everything the user sets, kept as one JSON value in the app's defaults.
public struct BreezeSettings: Codable, Equatable, Sendable {
    /// The user's own presets; the built-in ones are not stored.
    public var customPresets: [Preset]
    /// The preset chosen by hand: in force when no rule applies.
    public var presetID: String
    public var rules: [Rule]
    /// Whether the rules switch presets.
    public var rulesEnabled: Bool
    /// Every fan runs at full speed from this temperature of the CPU or the GPU, °C; nil: off (the helper still keeps
    /// `Helper.defaultEmergency` while any fan is forced).
    public var emergency: Double?
    /// Breeze writes to the fans through its helper. Off: it only shows what it would set (the simulation).
    public var controlEnabled: Bool
    /// Warning thresholds the user set, °C by sensor id; a negative value: no warning for that sensor. Sensors not
    /// here take their part's (`Part.defaultWarning`).
    public var warnings: [String: Double] = [:]
    /// How often the panel and the windows renew what they show.
    public var refresh: Refresh = .live
    /// Breeze keeps a history of the Mac on the Mac (`AnalyticsStore`), for the window «Аналитика».
    public var analytics = true
    /// How long the history is kept, days.
    public var analyticsDays = 90

    public init(customPresets: [Preset] = [], presetID: String = Preset.systemID, rules: [Rule] = [],
                rulesEnabled: Bool = false, emergency: Double? = 100, controlEnabled: Bool = false) {
        self.customPresets = customPresets
        self.presetID = presetID
        self.rules = rules
        self.rulesEnabled = rulesEnabled
        self.emergency = emergency
        self.controlEnabled = controlEnabled
    }

    private enum CodingKeys: String, CodingKey {
        case customPresets, presetID, rules, rulesEnabled, emergency, controlEnabled, warnings, refresh, analytics, analyticsDays
    }

    /// Settings saved by an older Breeze lack the newer fields: they take their defaults.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        customPresets = try c.decodeIfPresent([Preset].self, forKey: .customPresets) ?? []
        presetID = try c.decodeIfPresent(String.self, forKey: .presetID) ?? Preset.systemID
        rules = try c.decodeIfPresent([Rule].self, forKey: .rules) ?? []
        rulesEnabled = try c.decodeIfPresent(Bool.self, forKey: .rulesEnabled) ?? false
        emergency = c.contains(.emergency) ? try c.decodeIfPresent(Double.self, forKey: .emergency) : 100
        controlEnabled = try c.decodeIfPresent(Bool.self, forKey: .controlEnabled) ?? false
        warnings = try c.decodeIfPresent([String: Double].self, forKey: .warnings) ?? [:]
        refresh = (try? c.decodeIfPresent(Refresh.self, forKey: .refresh)) ?? .live
        analytics = try c.decodeIfPresent(Bool.self, forKey: .analytics) ?? true
        analyticsDays = try c.decodeIfPresent(Int.self, forKey: .analyticsDays) ?? 90
    }

    /// The threshold is written even when off (null), so that off stays off: a missing one means an older Breeze.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(customPresets, forKey: .customPresets)
        try c.encode(presetID, forKey: .presetID)
        try c.encode(rules, forKey: .rules)
        try c.encode(rulesEnabled, forKey: .rulesEnabled)
        try c.encode(emergency, forKey: .emergency)
        try c.encode(controlEnabled, forKey: .controlEnabled)
        try c.encode(warnings, forKey: .warnings)
        try c.encode(refresh, forKey: .refresh)
        try c.encode(analytics, forKey: .analytics)
        try c.encode(analyticsDays, forKey: .analyticsDays)
    }

    public func presets(minimum: Int = 2317, maximum: Int = 7826) -> [Preset] {
        Preset.builtIns(minimum: minimum, maximum: maximum) + customPresets
    }

    public static let defaultsKey = "settings.v1"

    public static func load(_ defaults: UserDefaults = .standard) -> BreezeSettings {
        guard let data = defaults.data(forKey: defaultsKey),
              let settings = try? JSONDecoder().decode(BreezeSettings.self, from: data) else { return BreezeSettings() }
        return settings
    }

    public func save(_ defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.defaultsKey) }
    }
}
