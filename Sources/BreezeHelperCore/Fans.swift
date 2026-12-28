import Foundation

/// A fan as the SMC describes it: FnAc the speed now, FnMn and FnMx the range, FnTg the target, FnMd the mode
/// (0 the system's, 1 forced).
public struct FanState: Equatable, Sendable, Codable {
    public var index: Int
    public var rpm: Double
    public var minimum: Double
    public var maximum: Double
    public var target: Double
    public var forced: Bool

    public init(index: Int, rpm: Double, minimum: Double, maximum: Double, target: Double, forced: Bool) {
        self.index = index
        self.rpm = rpm
        self.minimum = minimum
        self.maximum = maximum
        self.target = target
        self.forced = forced
    }

    /// A speed inside the fan's own range.
    public func clamp(_ rpm: Double) -> Double {
        min(max(rpm, minimum), maximum)
    }
}

/// What Breeze wants of one fan: the system's control, or a speed.
public enum FanTarget: Equatable, Sendable, Codable {
    case system
    case rpm(Int)
}

/// The fans through the SMC. Reading works for anyone; `apply` and `release` only as root, in the helper.
///
/// How the SMC of Apple silicon lets go of a fan: the system's thermal control (thermalmonitord) holds the fans while
/// the key Ftst ("fan test") is 0. With Ftst at 1 a fan's mode FnMd may be set to 1, at times only after a few seconds,
/// and then the SMC follows FnTg. Giving them back is the other way round: every FnMd to 0, then Ftst to 0, and the
/// system takes over again within a second. Intel Macs have no Ftst and take FnMd at once.
public struct Fans {
    public let smc: SMC

    public init(smc: SMC) {
        self.smc = smc
    }

    public var count: Int {
        Int(smc.number("FNum") ?? 0)
    }

    public func read() -> [FanState] {
        (0 ..< min(count, 8)).compactMap { i in
            guard let rpm = smc.number("F\(i)Ac"), let minimum = smc.number("F\(i)Mn"),
                  let maximum = smc.number("F\(i)Mx"), maximum > 0 else { return nil }
            return FanState(index: i, rpm: max(rpm, 0), minimum: minimum, maximum: maximum,
                            target: smc.number("F\(i)Tg") ?? 0, forced: (smc.number("F\(i)Md") ?? 0) == 1)
        }
    }

    /// Whether the SMC has the unlock key of Apple silicon.
    public var hasTestMode: Bool {
        (try? smc.info("Ftst")) != nil
    }

    public var testMode: Bool {
        smc.number("Ftst") == 1
    }

    /// Makes the fans follow `targets` (one per fan; a missing one is the system's). Speeds are clamped to the fan's
    /// range. Returns what did not take yet: on Apple silicon a fan may refuse the forced mode for a few seconds after
    /// Ftst goes to 1, so the caller tries again on its next pass.
    @discardableResult
    public func apply(_ targets: [FanTarget]) -> [String] {
        let fans = read()
        let wanted = fans.map { fan in fan.index < targets.count ? targets[fan.index] : .system }
        guard wanted.contains(where: { $0 != .system }) else { return release() }
        var problems: [String] = []
        if hasTestMode, !testMode {
            do { try smc.write("Ftst", 1) } catch { problems.append("Ftst: \(error)") }
        }
        for (fan, target) in zip(fans, wanted) {
            let i = fan.index
            switch target {
            case .system:
                if fan.forced {
                    do { try smc.write("F\(i)Md", 0) } catch { problems.append("F\(i)Md=0: \(error)") }
                }
            case .rpm(let rpm):
                let speed = fan.clamp(Double(rpm)).rounded()
                if !fan.forced {
                    do { try smc.write("F\(i)Md", 1) } catch {
                        problems.append("F\(i)Md=1: \(error)")
                        continue
                    }
                }
                if abs(fan.target - speed) >= 1 {
                    do { try smc.write("F\(i)Tg", speed) } catch { problems.append("F\(i)Tg: \(error)") }
                }
            }
        }
        return problems
    }

    /// Gives every fan back to the system. Safe to call any time; does nothing when nothing is forced.
    @discardableResult
    public func release() -> [String] {
        var problems: [String] = []
        for fan in read() where fan.forced {
            do { try smc.write("F\(fan.index)Md", 0) } catch { problems.append("F\(fan.index)Md=0: \(error)") }
        }
        if hasTestMode, testMode {
            do { try smc.write("Ftst", 0) } catch { problems.append("Ftst=0: \(error)") }
        }
        return problems
    }

    /// Something is left forced: a fan's mode or the unlock key.
    public var anythingForced: Bool {
        read().contains(where: \.forced) || (hasTestMode && testMode)
    }
}
