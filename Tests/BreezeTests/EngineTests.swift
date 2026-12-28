import BreezeCore
import BreezeHelperCore
import XCTest

/// Presets, curves, rules and the emergency threshold, through the engine and the simulation: nothing touches the SMC.
final class EngineTests: XCTestCase {
    private let fans = Simulation.twoFans(rpm: 2317)

    private func temps(cpu: Double, gpu: Double = 50) -> [String: Double] {
        [Sensor.cpu: cpu, Sensor.gpu: gpu]
    }

    func testTheCurveIsSmoothAndStaysInItsRange() {
        let setting = FanSetting(mode: .sensor, startTemperature: 60, fullTemperature: 80, minimumRPM: 2000, maximumRPM: 6000)
        XCTAssertEqual(setting.curve(at: 30), 2000)
        XCTAssertEqual(setting.curve(at: 60), 2000)
        XCTAssertEqual(setting.curve(at: 70), 4000, accuracy: 0.001)
        XCTAssertEqual(setting.curve(at: 80), 6000)
        XCTAssertEqual(setting.curve(at: 120), 6000)
        // Gentle at the ends, steepest in the middle.
        XCTAssertLessThan(setting.curve(at: 62) - setting.curve(at: 60), setting.curve(at: 71) - setting.curve(at: 69))
        var last = 0.0
        for t in stride(from: 40.0, through: 100, by: 0.5) {
            XCTAssertGreaterThanOrEqual(setting.curve(at: t), last)
            last = setting.curve(at: t)
        }
    }

    func testSystemFixedAndSensorModes() {
        let fixed = Preset(name: "F", fans: [FanSetting(mode: .fixed, rpm: 4000), FanSetting(mode: .fixed, rpm: 99_999)])
        var engine = Engine()
        var settings = BreezeSettings(customPresets: [fixed], presetID: fixed.id)
        // From the speed the fans run at, at most `riseRate` a second.
        let first = engine.step(settings: settings, surroundings: Surroundings(temperatures: temps(cpu: 50)), fans: fans)
        XCTAssertEqual(first.targets, [.rpm(2917), .rpm(2917)])
        var output = first
        for _ in 0 ..< 20 {
            output = engine.step(settings: settings, surroundings: Surroundings(temperatures: temps(cpu: 50)), fans: fans)
        }
        // Clamped to the fan's own maximum.
        XCTAssertEqual(output.targets, [.rpm(4000), .rpm(7826)])

        settings.presetID = Preset.systemID
        output = engine.step(settings: settings, surroundings: Surroundings(temperatures: temps(cpu: 50)), fans: fans)
        XCTAssertEqual(output.targets, [.system, .system])
        XCTAssertNil(output.request(pid: 42, emergency: nil))
        XCTAssertEqual(output.request(pid: 42, emergency: 100)?.targets, [.system, .system])
    }

    func testASensorThatIsGoneMeansTheSystem() {
        var engine = Engine()
        let settings = BreezeSettings(presetID: Preset.gentleID)
        let output = engine.step(settings: settings, surroundings: Surroundings(temperatures: [Sensor.cpu: 70]), fans: fans)
        // The left fan follows the CPU, the right one the GPU, whose reading is missing.
        guard case .rpm = output.targets[0] else { return XCTFail("left fan: \(output.targets[0])") }
        XCTAssertEqual(output.targets[1], .system)
    }

    func testGentleRunsFasterThanQuietAtTheSameTemperature() {
        func settle(_ id: String, cpu: Double) -> Int {
            var engine = Engine()
            var output: EngineOutput?
            for _ in 0 ..< 60 {
                output = engine.step(settings: BreezeSettings(presetID: id),
                                     surroundings: Surroundings(temperatures: temps(cpu: cpu, gpu: cpu)), fans: fans)
            }
            guard case .rpm(let rpm) = output?.targets[0] else { return 0 }
            return rpm
        }
        for cpu in [60.0, 70, 80, 90] {
            XCTAssertGreaterThan(settle(Preset.gentleID, cpu: cpu), settle(Preset.quietID, cpu: cpu), "at \(cpu) °C")
        }
        XCTAssertEqual(settle(Preset.gentleID, cpu: 85), 7826)
        XCTAssertEqual(settle(Preset.fullID, cpu: 40), 7826)
    }

    func testTheSpeedChangesGradually() {
        var engine = Engine()
        let settings = BreezeSettings(presetID: Preset.gentleID)
        var last = 2500.0
        for cpu in [50.0, 95, 95, 95, 40, 40, 40] {
            let output = engine.step(settings: settings, surroundings: Surroundings(temperatures: temps(cpu: cpu, gpu: cpu)),
                                     fans: fans)
            guard case .rpm(let rpm) = output.targets[0] else { return XCTFail() }
            XCTAssertLessThanOrEqual(Double(rpm) - last, Engine.riseRate * 2 + 1)
            XCTAssertLessThanOrEqual(last - Double(rpm), Engine.fallRate * 2 + 1)
            last = Double(rpm)
        }
    }

