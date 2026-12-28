import BreezeCore
import BreezeHelperCore
import XCTest
@testable import Breeze

/// A cool Mac: some keys give rubbish when Breeze starts and real temperatures later. The catalog fills up without a
/// restart, the averages count only the sensors awake, the history keeps its places.
final class GrowingCatalogTests: XCTestCase {
    private let keys = ["Tp01", "Tp02", "Tp03", "Te05", "Tg0e", "Tg1E", "TH0x", "TVA0", "Ta01"]
    /// Two cores, the GPU and one more key asleep, each with another kind of rubbish; Ta01 is a constant of the SMC.
    private let cold = ["Tp01": 40.0, "Tp02": 0, "Tp03": -127, "Te05": 44, "Tg0e": 0, "Tg1E": 200, "TH0x": 35, "TVA0": 0, "Ta01": 8.3]
    private let warm = ["Tp01": 60.0, "Tp02": 80, "Tp03": 90, "Te05": 50, "Tg0e": 60, "Tg1E": 64, "TH0x": 36, "TVA0": 55, "Ta01": 8.3]

    func testKeysAsleepAtTheStartJoinLater() {
        var growing = GrowingCatalog(keys: keys, values: cold)
        XCTAssertEqual(growing.catalog.keys, ["TH0x", "Te05", "Tp01"])
        XCTAssertEqual(growing.waiting, ["TVA0", "Ta01", "Tg0e", "Tg1E", "Tp02", "Tp03"])
        XCTAssertNil(growing.catalog.groups[Sensor.gpu])

        // Still asleep: nothing changes.
        XCTAssertEqual(growing.admit(cold), [])
        // One core wakes, then the rest.
        XCTAssertEqual(growing.admit(["Tp02": 70, "Tp03": -127]), ["Tp02"])
        XCTAssertEqual(growing.catalog.groups[Sensor.cpu], ["Te05", "Tp01", "Tp02"])
        XCTAssertEqual(growing.admit(warm), ["TVA0", "Tg0e", "Tg1E", "Tp03"])
        XCTAssertEqual(growing.waiting, ["Ta01"])
        // The same catalog as if everything had been awake at the start.
        XCTAssertEqual(growing.catalog, SensorCatalog(keys: keys.filter { $0 != "Ta01" }.sorted()))
        XCTAssertEqual(growing.catalog, GrowingCatalog(keys: keys, values: warm).catalog)
        XCTAssertEqual(growing.catalog.summarize(warm)[Sensor.cpu], 70)
        XCTAssertEqual(growing.catalog.summarize(warm)[Sensor.gpu], 62)
    }

    /// The keys the presets depend on are looked at on every pass, the others now and then.
    func testWhichKeysAreReadAgain() {
        var growing = GrowingCatalog(keys: keys, values: cold)
        XCTAssertEqual(growing.due(at: 100), growing.waiting)
        XCTAssertEqual(growing.due(at: 102), ["Tg0e", "Tg1E", "Tp02", "Tp03"])
        XCTAssertEqual(growing.due(at: 100 + GrowingCatalog.interval), growing.waiting)
        growing.admit(warm)
        XCTAssertEqual(growing.due(at: 112), [])
        var full = GrowingCatalog(keys: ["Tp01"], values: warm)
        XCTAssertEqual(full.due(at: 0), [])
    }

    /// «Щадящий» on a Mac whose GPU sleeps at the start: the fan that follows the GPU is the system's, and Breeze takes
    /// it as soon as the GPU wakes.
    func testTheFanOfTheGPUComesBackWithoutARestart() {
        let fans = [0, 1].map { FanState(index: $0, rpm: 2500, minimum: 2317, maximum: 7826, target: 2500, forced: false) }
        let settings = BreezeSettings(presetID: Preset.gentleID)
        var engine = Engine()
        var growing = GrowingCatalog(keys: keys, values: cold)
        func targets(_ values: [String: Double]) -> [FanTarget] {
            let believable = values.filter { Sensor.plausible($0.value) }
            return engine.step(settings: settings, surroundings: Surroundings(temperatures: growing.catalog.summarize(believable)),
                               fans: fans).targets
        }
        XCTAssertEqual(targets(cold)[1], .system)
        growing.admit(warm)
        XCTAssertNotEqual(targets(warm)[1], .system)
        // Asleep again: the rubbish never becomes a temperature, the fan goes back to the system as before.
        XCTAssertEqual(targets(cold)[1], .system)
    }

