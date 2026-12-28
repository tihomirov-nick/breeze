import BreezeHelperCore
import Foundation

/// A run of the engine over made-up surroundings, step by step, with fans that follow their targets the way real ones
/// do (they take a few seconds to spin up or down). Nothing touches the SMC: this is how Breeze shows what it would do
/// before it may write, and how the tests and `Breeze --simulate` check presets and rules.
public struct Simulation {
    public struct Step: Equatable {
        public var seconds: Double
        public var surroundings: Surroundings
        public var output: EngineOutput
        public var fans: [FanState]
    }

    public var settings: BreezeSettings
    public var fans: [FanState]
    public private(set) var engine = Engine()
    public private(set) var time = 0.0

    public init(settings: BreezeSettings, fans: [FanState] = Simulation.twoFans()) {
        self.settings = settings
        self.fans = fans
    }

    /// The fans of a 14- or 16-inch MacBook Pro with M4 Pro, idle under the system's control.
    public static func twoFans(rpm: Double = 0) -> [FanState] {
        (0 ..< 2).map { FanState(index: $0, rpm: rpm, minimum: 2317, maximum: 7826, target: rpm, forced: false) }
    }

    /// One step of `seconds`. A fan under the system's control is modelled as macOS idles it: off below 60 °C on the
    /// CPU, then rising with the temperature.
    public mutating func step(_ surroundings: Surroundings, seconds: Double = 2) -> Step {
        let output = engine.step(settings: settings, surroundings: surroundings, fans: fans, seconds: seconds)
        let cpu = surroundings.temperatures[Sensor.cpu] ?? 50
        for i in fans.indices {
            let goal: Double
            switch i < output.targets.count ? output.targets[i] : .system {
            case .system:
                goal = cpu < 60 ? 0 : fans[i].clamp(fans[i].minimum + (cpu - 60) * 150)
                fans[i].forced = false
            case .rpm(let rpm):
                goal = fans[i].clamp(Double(rpm))
                fans[i].forced = true
            }
            fans[i].target = goal
            // A real fan closes about half the gap a second.
            fans[i].rpm += (goal - fans[i].rpm) * (1 - pow(0.5, seconds))
        }
        time += seconds
        return Step(seconds: time, surroundings: surroundings, output: output, fans: fans)
    }

    /// A scenario of temperatures, power and apps over time, for `Breeze --simulate` and the tests: a minute idle on
    /// battery, a load that heats the chip to 98 °C on power with a game running, and the cool-down.
    public static func demoScenario() -> [Surroundings] {
        var steps: [Surroundings] = []
        func add(_ count: Int, cpu: (Int) -> Double, gpu: (Int) -> Double, power: Bool, apps: Set<String> = []) {
            for i in 0 ..< count {
                steps.append(Surroundings(temperatures: [Sensor.cpu: cpu(i), Sensor.gpu: gpu(i), Sensor.ssd: 40,
                                                         Sensor.battery: 30],
                                          onPower: power, batteryPercent: 80, runningApps: apps))
            }
        }
        add(10, cpu: { _ in 48 }, gpu: { _ in 45 }, power: false)
        add(20, cpu: { 48 + Double($0) * 2.5 }, gpu: { 45 + Double($0) * 2 }, power: true, apps: ["com.example.game"])
        add(10, cpu: { _ in 98 }, gpu: { _ in 88 }, power: true, apps: ["com.example.game"])
        add(20, cpu: { 98 - Double($0) * 2.5 }, gpu: { 88 - Double($0) * 2 }, power: true)
        return steps
    }
}
