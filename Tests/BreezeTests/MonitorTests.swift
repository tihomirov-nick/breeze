import BreezeCore
import BreezeHelperCore
import XCTest

/// Every sensor finds its part, histories keep min, max and the last minutes, warnings follow the thresholds.
final class MonitorTests: XCTestCase {
    func testPartsOfM4ProKeys() {
        let expected: [String: Part] = [
            "Tp0W": .cpuPerformance, "Tp29": .cpuPerformance, "Te05": .cpuEfficiency, "TpxA": .cpuSummary,
            "Tex0": .cpuSummary, "TCMz": .cpuSummary, "Tg0e": .gpu, "TH0x": .storage, "TB1T": .battery, "TW0P": .wireless,
            "Ts0P": .surface, "Ts1P": .surface, "Ts0A": .soc, "TPD0": .soc, "TRD3": .soc, "TUDX": .soc, "TVD0": .power,
            "TMVR": .power, "TCHP": .charging, "TaLT": .airflow, "TaRF": .airflow, "TD00": .other, "TfC0": .other,
        ]
        for (key, part) in expected {
            XCTAssertEqual(SensorInfo.smc(key).part, part, key)
            XCTAssertEqual(SensorInfo.smc(key).id, "smc:" + key)
        }
        XCTAssertEqual(SensorInfo.smc("TB1T").title, "Ячейка 2")
        XCTAssertEqual(SensorInfo.hid("PMU tdie5", occurrence: 1).part, .soc)
        XCTAssertEqual(SensorInfo.hid("PMU tdie5", occurrence: 2).id, "hid:PMU tdie5#2")
        XCTAssertEqual(SensorInfo.hid("NAND CH0 temp", occurrence: 1).part, .storage)
        XCTAssertEqual(SensorInfo.hid("gas gauge battery", occurrence: 1).part, .battery)
    }

    func testHistory() {
        var history = SensorHistory(50)
        for value in [55.0, 40, 60] { history.add(value) }
        XCTAssertEqual(history.minimum, 40)
        XCTAssertEqual(history.maximum, 60)
        XCTAssertEqual(history.current, 60)
        for i in 0 ..< 200 { history.add(Double(i % 10) + 45) }
        XCTAssertEqual(history.samples.count, SensorHistory.capacity)
        XCTAssertEqual(history.minimum, 40)
    }

    func testMonitorAndWarnings() {
        var monitor = Monitor()
        let ssd = SensorInfo.smc("TH0a"), core = SensorInfo.smc("Tp01"), bat = SensorInfo.smc("TB0T")
        monitor.record([(ssd, 72), (core, 112), (bat, 30)])
        monitor.record([(ssd, 74), (core, 108), (bat, 31)])
        XCTAssertEqual(monitor.parts[.storage]?.samples, [72, 74])
        XCTAssertEqual(monitor.presentParts, [.cpuPerformance, .storage, .battery])
        var settings = BreezeSettings()
        // SSD above its 70 °C; a CPU core has no default warning.
        XCTAssertEqual(monitor.warnings(settings).map(\.id), [ssd.id])
        settings.warnings[ssd.id] = -1
        settings.warnings[core.id] = 100
        settings.warnings[bat.id] = 30
        XCTAssertEqual(Set(monitor.warnings(settings).map(\.id)), [core.id, bat.id])
    }

    func testOldSettingsStillLoad() throws {
        let old = #"{"customPresets":[],"presetID":"gentle","rules":[],"rulesEnabled":true,"controlEnabled":false}"#
        let settings = try JSONDecoder().decode(BreezeSettings.self, from: Data(old.utf8))
        XCTAssertEqual(settings.presetID, Preset.gentleID)
        XCTAssertEqual(settings.emergency, 100)
        XCTAssertEqual(settings.warnings, [:])
        XCTAssertEqual(settings.refresh, .live)
        var saver = settings
        saver.refresh = .saver
        XCTAssertEqual(try JSONDecoder().decode(BreezeSettings.self, from: JSONEncoder().encode(saver)).refresh, .saver)
    }

