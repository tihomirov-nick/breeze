import Foundation
import IOKit

/// The System Management Controller, through the AppleSMC driver: the keys of four letters it keeps (temperatures,
/// fans, power), each with a type and a few bytes of value. Anyone may read them; writing needs root.
///
/// The driver takes one structure of 80 bytes both ways (selector 2) and a command in it. The structure is built here
/// as bytes at fixed offsets, the layout of the driver's C structure on both architectures, rather than as a Swift
/// struct whose padding the compiler decides.
public final class SMC: @unchecked Sendable {
    public enum Failure: Error, Equatable {
        case notFound
        case open(kern_return_t)
        case call(kern_return_t)
        /// The SMC answered with an error byte: 132 (0x84) is "no such key", 135 a key that may not be written.
        case smc(UInt8)
        case badValue
    }

    /// The type and size of a key, as the SMC describes it.
    public struct KeyInfo: Equatable, Sendable {
        public let size: Int
        public let type: String
    }

    private var connection: io_connect_t = 0
    private var infos: [String: KeyInfo] = [:]
    private let lock = NSLock()

    public init() throws {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else { throw Failure.notFound }
        defer { IOObjectRelease(service) }
        let result = IOServiceOpen(service, mach_task_self_, 0, &connection)
        guard result == kIOReturnSuccess else { throw Failure.open(result) }
    }

    deinit {
        IOServiceClose(connection)
    }

    // MARK: Commands

    private enum Command: UInt8 {
        case read = 5
        case write = 6
        case keyAtIndex = 8
        case info = 9
    }

    private enum Offset {
        static let key = 0
        static let size = 28
        static let type = 32
        static let result = 40
        static let command = 42
        static let index = 44
        static let bytes = 48
        static let total = 80
    }

    private func call(_ command: Command, key: UInt32 = 0, size: Int = 0, index: UInt32 = 0,
                      bytes: [UInt8] = []) throws -> [UInt8] {
        var input = [UInt8](repeating: 0, count: Offset.total)
        Self.put(key, into: &input, at: Offset.key)
        Self.put(UInt32(size), into: &input, at: Offset.size)
        Self.put(index, into: &input, at: Offset.index)
        input[Offset.command] = command.rawValue
        for (i, byte) in bytes.prefix(32).enumerated() { input[Offset.bytes + i] = byte }
        var output = [UInt8](repeating: 0, count: Offset.total)
        var outputSize = Offset.total
        lock.lock()
        let result = IOConnectCallStructMethod(connection, 2, &input, Offset.total, &output, &outputSize)
        lock.unlock()
        guard result == kIOReturnSuccess else { throw Failure.call(result) }
        guard output[Offset.result] == 0 else { throw Failure.smc(output[Offset.result]) }
        return output
    }

    public func info(_ key: String) throws -> KeyInfo {
        lock.lock()
        let known = infos[key]
        lock.unlock()
        if let known { return known }
        let output = try call(.info, key: Self.code(key))
        let info = KeyInfo(size: Int(Self.get(output, at: Offset.size)), type: Self.name(Self.get(output, at: Offset.type)))
        guard info.size > 0, info.size <= 32 else { throw Failure.badValue }
        lock.lock()
        infos[key] = info
        lock.unlock()
        return info
    }

    /// The raw bytes of a key and its type.
    public func read(_ key: String) throws -> (type: String, bytes: [UInt8]) {
        let info = try info(key)
        let output = try call(.read, key: Self.code(key), size: info.size)
        return (info.type, Array(output[Offset.bytes ..< Offset.bytes + info.size]))
    }

    /// A key as a number, whatever its numeric type; nil when it is missing or not a number.
    public func number(_ key: String) -> Double? {
        guard let (type, bytes) = try? read(key) else { return nil }
        return SMCValue.decode(type: type, bytes: bytes)
    }

    /// Writes a number in the key's own type. Root only.
    public func write(_ key: String, _ value: Double) throws {
        let info = try info(key)
        guard let bytes = SMCValue.encode(value, type: info.type, size: info.size) else { throw Failure.badValue }
        _ = try call(.write, key: Self.code(key), size: info.size, bytes: bytes)
    }

    /// A key looked up once, for reading it often: its code and its type are not worked out again on every read.
    public struct Resolved: Sendable {
        public let key: String
        let code: UInt32
        let info: KeyInfo
    }

