import BreezeHelperCore
import XCTest

/// The helper's side: the request format, which request counts, the guard and the sensor groups.
final class HelperTests: XCTestCase {
    func testTheRequestRoundTripsAndRefusesAnythingOdd() {
        let request = FanRequest(pid: 4242, emergency: 100, targets: [.system, .rpm(3400)])
        XCTAssertEqual(request.text, "breeze 1\npid 4242\nemergency 100\nfan 0 system\nfan 1 3400\n")
        XCTAssertEqual(FanRequest(text: request.text), request)
        for bad in ["", "breeze 2\npid 5\n", "breeze 1\nfan 0 system\n", "breeze 1\npid 1\n", "breeze 1\npid 5\nfan 0 -3\n",
                    "breeze 1\npid 5\nfan 0 fast\n", "breeze 1\npid 5\nfan 9 100\n", "breeze 1\npid 5\nrm -rf /\n",
                    "breeze 1\npid 5\nfan 0 100\nfan 0 200\n"] {
            XCTAssertNil(FanRequest(text: bad), bad)
        }
        // A gap in the fans is the system's.
        XCTAssertEqual(FanRequest(text: "breeze 1\npid 5\nfan 1 3000\n")?.targets, [.system, .rpm(3000)])
    }

    private struct Table: ProcessTable {
        var list: [pid_t: (String, uid_t)]
        func pids() -> [pid_t] { Array(list.keys) }
        func process(_ pid: pid_t) -> (executable: String, uid: uid_t)? { list[pid].map { ($0.0, $0.1) } }
    }

    func testOnlyARenewedRequestOfALiveBreezeOfItsOwnerCounts() throws {
        let folder = NSTemporaryDirectory() + "breeze-requests-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: folder) }
        let me = getuid()
        let request = FanRequest(pid: 500, emergency: 95, targets: [.rpm(3000), .rpm(3000)])
        XCTAssertTrue(HelperRequest.write(request, uid: me, in: folder))
        let breeze = "/Applications/Breeze.app/Contents/MacOS/Breeze"
        XCTAssertEqual(HelperRequest.live(in: folder, processes: Table(list: [500: (breeze, me)])), request)
        // Another program with that PID, another user, no such process, an old file.
        XCTAssertNil(HelperRequest.live(in: folder, processes: Table(list: [500: ("/tmp/Breeze", me)])))
        XCTAssertNil(HelperRequest.live(in: folder, processes: Table(list: [500: (breeze, me + 1)])))
        XCTAssertNil(HelperRequest.live(in: folder, processes: Table(list: [501: (breeze, me)])))
        XCTAssertNil(HelperRequest.live(in: folder, processes: Table(list: [500: (breeze, me)]),
                                        now: Date().addingTimeInterval(Helper.freshness + 5)))
        HelperRequest.remove(uid: me, in: folder)
        XCTAssertNil(HelperRequest.live(in: folder, processes: Table(list: [500: (breeze, me)])))
    }

