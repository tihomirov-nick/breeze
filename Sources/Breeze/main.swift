import AppKit
import BreezeCore

Localization.apply()

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let arguments = CommandLine.arguments
    // Draws the panel, Settings and the icon into one picture without showing anything on screen, then quits.
    if let i = arguments.firstIndex(of: "--render-previews"), i + 1 < arguments.count {
        app.setActivationPolicy(.prohibited)
        PreviewRenderer.run(into: URL(fileURLWithPath: arguments[i + 1], isDirectory: true))
        exit(0)
    }
    // The sensors and fans as Breeze reads them, and a run of the engine over a made-up scenario: text, then quit.
    if arguments.contains("--sensors") {
        CommandLine.printSensors()
        exit(0)
    }
    if arguments.contains("--install-helper") {
        CommandLine.installHelper()
        exit(0)
    }
    if let i = arguments.firstIndex(of: "--fan-test"), i + 3 < arguments.count,
       let fan = Int(arguments[i + 1]), let rpm = Int(arguments[i + 2]), let seconds = Int(arguments[i + 3]) {
        CommandLine.fanTest(fan: fan, rpm: rpm, seconds: seconds)
        exit(0)
    }
    if arguments.contains("--benchmark") {
        CommandLine.benchmark()
        exit(0)
    }
    if arguments.contains("--simulate") {
        CommandLine.printSimulation()
        exit(0)
    }
    #if MOTION_CHECK
    if arguments.contains("--motion-check") {
        app.setActivationPolicy(.accessory)
        Task { await MotionCheck.run() }
        app.run()
    }
    #endif
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}