    public func resolve(_ key: String) -> Resolved? {
        (try? info(key)).map { Resolved(key: key, code: Self.code(key), info: $0) }
    }

    /// Several keys as numbers, in one go: one lock and the same two buffers for all of them. nil for a key that fails.
    /// The cheapest way to read the few hundred temperature keys again and again.
    public func numbers(_ keys: [Resolved]) -> [Double?] {
        var input = [UInt8](repeating: 0, count: Offset.total)
        var output = [UInt8](repeating: 0, count: Offset.total)
        var results: [Double?] = []
        results.reserveCapacity(keys.count)
        lock.lock()
        defer { lock.unlock() }
        for key in keys {
            for i in 0 ..< Offset.total { input[i] = 0 }
            Self.put(key.code, into: &input, at: Offset.key)
            Self.put(UInt32(key.info.size), into: &input, at: Offset.size)
            input[Offset.command] = Command.read.rawValue
            var outputSize = Offset.total
            let result = IOConnectCallStructMethod(connection, 2, &input, Offset.total, &output, &outputSize)
            guard result == kIOReturnSuccess, output[Offset.result] == 0 else {
                results.append(nil)
                continue
            }
            results.append(SMCValue.decode(type: key.info.type,
                                           bytes: Array(output[Offset.bytes ..< Offset.bytes + key.info.size])))
        }
        return results
    }

    /// Every key the SMC has, in its order.
    public func allKeys() -> [String] {
        guard let count = number("#KEY"), count > 0, count < 20_000 else { return [] }
        return (0 ..< UInt32(count)).compactMap { index in
            (try? call(.keyAtIndex, index: index)).map { Self.name(Self.get($0, at: Offset.key)) }
        }
    }

    // MARK: Bytes

    static func code(_ key: String) -> UInt32 {
        key.utf8.prefix(4).reduce(0) { $0 << 8 | UInt32($1) }
    }

    static func name(_ code: UInt32) -> String {
        String(decoding: [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: code >> $0) }, as: UTF8.self)
    }

    private static func put(_ value: UInt32, into bytes: inout [UInt8], at offset: Int) {
        withUnsafeBytes(of: value) { for i in 0 ..< 4 { bytes[offset + i] = $0[i] } }
    }

    private static func get(_ bytes: [UInt8], at offset: Int) -> UInt32 {
        bytes[offset ..< offset + 4].withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
    }
}

/// The SMC's numeric types. Apple silicon keeps temperatures and fan speeds as `flt ` (a float, little endian), Intel
/// Macs as fixed point (`fpe2`, `sp78`); counts and modes are unsigned integers, big endian.
public enum SMCValue {
    public static func decode(type: String, bytes: [UInt8]) -> Double? {
        switch type {
        case "flt ":
            guard bytes.count == 4 else { return nil }
            let value = Double(bytes.withUnsafeBytes { $0.loadUnaligned(as: Float.self) })
            return value.isFinite ? value : nil
        case "ui8 ", "flag":
            return bytes.first.map(Double.init)
        case "ui16", "ui32":
            return Double(bytes.reduce(UInt64(0)) { $0 << 8 | UInt64($1) })
        case "fpe2":
            guard bytes.count == 2 else { return nil }
            return Double(UInt16(bytes[0]) << 8 | UInt16(bytes[1])) / 4
        case "sp78":
            guard bytes.count == 2 else { return nil }
            return Double(Int16(bitPattern: UInt16(bytes[0]) << 8 | UInt16(bytes[1]))) / 256
        default:
            return nil
        }
    }

    public static func encode(_ value: Double, type: String, size: Int) -> [UInt8]? {
        guard value.isFinite else { return nil }
        switch type {
        case "flt " where size == 4:
            return withUnsafeBytes(of: Float(value)) { Array($0) }
        case "ui8 " where size == 1, "flag" where size == 1:
            guard value >= 0, value <= 255 else { return nil }
            return [UInt8(value.rounded())]
        case "ui16" where size == 2:
            guard value >= 0, value <= 65535 else { return nil }
            let number = UInt16(value.rounded())
            return [UInt8(number >> 8), UInt8(number & 0xff)]
        case "fpe2" where size == 2:
            guard value >= 0, value < 16384 else { return nil }
            let number = UInt16((value * 4).rounded())
            return [UInt8(number >> 8), UInt8(number & 0xff)]
        default:
            return nil
        }
    }
}
