import Foundation

/// What Breeze and its helper agree on. The helper is a small program that runs as root: `BreezeHelper`, installed once
/// with the administrator's password into /Library/PrivilegedHelperTools and kept running by launchd. It is the only part
/// that writes to the SMC, and it writes only what a running Breeze asks for in its request (Requests.swift), clamped
/// to each fan's own range. Everything else gives the fans back to the system: no Breeze, a Breeze that stopped
/// renewing its request, the Mac going to sleep, the helper starting or stopping, a temperature it cannot read. Above
/// the emergency threshold it runs every fan at full speed, whatever Breeze asked. What it decides is in Guard.swift.
public enum Helper {
    /// Raised whenever the helper or its launchd job changes. Breeze installs the helper again, which asks for the
    /// password once more, only when the installed one reports another number.
    public static let version = 3
    /// The oldest installed helper this Breeze still controls the fans through: it reads the same requests and keeps the
    /// same guard. Until the password is given, such a helper goes on with its work and Settings offers the new one.
    /// Raised with `version` when the request or the guard changes.
    public static let oldestUsable = 2

    public static func isUsable(_ version: Int) -> Bool {
        (oldestUsable ... self.version).contains(version)
    }

    public static let label = "com.breeze.app.helper"
    public static let executable = "/Library/PrivilegedHelperTools/com.breeze.app.helper"
    public static let launchDaemon = "/Library/LaunchDaemons/com.breeze.app.helper.plist"
    /// Root's folder for Breeze.
    public static let folder = "/Library/Application Support/Breeze"
    /// Anyone may add a file here (the folder is sticky, like /tmp), so the helper believes a request only when the PID
    /// in it is a live Breeze of the file's owner.
    public static let requests = folder + "/Requests"
    /// The helper inside Breeze.app, until it is installed.
    public static let bundledPath = "Contents/Helpers/BreezeHelper"

    /// How often the helper looks (seconds).
    public static let interval: TimeInterval = 1
    /// A request older than this is a Breeze that hangs or sleeps: its fans go back to the system. Breeze renews its
    /// request well within it.
    public static let freshness: TimeInterval = 20
    /// The emergency threshold the helper keeps when the request names none, and the highest it accepts, °C.
    public static let defaultEmergency = 100.0
    public static let emergencyRange = 70.0 ... 105.0
    /// How far the temperature must fall below the threshold before the emergency ends, °C.
    public static let emergencyHysteresis = 5.0

    /// The launchd job: the installed helper, kept running. It belongs to Breeze in the Login Items of System Settings.
    public static func launchDaemonPlist() -> Data {
        let job: [String: Any] = [
            "Label": label,
            "ProgramArguments": [executable],
            "RunAtLoad": true,
            "KeepAlive": true,
            "ThrottleInterval": 5,
            "AssociatedBundleIdentifiers": ["com.breeze.app"],
        ]
        // A dictionary of plain values always serializes.
        return try! PropertyListSerialization.data(fromPropertyList: job, format: .xml, options: 0)
    }

    /// The executable of a Breeze app, wherever the app is: …/Breeze.app/Contents/MacOS/Breeze.
    public static func isBreeze(executable path: String) -> Bool {
        path.hasSuffix("/Breeze.app/Contents/MacOS/Breeze")
    }
}