    /// Readings ten times a second keep one sample a second; a slower pace fills the seconds it missed, so the graph
    /// always spans three minutes.
    func testHistoryKeepsOneSampleASecond() {
        var history = SensorHistory(50, at: 100.0)
        for i in 1 ... 9 { history.add(50 + Double(i), at: 100 + Double(i) / 10) }
        XCTAssertEqual(history.samples, [59])
        XCTAssertEqual(history.maximum, 59)
        history.add(60, at: 101.05)
        XCTAssertEqual(history.samples, [59, 60])
        history.add(62, at: 103.5)
        XCTAssertEqual(history.samples, [59, 60, 60, 62])
        XCTAssertEqual(history.current, 62)
        history.add(70, at: 1000)
        XCTAssertEqual(history.samples.count, SensorHistory.capacity)
        XCTAssertEqual(history.current, 70)
    }

    /// The lines of a part keep their places between sorts, so they do not jump on every reading.
    func testOrderChangesOnlyEveryFewSeconds() {
        var monitor = Monitor()
        let a = SensorInfo.smc("Tp01"), b = SensorInfo.smc("Tp02")
        monitor.record([(a, 60), (b, 50)], at: 10)
        XCTAssertEqual(monitor.sensors(in: .cpuPerformance).map(\.id), [a.id, b.id])
        monitor.record([(a, 50), (b, 70)], at: 11)
        XCTAssertEqual(monitor.sensors(in: .cpuPerformance).map(\.id), [a.id, b.id])
        monitor.record([(a, 50), (b, 70)], at: 10 + Monitor.resortInterval)
        XCTAssertEqual(monitor.sensors(in: .cpuPerformance).map(\.id), [b.id, a.id])
    }

    func testEveryRealSensorOfThisMacHasAPart() throws {
        guard let smc = try? SMC() else { throw XCTSkip("no SMC") }
        let catalog = SensorCatalog.discover(smc)
        let known = catalog.keys.map(SensorInfo.smc).filter { $0.part != .other }
        XCTAssertGreaterThan(known.count, catalog.keys.count / 2)
        if let hid = HIDTemperatures() {
            for (info, value) in hid.read() {
                XCTAssertTrue(info.id.hasPrefix("hid:"))
                XCTAssertTrue(Sensor.plausible(value))
            }
        }
    }
}

/// The batch read gives what one key at a time gives.
final class SMCBatchTests: XCTestCase {
    /// The SMC renews its values about once a second, and a core can jump by several degrees at once. So each batch is
    /// read between two passes of single reads and must equal one of them exactly; a key renewed in between gets
    /// another round. A batch that mixes keys up or decodes them wrong matches in no round.
    func testNumbersMatchSingleReads() throws {
        guard let smc = try? SMC() else { throw XCTSkip("no SMC") }
        let growing = GrowingCatalog.discover(smc)
        // The keys asleep now as well: they are read the same way, and the GPU has its group even while it sleeps.
        let names = growing.catalog.keys + growing.waiting
        let catalog = SensorCatalog(keys: names)
        let keys = names.compactMap(smc.resolve)
        XCTAssertEqual(keys.count, names.count)
        XCTAssertNotNil(catalog.groups[Sensor.gpu])

        var unmatched = Set(names), last: [String: String] = [:], batch: [Double?] = []
        for _ in 0 ..< 8 where !unmatched.isEmpty {
            let before = keys.map { smc.number($0.key) }
            batch = smc.numbers(keys)
            let after = keys.map { smc.number($0.key) }
            XCTAssertEqual(batch.count, keys.count)
            for (i, value) in batch.enumerated() {
                if value == before[i] || value == after[i] {
                    unmatched.remove(keys[i].key)
                } else {
                    last[keys[i].key] = "\(String(describing: before[i])), batch \(String(describing: value)), \(String(describing: after[i]))"
                }
            }
        }
        XCTAssertTrue(unmatched.isEmpty, unmatched.sorted().map { "\($0): \(last[$0] ?? "")" }.joined(separator: "; "))

        // Every group, the GPU among them, gets its number from the batch.
        let values = Dictionary(uniqueKeysWithValues: zip(keys.map(\.key), batch).compactMap { k, v in v.map { (k, $0) } })
        XCTAssertEqual(Set(catalog.summarize(values).keys), Set(catalog.groups.keys))
    }
}
