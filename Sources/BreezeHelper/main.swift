// Breeze's helper. launchd keeps it running as root. Once a second it reads the request of a running Breeze and the
// temperatures, lets `Guard` decide, and makes the fans follow; with no request the fans are the system's. It gives the
// fans back to the system when it starts (whatever a crash left), before the Mac sleeps and when it is stopped. It takes
// no arguments and reads nothing from its environment. Anyone else who runs it only learns its version: that is how
// Breeze tells whether the installed helper is the one it ships.
import BreezeHelperCore
import Darwin
import Foundation
import IOKit
import IOKit.pwr_mgt
import os

guard geteuid() == 0 else {
    print(Helper.version)
    exit(0)
}

let log = Logger(subsystem: Helper.label, category: "fans")

guard let smc = try? SMC() else {
    log.error("the SMC cannot be opened")
    exit(1)
}
let fans = Fans(smc: smc)
let fanCount = fans.count

final class State: @unchecked Sendable {
    var guardian = Guard()
    var sleeping = false
    /// The sensors asleep now join later, as the passes see them wake.
    var sensors: SensorWatch
    var last: Guard.Decision = .release
    var lastProblems: [String] = []
    /// The speeds the system gave the fans just before Breeze took them (see `Guard.holdSystemFans`).
    var snapshot: [Double] = []

    init(sensors: SensorWatch) {
        self.sensors = sensors
    }
}
let state = State(sensors: SensorWatch(.discover(smc)))

func release(_ why: String) {
    let problems = fans.release()
    if problems.isEmpty {
        log.notice("fans back to the system: \(why, privacy: .public)")
    } else {
        log.error("giving the fans back (\(why, privacy: .public)) failed: \(problems.joined(separator: "; "), privacy: .public)")
    }
}

func sensorCounts() -> String {
    let growing = state.sensors.growing
    let groups = growing.catalog.available.map { "\($0) \(growing.catalog.groups[$0]!.count)" }.joined(separator: ", ")
    return "\(growing.catalog.keys.count) sensors, \(growing.waiting.count) waiting; \(groups)"
}

release("the helper starts")
log.notice("helper \(Helper.version) runs: \(fanCount) fans, \(sensorCounts(), privacy: .public)")

func pass() {
    guard !state.sleeping else { return }
    let request = HelperRequest.live(in: Helper.requests, processes: SystemProcesses())
    let (temperatures, woke) = state.sensors.read(at: ProcessInfo.processInfo.systemUptime, smc.number)
    if !woke.isEmpty {
        log.notice("woke \(woke.count) (\(woke.prefix(8).joined(separator: " "), privacy: .public)): \(sensorCounts(), privacy: .public)")
    }
    let decision = state.guardian.decide(request: request, temperatures: temperatures, fanCount: fanCount)
    if decision != state.last {
        switch decision {
        case .release: log.notice("release")
        case .apply(let targets, let emergency):
            log.notice("apply \(String(describing: targets), privacy: .public)\(emergency ? " EMERGENCY" : "", privacy: .public)")
        }
    }
    switch decision {
    case .release:
        if state.last != .release || fans.anythingForced { release("no request") }
    case .apply(let asked, _):
        if state.last == .release || state.snapshot.isEmpty { state.snapshot = fans.read().map(\.rpm) }
        let targets = fans.hasTestMode ? Guard.holdSystemFans(asked, snapshot: state.snapshot) : asked
        let problems = fans.apply(targets)
        if problems != state.lastProblems, !problems.isEmpty {
            log.error("not yet: \(problems.joined(separator: "; "), privacy: .public)")
        }
        state.lastProblems = problems
    }
    state.last = decision
}

// Stopped by launchd (bootout, shutdown, an update of the helper): the fans go back first.
var signalSources: [DispatchSourceSignal] = []
for sig in [SIGTERM, SIGINT, SIGHUP] {
    signal(sig, SIG_IGN)
    let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
    source.setEventHandler {
        release("the helper stops")
        exit(0)
    }
    source.resume()
    signalSources.append(source)
}

// The messages of IOMessage.h, macros Swift does not import: iokit_common_msg(0x270), (0x280) and (0x300).
let canSystemSleep: UInt32 = 0xE000_0270
let systemWillSleep: UInt32 = 0xE000_0280
let systemHasPoweredOn: UInt32 = 0xE000_0300

// Sleep: the fans go back before the Mac sleeps; after it wakes Breeze renews its request and the passes go on.
var rootPort: io_connect_t = 0
var notifier: io_object_t = 0
var notifyPort: IONotificationPortRef?
rootPort = IORegisterForSystemPower(nil, &notifyPort, { _, _, message, argument in
    switch message {
    case canSystemSleep:
        IOAllowPowerChange(rootPort, Int(bitPattern: argument))
    case systemWillSleep:
        state.sleeping = true
        release("the Mac goes to sleep")
        state.last = .release
        IOAllowPowerChange(rootPort, Int(bitPattern: argument))
    case systemHasPoweredOn:
        state.sleeping = false
    default:
        break
    }
}, &notifier)
if let notifyPort {
    IONotificationPortSetDispatchQueue(notifyPort, .main)
} else {
    log.error("no sleep notifications")
}

let timer = DispatchSource.makeTimerSource(queue: .main)
timer.schedule(deadline: .now() + Helper.interval, repeating: Helper.interval, leeway: .milliseconds(100))
timer.setEventHandler(handler: pass)
timer.resume()
dispatchMain()