    func testTheGuard() {
        var guardian = Guard()
        let hot = [Sensor.cpu: 101.0, Sensor.gpu: 70.0]
        let mild = [Sensor.cpu: 70.0, Sensor.gpu: 60.0]
        let forced = FanRequest(pid: 5, emergency: nil, targets: [.rpm(3000), .system])
        // No request: the system's, even when hot.
        XCTAssertEqual(guardian.decide(request: nil, temperatures: hot, fanCount: 2), .release)
        XCTAssertEqual(guardian.decide(request: forced, temperatures: mild, fanCount: 2), .apply([.rpm(3000), .system], emergency: false))
        // Forced without a threshold: the helper keeps its own 100 °C.
        XCTAssertEqual(guardian.decide(request: forced, temperatures: hot, fanCount: 2),
                       .apply([.rpm(20_000), .rpm(20_000)], emergency: true))
        XCTAssertEqual(guardian.decide(request: forced, temperatures: [Sensor.cpu: 97], fanCount: 2),
                       .apply([.rpm(20_000), .rpm(20_000)], emergency: true))
        XCTAssertEqual(guardian.decide(request: forced, temperatures: [Sensor.cpu: 94], fanCount: 2),
                       .apply([.rpm(3000), .system], emergency: false))
        // No temperature while forced: the system's.
        XCTAssertEqual(guardian.decide(request: forced, temperatures: [:], fanCount: 2), .release)
        // A threshold above the helper's ceiling is clamped to 105 °C.
        var high = forced
        high.emergency = 150
        XCTAssertEqual(guardian.decide(request: high, temperatures: [Sensor.gpu: 106], fanCount: 2),
                       .apply([.rpm(20_000), .rpm(20_000)], emergency: true))
        // All the system's with a threshold: the system's until it is reached.
        var guardian2 = Guard()
        let watch = FanRequest(pid: 5, emergency: 90, targets: [.system, .system])
        XCTAssertEqual(guardian2.decide(request: watch, temperatures: mild, fanCount: 2), .release)
        XCTAssertEqual(guardian2.decide(request: watch, temperatures: [Sensor.cpu: 91], fanCount: 2),
                       .apply([.rpm(20_000), .rpm(20_000)], emergency: true))
    }

    func testAFanLeftToTheSystemIsHeldWhileAnotherIsForced() {
        XCTAssertEqual(Guard.holdSystemFans([.rpm(3500), .system], snapshot: [4900, 5300]), [.rpm(3500), .rpm(5300)])
        XCTAssertEqual(Guard.holdSystemFans([.rpm(6000), .system], snapshot: [4900, 5300]), [.rpm(6000), .rpm(6000)])
        XCTAssertEqual(Guard.holdSystemFans([.system, .system], snapshot: [0, 0]), [.system, .system])
        XCTAssertEqual(Guard.holdSystemFans([.system, .rpm(3000)], snapshot: []), [.rpm(3000), .rpm(3000)])
    }

    func testSensorGroupsOfAnM4Pro() {
        let keys = ["Tp01", "Tp0W", "Te05", "TpxA", "Tex0", "Tg0e", "Tg1E", "TH0a", "TH0x", "TB0T", "TB1T", "TW0P", "Ts0P",
                    "Ts00", "TaLT", "TD00"]
        let catalog = SensorCatalog(keys: keys)
        XCTAssertEqual(catalog.groups[Sensor.cpu], ["Tp01", "Tp0W", "Te05"])
        XCTAssertEqual(catalog.groups[Sensor.gpu], ["Tg0e", "Tg1E"])
        XCTAssertEqual(catalog.groups[Sensor.ssd], ["TH0a", "TH0x"])
        XCTAssertEqual(catalog.groups[Sensor.battery], ["TB0T", "TB1T"])
        XCTAssertEqual(catalog.groups[Sensor.wifi], ["TW0P"])
        XCTAssertEqual(catalog.groups[Sensor.palmRest], ["Ts0P"])
        let values = catalog.summarize(["Tp01": 80, "Tp0W": 90, "Te05": 70, "Tg0e": 60, "Tg1E": 64, "TB0T": 30, "TB1T": 32])
        XCTAssertEqual(values[Sensor.cpu], 80)
        XCTAssertEqual(values[Sensor.cpuHottest], 90)
        XCTAssertEqual(values[Sensor.gpu], 62)
        XCTAssertEqual(values[Sensor.battery], 32)
        XCTAssertNil(values[Sensor.ssd])
    }

    func testSMCValues() {
        XCTAssertEqual(SMCValue.decode(type: "flt ", bytes: SMCValue.encode(3400, type: "flt ", size: 4)!), 3400)
        XCTAssertEqual(SMCValue.decode(type: "ui8 ", bytes: [1]), 1)
        XCTAssertEqual(SMCValue.decode(type: "ui16", bytes: [0x96, 0x00]), 38400)
        XCTAssertEqual(SMCValue.decode(type: "fpe2", bytes: SMCValue.encode(2000, type: "fpe2", size: 2)!), 2000)
        XCTAssertEqual(SMCValue.decode(type: "sp78", bytes: [0x2a, 0x80]), 42.5)
        XCTAssertNil(SMCValue.encode(300, type: "ui8 ", size: 1))
        XCTAssertNil(SMCValue.encode(.nan, type: "flt ", size: 4))
    }