    /// A sensor that appears late takes the next place in the history; what was written before reads the same.
    func testTheHistoryKeepsItsPlaces() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("breeze-growing-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("a.sqlite")
        let now = 1_800_000_000.0
        var growing = GrowingCatalog(keys: keys, values: cold)
        func record(_ store: AnalyticsStore, _ values: [String: Double], at time: Double) throws {
            try store.recordSensors(growing.catalog.keys.map { ("smc:" + $0, $0, values[$0]!) }, at: time)
        }
        func rows(_ store: AnalyticsStore, _ name: String) throws -> [String] {
            let files = try store.export(from: now - 1, to: now + 1000, into: folder.appendingPathComponent(name))
            // Without the two columns of time.
            return try String(contentsOf: files[3], encoding: .utf8).split(separator: "\n").map {
                $0.split(separator: ",", omittingEmptySubsequences: false).dropFirst(2).joined(separator: ",")
            }
        }
        let store = try AnalyticsStore(url: url)
        try record(store, cold, at: now)
        XCTAssertEqual(try rows(store, "1"), ["TH0x [smc:TH0x],Te05 [smc:Te05],Tp01 [smc:Tp01]", "35.0,44.0,40.0"])
        growing.admit(warm)
        try record(store, warm, at: now + 60)
        // The next start, on a cool Mac again.
        growing = GrowingCatalog(keys: keys, values: cold)
        let again = try AnalyticsStore(url: url)
        try record(again, cold, at: now + 120)
        let all = try rows(again, "2")
        XCTAssertTrue(all[0].hasPrefix("TH0x [smc:TH0x],Te05 [smc:Te05],Tp01 [smc:Tp01],TVA0 [smc:TVA0],Tg0e"), all[0])
        XCTAssertEqual(all[1], "35.0,44.0,40.0,,,,,")
        XCTAssertEqual(all[2], "36.0,50.0,60.0,55.0,60.0,64.0,80.0,90.0")
        XCTAssertEqual(all[3], "35.0,44.0,40.0,,,,,")
    }

    /// The app's own reader on this Mac's SMC, told that the GPU and all cores but one were asleep at the start.
    func testTheReaderFillsTheCatalogOnThisMac() throws {
        guard let smc = try? SMC() else { throw XCTSkip("no SMC") }
        let whole = GrowingCatalog.discover(smc)
        guard let cores = whole.catalog.groups[Sensor.cpu], cores.count > 1, let gpu = whole.catalog.groups[Sensor.gpu] else {
            throw XCTSkip("no groups to hide")
        }
        let asleep = Set(cores.dropFirst() + gpu)
        let awake = Dictionary(uniqueKeysWithValues: whole.catalog.keys.filter { !asleep.contains($0) }.map { ($0, 50.0) })
        let start = GrowingCatalog(keys: whole.catalog.keys + whole.waiting, values: awake)
        XCTAssertNil(start.catalog.groups[Sensor.gpu])
        XCTAssertEqual(start.catalog.groups[Sensor.cpu]?.count, 1)

        let reader = Reader(smc: smc)
        reader.use(start)
        let full = try XCTUnwrap(reader.read(followingSMC: false).full)
        let grown = try XCTUnwrap(full.grown)
        // The cores asleep at this very moment may still wait; everything else is there after one reading.
        XCTAssertGreaterThan(grown.keys.count, start.catalog.keys.count)
        XCTAssertTrue(Set(grown.keys).isSubset(of: whole.catalog.keys + whole.waiting))
        // The sensors that joined count in this same reading.
        let joined = Set(grown.keys).subtracting(start.catalog.keys)
        XCTAssertTrue(joined.isSubset(of: full.values.keys))
        XCTAssertTrue(full.values.values.allSatisfy(Sensor.plausible))
        if grown.keys == whole.catalog.keys {
            XCTAssertNil(reader.read(followingSMC: false).full?.grown)
        }
    }
}