    func testRulesTheFirstThatAppliesWins() {
        let settings = BreezeSettings(presetID: Preset.quietID, rules: [
            Rule(condition: .appRunning(bundleID: "com.example.game", name: "Game"), presetID: Preset.fullID),
            Rule(condition: .onBattery, presetID: Preset.systemID),
            Rule(condition: .temperatureAbove(sensor: Sensor.cpu, celsius: 80), presetID: Preset.gentleID),
        ], rulesEnabled: true)
        var engine = Engine()
        func preset(cpu: Double, power: Bool = true, apps: Set<String> = []) -> String {
            engine.step(settings: settings, surroundings: Surroundings(temperatures: temps(cpu: cpu), onPower: power,
                                                                       runningApps: apps), fans: fans).presetID
        }
        XCTAssertEqual(preset(cpu: 50), Preset.quietID)
        XCTAssertEqual(preset(cpu: 50, power: false), Preset.systemID)
        XCTAssertEqual(preset(cpu: 85, power: false), Preset.systemID)
        XCTAssertEqual(preset(cpu: 85, power: false, apps: ["com.example.game"]), Preset.fullID)
        XCTAssertEqual(preset(cpu: 85), Preset.gentleID)
        // Hysteresis: stays on until 3 °C below the threshold.
        XCTAssertEqual(preset(cpu: 78), Preset.gentleID)
        XCTAssertEqual(preset(cpu: 76.9), Preset.quietID)
        XCTAssertEqual(preset(cpu: 79), Preset.quietID)

        var off = settings
        off.rulesEnabled = false
        var other = Engine()
        XCTAssertEqual(other.step(settings: off, surroundings: Surroundings(temperatures: temps(cpu: 90), onPower: false,
                                                                           runningApps: ["com.example.game"]),
                                  fans: fans).presetID, Preset.quietID)
    }

    func testBatteryAndBelowConditions() {
        let settings = BreezeSettings(presetID: Preset.systemID, rules: [
            Rule(condition: .batteryBelow(percent: 20), presetID: Preset.quietID),
            Rule(condition: .temperatureBelow(sensor: Sensor.cpu, celsius: 45), presetID: Preset.gentleID),
            Rule(enabled: false, condition: .onPower, presetID: Preset.fullID),
        ], rulesEnabled: true)
        var engine = Engine()
        func preset(_ s: Surroundings) -> String { engine.step(settings: settings, surroundings: s, fans: fans).presetID }
        XCTAssertEqual(preset(Surroundings(temperatures: temps(cpu: 60), onPower: false, batteryPercent: 15)), Preset.quietID)
        XCTAssertEqual(preset(Surroundings(temperatures: temps(cpu: 60), onPower: true, batteryPercent: 15)), Preset.systemID)
        XCTAssertEqual(preset(Surroundings(temperatures: temps(cpu: 40))), Preset.gentleID)
        XCTAssertEqual(preset(Surroundings(temperatures: temps(cpu: 47))), Preset.gentleID)
        XCTAssertEqual(preset(Surroundings(temperatures: temps(cpu: 48.5))), Preset.systemID)
    }

    func testTheEmergencyRunsEverythingAtFullSpeed() {
        var engine = Engine()
        let settings = BreezeSettings(presetID: Preset.systemID, emergency: 95)
        func step(_ cpu: Double, gpu: Double = 50) -> EngineOutput {
            engine.step(settings: settings, surroundings: Surroundings(temperatures: temps(cpu: cpu, gpu: gpu)), fans: fans)
        }
        XCTAssertFalse(step(94).emergency)
        XCTAssertEqual(step(50, gpu: 96).targets, [.rpm(7826), .rpm(7826)])
        XCTAssertTrue(step(92).emergency)
        XCTAssertFalse(step(89).emergency)
        XCTAssertEqual(step(89).targets, [.system, .system])
    }

    func testTheDemoScenario() {
        var simulation = Simulation(settings: BreezeSettings(presetID: Preset.gentleID, emergency: 95))
        var sawEmergency = false
        for surroundings in Simulation.demoScenario() {
            let step = simulation.step(surroundings)
            sawEmergency = sawEmergency || step.output.emergency
            for fan in step.fans {
                XCTAssertGreaterThanOrEqual(fan.rpm, 0)
                XCTAssertLessThanOrEqual(fan.rpm, fan.maximum)
            }
        }
        XCTAssertTrue(sawEmergency)
    }

    func testSettingsSurviveAJSONRoundTrip() throws {
        let settings = BreezeSettings(customPresets: [Preset(name: "Мой", fans: [FanSetting(mode: .fixed, rpm: 3000), .system])],
                                      presetID: "x", rules: [Rule(condition: .appRunning(bundleID: "a.b", name: "AB"), presetID: "x"),
                                                             Rule(condition: .temperatureAbove(sensor: "smc:Tp01", celsius: 77), presetID: "y")],
                                      rulesEnabled: true, emergency: nil, controlEnabled: true)
        let data = try JSONEncoder().encode(settings)
        XCTAssertEqual(try JSONDecoder().decode(BreezeSettings.self, from: data), settings)
    }
}