    /// The real SMC of this Mac, read only.
    func testReadingThisMac() throws {
        guard let smc = try? SMC() else { throw XCTSkip("no SMC") }
        let fans = Fans(smc: smc).read()
        for fan in fans {
            XCTAssertGreaterThan(fan.maximum, fan.minimum)
        }
    }
}

/// The helper's temperatures while cores asleep at its start wake, and what its guard makes of them.
final class SensorWatchTests: XCTestCase {
    private let keys = ["Tp01", "Tp02", "Tp03", "Tp04", "Te05", "Tg0e", "Tg1E", "TH0x", "Ta01"]
    /// The values a part asleep gives.
    private let rubbish = [0, -4, 1.5, 2.2, 5.2]
    private let request = FanRequest(pid: 5, emergency: 95, targets: [.rpm(3000), .system])
    private let full = Guard.Decision.apply([.rpm(20_000), .rpm(20_000)], emergency: true)
    private var asked: Guard.Decision { .apply(request.targets, emergency: false) }

    /// One core awake at the start, everything else that counts asleep.
    private var cold: [String: Double] {
        ["Tp01": 60, "Tp02": rubbish[0], "Tp03": rubbish[1], "Tp04": rubbish[2], "Te05": rubbish[3], "Tg0e": rubbish[4],
         "Tg1E": 0, "TH0x": 40, "Ta01": 8.3]
    }

    private func watch() -> SensorWatch { SensorWatch(GrowingCatalog(keys: keys, values: cold)) }

    func testCoresAsleepAtTheStartCountOnceAwake() {
        var watch = watch(), guardian = Guard()
        var now = cold
        var (temperatures, woke) = watch.read(at: 0) { now[$0] }
        XCTAssertEqual(woke, [])
        XCTAssertEqual(temperatures[Sensor.cpu], 60)
        XCTAssertNil(temperatures[Sensor.gpu])
        XCTAssertEqual(guardian.decide(request: request, temperatures: temperatures, fanCount: 2), asked)

        // The others wake hot, the first stays mild: a catalog of the start would go on seeing 60 °C.
        now = ["Tp01": 60, "Tp02": 110, "Tp03": 112, "Tp04": 108, "Te05": 100, "Tg0e": 70, "Tg1E": 74, "TH0x": 41, "Ta01": 8.3]
        let once = SensorCatalog(keys: ["TH0x", "Tp01"]).summarize(now)
        XCTAssertEqual(once[Sensor.cpu], 60)
        (temperatures, woke) = watch.read(at: 1) { now[$0] }
        XCTAssertEqual(woke, ["Te05", "Tg0e", "Tg1E", "Tp02", "Tp03", "Tp04"])
        XCTAssertEqual(temperatures[Sensor.cpu], 98)
        XCTAssertEqual(temperatures[Sensor.cpuHottest], 112)
        XCTAssertEqual(temperatures[Sensor.gpu], 72)
        XCTAssertEqual(guardian.decide(request: request, temperatures: temperatures, fanCount: 2), full)
        XCTAssertEqual(watch.growing.waiting, ["Ta01"])
        // The next pass gives the same, nothing joins twice.
        let again = watch.read(at: 2) { now[$0] }
        XCTAssertEqual(again.woke, [])
        XCTAssertEqual(again.temperatures, temperatures)
    }

    /// A GPU that wakes hot raises the alarm though it was not there at the start.
    func testAGPUThatWakesHotRaisesTheAlarm() {
        var watch = watch(), guardian = Guard()
        var now = cold
        _ = watch.read(at: 0) { now[$0] }
        now["Tg0e"] = 99
        XCTAssertEqual(guardian.decide(request: request, temperatures: watch.read(at: 1) { now[$0] }.temperatures, fanCount: 2), full)
    }

