import BreezeHelperCore
import Foundation

/// What the engine looks at on each step besides the fans.
public struct Surroundings: Equatable, Sendable {
    /// °C by sensor id (`Sensor`).
    public var temperatures: [String: Double]
    /// On the power adapter; nil on a Mac without a battery, where it counts as on power.
    public var onPower: Bool?
    public var batteryPercent: Int?
    /// The bundle identifiers of the apps running.
    public var runningApps: Set<String>

    public init(temperatures: [String: Double], onPower: Bool? = true, batteryPercent: Int? = nil,
                runningApps: Set<String> = []) {
        self.temperatures = temperatures
        self.onPower = onPower
        self.batteryPercent = batteryPercent
        self.runningApps = runningApps
    }
}

/// One step's result.
public struct EngineOutput: Equatable, Sendable {
    /// The preset in force and the rule that chose it (nil: chosen by hand).
    public var presetID: String
    public var ruleID: String?
    /// What each fan should do.
    public var targets: [FanTarget]
    /// The emergency threshold is reached: every fan at full speed.
    public var emergency: Bool
    /// The hotter of the CPU and the GPU, °C.
    public var hottest: Double?
}

/// Turns the settings and the surroundings into targets for the fans, step by step (Breeze steps every two seconds).
/// It keeps a little state between steps:
/// - which rules apply, so that a temperature rule does not flicker at its threshold (`Rules.hysteresis`);
/// - each fan's sensor temperature, smoothed, so a short spike of the CPU does not rev the fan up and down;
/// - each fan's last speed, so that the speed changes gradually: up to `riseRate` RPM a second up and `fallRate` down,
///   and not at all for less than `deadband`.
public struct Engine {
    public static let hysteresis = 3.0
    /// The smoothing of temperatures, seconds.
    public static let smoothing = 6.0
    public static let riseRate = 300.0
    public static let fallRate = 150.0
    public static let deadband = 40.0

    private var ruleOn: [String: Bool] = [:]
    private var smoothed: [Int: (sensor: String, value: Double)] = [:]
    private var speed: [Int: Double] = [:]
    public private(set) var emergency = false

    public init() {}

    public mutating func step(settings: BreezeSettings, surroundings: Surroundings, fans: [FanState],
                              seconds: Double = 2) -> EngineOutput {
        let maximum = Int(fans.map(\.maximum).max() ?? 7826), minimum = Int(fans.map(\.minimum).min() ?? 2317)
        let presets = settings.presets(minimum: minimum, maximum: maximum)
        let (preset, rule) = choose(settings: settings, presets: presets, surroundings: surroundings)
        let hottest = Sensor.guarded.compactMap { surroundings.temperatures[$0] }.max()

        if let threshold = settings.emergency, let hottest {
            emergency = hottest >= threshold || (emergency && hottest > threshold - Helper.emergencyHysteresis)
        } else {
            emergency = false
        }
        if emergency {
            for fan in fans { speed[fan.index] = fan.maximum }
            return EngineOutput(presetID: preset.id, ruleID: rule?.id, targets: fans.map { .rpm(Int($0.maximum)) },
                                emergency: true, hottest: hottest)
        }

        var targets: [FanTarget] = []
        for fan in fans {
            let setting = preset.fan(fan.index)
            let goal: Double?
            switch setting.mode {
            case .system:
                goal = nil
            case .fixed:
                goal = fan.clamp(Double(setting.rpm))
            case .sensor:
                if let raw = surroundings.temperatures[setting.sensor] {
                    let value = smooth(fan: fan.index, sensor: setting.sensor, raw: raw, seconds: seconds)
                    goal = fan.clamp(setting.curve(at: value))
                } else {
                    // The sensor is gone: the system's curve rather than a blind one.
                    goal = nil
                }
            }
            guard let goal else {
                speed[fan.index] = nil
                smoothed[fan.index] = setting.mode == .sensor ? nil : smoothed[fan.index]
                targets.append(.system)
                continue
            }
            let from = speed[fan.index] ?? fan.clamp(fan.rpm)
            let next = abs(goal - from) < Self.deadband ? from
                : goal > from ? min(goal, from + Self.riseRate * seconds) : max(goal, from - Self.fallRate * seconds)
            speed[fan.index] = next
            targets.append(.rpm(Int(next.rounded())))
        }
        return EngineOutput(presetID: preset.id, ruleID: rule?.id, targets: targets, emergency: false, hottest: hottest)
    }

    private mutating func smooth(fan: Int, sensor: String, raw: Double, seconds: Double) -> Double {
        guard let last = smoothed[fan], last.sensor == sensor else {
            smoothed[fan] = (sensor, raw)
            return raw
        }
        let k = 1 - exp(-seconds / Self.smoothing)
        let value = last.value + (raw - last.value) * k
        smoothed[fan] = (sensor, value)
        return value
    }

    /// The preset in force: the first enabled rule that applies, otherwise the one chosen by hand.
    private mutating func choose(settings: BreezeSettings, presets: [Preset],
                                 surroundings: Surroundings) -> (Preset, Rule?) {
        let manual = presets.first { $0.id == settings.presetID } ?? presets[0]
        var chosen: (Preset, Rule?) = (manual, nil)
        var found = false
        for rule in settings.rules {
            // Every rule is evaluated on every step, so its hysteresis state stays right while another one wins.
            let on = settings.rulesEnabled && rule.enabled && applies(rule, surroundings)
            ruleOn[rule.id] = on
            if on, !found, let preset = presets.first(where: { $0.id == rule.presetID }) {
                chosen = (preset, rule)
                found = true
            }
        }
        return chosen
    }

    private func applies(_ rule: Rule, _ s: Surroundings) -> Bool {
        let was = ruleOn[rule.id] ?? false
        switch rule.condition {
        case .temperatureAbove(let sensor, let celsius):
            guard let t = s.temperatures[sensor] else { return false }
            return was ? t > celsius - Self.hysteresis : t >= celsius
        case .temperatureBelow(let sensor, let celsius):
            guard let t = s.temperatures[sensor] else { return false }
            return was ? t < celsius + Self.hysteresis : t < celsius
        case .onPower:
            return s.onPower ?? true
        case .onBattery:
            return s.onPower == false
        case .batteryBelow(let percent):
            guard let level = s.batteryPercent, s.onPower == false else { return false }
            return level <= percent
        case .appRunning(let bundleID, _):
            return s.runningApps.contains(bundleID)
        }
    }
}

extension EngineOutput {
    /// The request for the helper: nil when every fan is the system's and there is no threshold to keep.
    public func request(pid: pid_t, emergency threshold: Double?) -> FanRequest? {
        guard targets.contains(where: { $0 != .system }) || threshold != nil else { return nil }
        return FanRequest(pid: pid, emergency: threshold, targets: targets)
    }
}
