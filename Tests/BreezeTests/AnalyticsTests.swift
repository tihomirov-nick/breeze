import BreezeCore
import XCTest

/// The history: writing, the questions of the window «Аналитика», cleaning, CSV.
final class AnalyticsTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("breeze-analytics-\(UUID().uuidString)")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func sample(_ t: Double, cpu: Double, app: String, preset: String = "gentle", fan: Double = 3000) -> AnalyticsSample {
        var s = AnalyticsSample(time: t)
        s.cpu = cpu
        s.cpuMax = cpu + 15
        s.gpu = cpu - 10
        s.fans = [fan, fan + 100]
        s.targets = [Int(fan), nil]
        s.modes = ["manual", "held"]
        s.preset = preset
        s.app = app
        s.cpuLoad = 40
        s.power = 12.5
        s.parts = ["gpu": cpu - 9]
        s.processes = [(name: app, cpu: 150), (name: "kernel, \"quoted\"", cpu: 20)]
        return s
    }

    func testRecordAndAsk() throws {
        let store = try AnalyticsStore(url: folder.appendingPathComponent("a.sqlite"))
        let start = 1_800_000_000.0
        for i in 0 ..< 60 { try store.record(sample(start + Double(i) * 10, cpu: 50, app: "Safari")) }
        for i in 60 ..< 90 { try store.record(sample(start + Double(i) * 10, cpu: 95, app: "Xcode", preset: "full", fan: 7000)) }
        try store.event("sleep")
        let end = start + 900

        let apps = try store.apps(from: start, to: end)
        XCTAssertEqual(apps.map(\.name), ["Xcode", "Safari"])
        XCTAssertEqual(apps[0].seconds, 300)
        XCTAssertEqual(apps[0].heat, 30 * 35 * 10, accuracy: 0.001)
        XCTAssertEqual(apps[1].heat, 0)

        let presets = try store.presets(from: start, to: end)
        XCTAssertEqual(Set(presets.map(\.name)), ["gentle", "full"])
        XCTAssertEqual(presets.first { $0.name == "full" }?.fan ?? 0, 7050, accuracy: 0.001)

        let above = try store.timeAbove([80, 90], from: start, to: end)
        XCTAssertEqual(above.total, 900)
        XCTAssertEqual(above.above, [300, 300])
        XCTAssertEqual(above.core100, 300)

        let peaks = try store.peaks(from: start, to: end)
        // The hot stretch counts once; a cooler moment far enough from it is the next peak.
        XCTAssertEqual(peaks.map(\.cpuMax), [110, 65])
        XCTAssertEqual(peaks[0].cpuMax, 110)
        XCTAssertEqual(peaks[0].app, "Xcode")

        let series = try store.series(from: start, to: end, points: 9)
        XCTAssertEqual(series.count, 9)
        XCTAssertEqual(series.first?.cpu ?? 0, 50, accuracy: 0.001)
        XCTAssertEqual(series.last?.cpu ?? 0, 95, accuracy: 0.001)

        let processes = try store.processes(from: start, to: end)
        XCTAssertEqual(processes.first?.name, "Safari")
        XCTAssertEqual(processes.first?.cpuTime ?? 0, 60 * 1.5 * 10, accuracy: 0.001)

        XCTAssertEqual(try store.hours(from: start, to: end).reduce(0) { $0 + ($1.cpu > 0 ? 1 : 0) }, 1, accuracy: 1)
        XCTAssertGreaterThan(store.size, 0)
    }

    func testSensorsPruneAndExport() throws {
        let store = try AnalyticsStore(url: folder.appendingPathComponent("a.sqlite"))
        let now = 1_800_000_000.0
        try store.record(sample(now - 100 * 86400, cpu: 40, app: "Old"))
        try store.record(sample(now - 10, cpu: 60, app: "New"))
        try store.recordSensors([("smc:Tp01", "Tp01", 61.25), ("hid:NAND", "NAND", 33)], at: now - 10)
        try store.recordSensors([("hid:NAND", "NAND", 34), ("smc:Tg05", "Tg05", 50)], at: now)
        try store.prune(days: 90, now: now)
        XCTAssertEqual(try store.firstTime(), now - 10)

        let files = try store.export(from: now - 3600, to: now, into: folder.appendingPathComponent("csv"))
        XCTAssertEqual(files.map(\.lastPathComponent), ["samples.csv", "processes.csv", "events.csv", "sensors.csv"])
        let samples = try String(contentsOf: files[0], encoding: .utf8).split(separator: "\n")
        XCTAssertEqual(samples.count, 2)
        XCTAssertTrue(samples[1].contains(",New,"))
        let processes = try String(contentsOf: files[1], encoding: .utf8)
        XCTAssertTrue(processes.contains("\"kernel, \"\"quoted\"\"\""))
        let sensors = try String(contentsOf: files[3], encoding: .utf8).split(separator: "\n")
        XCTAssertEqual(sensors.count, 3)
        XCTAssertTrue(sensors[0].hasSuffix("Tp01 [smc:Tp01],NAND [hid:NAND],Tg05 [smc:Tg05]"))
        XCTAssertTrue(sensors[1].hasSuffix(",61.3,33.0,"), String(sensors[1]))
        XCTAssertTrue(sensors[2].hasSuffix(",,34.0,50.0"), String(sensors[2]))

        // Opening it again keeps the sensors' places.
        let again = try AnalyticsStore(url: folder.appendingPathComponent("a.sqlite"))
        try again.recordSensors([("smc:Tg05", "Tg05", 51)], at: now + 60)
        let files2 = try again.export(from: now - 3600, to: now + 60, into: folder.appendingPathComponent("csv2"))
        XCTAssertTrue(try String(contentsOf: files2[3], encoding: .utf8).split(separator: "\n")[3].hasSuffix(",,,51.0"))
        try again.eraseAll()
        XCTAssertNil(try again.firstTime())
    }

    /// Older than a week: a sample a minute that stands for the minute and keeps its hottest core, the processes of the
    /// samples gone go too, every sensor every ten minutes. The time spent is still right.
    func testThinning() throws {
        let store = try AnalyticsStore(url: folder.appendingPathComponent("a.sqlite"))
        let now = 1_800_000_000.0
        let old = (now - 10 * 86400) - (now - 10 * 86400).truncatingRemainder(dividingBy: 600)
        for i in 0 ..< 60 {
            var s = sample(old + Double(i) * 10, cpu: 50, app: "Old")
            if i == 15 { s.cpuMax = 101 }
            try store.record(s)
        }
        for i in 0 ..< 20 { try store.recordSensors([("smc:Tp01", "Tp01", 50)], at: old + Double(i) * 60) }
        for i in 0 ..< 6 { try store.record(sample(now - 60 + Double(i) * 10, cpu: 60, app: "New")) }
        try store.prune(days: 90, now: now)

        let apps = try store.apps(from: old - 1, to: now)
        XCTAssertEqual(apps.first { $0.name == "Old" }?.seconds, 600)
        XCTAssertEqual(apps.first { $0.name == "New" }?.seconds, 60)
        XCTAssertEqual(try store.timeAbove([], from: old - 1, to: old + 600).core100, 60)
        XCTAssertEqual(try store.peaks(from: old - 1, to: old + 600).first?.cpuMax, 101)
        XCTAssertEqual(try store.processes(from: old - 1, to: old + 600).first?.cpuTime ?? 0, 600 * 1.5, accuracy: 0.001)
        let files = try store.export(from: old - 1, to: now, into: folder.appendingPathComponent("csv"))
        XCTAssertEqual(try String(contentsOf: files[0], encoding: .utf8).split(separator: "\n").count, 1 + 10 + 6)
        XCTAssertEqual(try String(contentsOf: files[3], encoding: .utf8).split(separator: "\n").count, 1 + 2)
    }
}
