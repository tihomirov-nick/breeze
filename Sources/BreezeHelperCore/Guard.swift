import Foundation

/// The helper's decision on each pass, apart from the SMC so tests can follow it. From Breeze's request (if a live
/// one renews it) and the temperatures, it gives the targets for the fans, or nil: give every fan back to the system.
///
/// - No request: the system's, always.
/// - A request: its targets, unless the hottest of the CPU and the GPU reaches the emergency threshold; then every fan
///   at full speed until it has fallen `Helper.emergencyHysteresis` below. The threshold is Breeze's, clamped to
///   `Helper.emergencyRange`; while any fan is forced the helper keeps one even if Breeze asks for none.
/// - Any fan forced but no temperature to watch: the system's. Better the system's curve than a blind one.
public struct Guard {
    public private(set) var emergency = false

    public init() {}

    public enum Decision: Equatable {
        /// Every fan to the system.
        case release
        /// These targets; `emergency` says they are the emergency's full speed.
        case apply([FanTarget], emergency: Bool)
    }

    public mutating func decide(request: FanRequest?, temperatures: [String: Double], fanCount: Int) -> Decision {
        guard let request else {
            emergency = false
            return .release
        }
        let forced = request.targets.contains { $0 != .system }
        let threshold: Double? = request.emergency.map { min(max($0, Helper.emergencyRange.lowerBound), Helper.emergencyRange.upperBound) }
            ?? (forced ? Helper.defaultEmergency : nil)
        let hottest = Sensor.guarded.compactMap { temperatures[$0] }.max()
        if let threshold {
            if let hottest {
                emergency = hottest >= threshold || (emergency && hottest > threshold - Helper.emergencyHysteresis)
            } else if forced {
                emergency = false
                return .release
            }
        } else {
            emergency = false
        }
        if emergency {
            return .apply(Array(repeating: .rpm(20_000), count: fanCount), emergency: true)
        }
        return forced ? .apply(request.targets, emergency: false) : .release
    }

    /// On Apple silicon the unlock key takes every fan from the system at once: a fan asked to stay the system's while
    /// another is forced is left at whatever target it had, and no longer follows the temperature (seen on an M4 Pro:
    /// the right fan fell from 5300 to 2500 rpm at 93 °C). So such a fan is held instead: at least at the speed the
    /// system gave it just before the unlock (`snapshot`), and never slower than the fastest forced fan.
    public static func holdSystemFans(_ targets: [FanTarget], snapshot: [Double]) -> [FanTarget] {
        let forced = targets.compactMap { target -> Int? in
            if case .rpm(let rpm) = target { return rpm }
            return nil
        }
        guard let fastest = forced.max() else { return targets }
        return targets.enumerated().map { i, target in
            guard target == .system else { return target }
            let before = i < snapshot.count ? Int(snapshot[i].rounded()) : fastest
            return .rpm(max(before, fastest))
        }
    }
}