    /// Rubbish raises no alarm, and hides none: neither from a core that never woke nor from one that sleeps again.
    func testRubbishNeitherRaisesNorHidesTheAlarm() {
        for value in rubbish + [-127, 10, 130, 200] {
            var watch = watch(), guardian = Guard()
            var now = cold
            for key in ["Tp02", "Tp03", "Tp04", "Te05", "Tg0e", "Tg1E"] { now[key] = value }
            let mild = watch.read(at: 0) { now[$0] }
            XCTAssertEqual(mild.woke, [], "\(value)")
            XCTAssertEqual(mild.temperatures[Sensor.cpu], 60, "\(value)")
            XCTAssertEqual(guardian.decide(request: request, temperatures: mild.temperatures, fanCount: 2), asked, "\(value)")
            // Beside the rubbish the only core awake gets hot.
            now["Tp01"] = 97
            XCTAssertEqual(guardian.decide(request: request, temperatures: watch.read(at: 1) { now[$0] }.temperatures, fanCount: 2), full, "\(value)")
            // Another wakes as hot, then sleeps again: its rubbish does not cool the average.
            now["Tp02"] = 97
            XCTAssertEqual(watch.read(at: 2) { now[$0] }.woke, ["Tp02"])
            now["Tp02"] = value
            let asleep = watch.read(at: 3) { now[$0] }.temperatures
            XCTAssertEqual(asleep[Sensor.cpu], 97, "\(value)")
            XCTAssertEqual(guardian.decide(request: request, temperatures: asleep, fanCount: 2), full, "\(value)")
        }
    }

    /// No believable temperature at all: the system's, as before, and Breeze's again once there is one.
    func testWithoutATemperatureTheFansAreTheSystems() {
        var watch = SensorWatch(GrowingCatalog(keys: keys, values: [:])), guardian = Guard()
        XCTAssertEqual(guardian.decide(request: request, temperatures: watch.read(at: 0) { _ in nil }.temperatures, fanCount: 2), .release)
        XCTAssertEqual(guardian.decide(request: request, temperatures: watch.read(at: 1) { _ in 0 }.temperatures, fanCount: 2), .release)
        XCTAssertEqual(guardian.decide(request: request, temperatures: watch.read(at: 2) { _ in 60 }.temperatures, fanCount: 2), asked)
        XCTAssertEqual(guardian.decide(request: request, temperatures: watch.read(at: 3) { _ in nil }.temperatures, fanCount: 2), .release)
    }

    func testWhichInstalledHelpersThisBreezeWorksWith() {
        XCTAssertTrue(Helper.isUsable(Helper.version))
        XCTAssertTrue(Helper.isUsable(2))
        XCTAssertFalse(Helper.isUsable(1))
        XCTAssertFalse(Helper.isUsable(Helper.version + 1))
    }

    /// This Mac's SMC, read only: the watch told that all cores but one and the GPU were asleep finds what a look finds.
    func testTheWatchFillsOnThisMac() throws {
        guard let smc = try? SMC() else { throw XCTSkip("no SMC") }
        let whole = GrowingCatalog.discover(smc)
        guard let cores = whole.catalog.groups[Sensor.cpu], cores.count > 1 else { throw XCTSkip("no cores to hide") }
        var watch = SensorWatch(GrowingCatalog(keys: whole.catalog.keys + whole.waiting, values: [cores[0]: 50]))
        let (temperatures, woke) = watch.read(at: 0, smc.number)
        XCTAssertGreaterThan(woke.count, 0)
        XCTAssertTrue(Set(watch.growing.catalog.keys).isSubset(of: whole.catalog.keys + whole.waiting))
        let average = try XCTUnwrap(temperatures[Sensor.cpu]), hottest = try XCTUnwrap(temperatures[Sensor.cpuHottest])
        XCTAssertTrue(Sensor.plausible(average))
        XCTAssertGreaterThanOrEqual(hottest, average)
    }
}
