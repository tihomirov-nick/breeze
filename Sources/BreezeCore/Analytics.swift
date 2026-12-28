import Foundation
import SQLite3

/// One row of the history, taken every `Analytics.interval` seconds: what the Mac was doing and how hot it was.
public struct AnalyticsSample: Equatable, Sendable {
    /// Seconds since 1970.
    public var time: Double
    /// The groups (CPU average and hottest core, GPU, SSD, battery), °C.
    public var cpu: Double?
    public var cpuMax: Double?
    public var gpu: Double?
    public var gpuMax: Double?
    public var ssd: Double?
    public var battery: Double?
    /// The hottest sensor of each part, °C, by `Part.rawValue`.
    public var parts: [String: Double] = [:]
    public var fans: [Double] = []
    /// What Breeze asked of each fan, RPM; nil: the system's.
    public var targets: [Int?] = []
    /// Each fan's mode: `system`, `manual`, `held` (the system's, held by the helper while the other is manual),
    /// `simulation` (Breeze computes but does not write) or `emergency`.
    public var modes: [String] = []
    public var preset: String?
    /// The rule that chose the preset, by its description; nil: the preset chosen by hand.
    public var rule: String?
    public var emergency = false
    /// Busy share of all CPU cores and of the GPU, %.
    public var cpuLoad: Double?
    public var gpuLoad: Double?
    public var onPower: Bool?
    public var batteryPercent: Int?
    /// What the whole Mac draws, W.
    public var power: Double?
    /// The app in front.
    public var app: String?
    /// The busiest processes over the last interval, % of one core.
    public var processes: [(name: String, cpu: Double)] = []

    public init(time: Double) {
        self.time = time
    }

    public static func == (a: AnalyticsSample, b: AnalyticsSample) -> Bool {
        a.time == b.time && a.cpu == b.cpu && a.fans == b.fans && a.preset == b.preset && a.app == b.app
            && a.processes.map(\.name) == b.processes.map(\.name)
    }
}

/// The history Breeze keeps of this Mac, for the window «Аналитика» and for export: a SQLite file in Application
/// Support, never sent anywhere. Every `interval` a sample (temperatures of the groups and parts, fans, preset, mode,
/// load, power, the app in front, the busiest processes), every `sensorsInterval` every sensor, and events (sleep,
/// wake, presets, emergencies…) as they happen. What is older than the days kept goes away.
///
/// Not thread-safe by itself: `Analytics` in the app calls it from one serial queue.
public final class AnalyticsStore: @unchecked Sendable {
    public static let interval: Double = 10
    public static let sensorsInterval: Double = 60
    /// Older than this, the history is thinned (`prune`): a sample a minute, every sensor every ten minutes.
    public static let fineDays: Double = 7

    public let url: URL
    private var db: OpaquePointer?
    private var sensorIndex: [String: Int] = [:]

    public init(url: URL) throws {
        self.url = url
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard sqlite3_open(url.path, &db) == SQLITE_OK else { throw Failure.open(String(cString: sqlite3_errmsg(db))) }
        try execute("""
            PRAGMA journal_mode = WAL;
            PRAGMA synchronous = NORMAL;
            CREATE TABLE IF NOT EXISTS samples (
                t REAL PRIMARY KEY, cpu REAL, cpu_max REAL, gpu REAL, gpu_max REAL, ssd REAL, battery REAL,
                fan0 REAL, fan1 REAL, target0 INTEGER, target1 INTEGER, mode0 TEXT, mode1 TEXT,
                preset TEXT, rule TEXT, emergency INTEGER, cpu_load REAL, gpu_load REAL,
                on_power INTEGER, battery_pct INTEGER, power_w REAL, app TEXT, parts TEXT, span REAL DEFAULT 10);
            CREATE TABLE IF NOT EXISTS processes (t REAL, name TEXT, cpu REAL);
            CREATE INDEX IF NOT EXISTS processes_t ON processes (t);
            CREATE TABLE IF NOT EXISTS events (t REAL, kind TEXT, detail TEXT);
            CREATE INDEX IF NOT EXISTS events_t ON events (t);
            CREATE TABLE IF NOT EXISTS sensor_names (idx INTEGER PRIMARY KEY, id TEXT UNIQUE, title TEXT);
            CREATE TABLE IF NOT EXISTS sensors (t REAL PRIMARY KEY, data BLOB);
            """)
        // `span` came after the first builds of the history.
        var columns: Set<String> = []
        try query("PRAGMA table_info(samples)") { columns.insert($0.text(1) ?? "") }
        if !columns.contains("span") { try execute("ALTER TABLE samples ADD COLUMN span REAL DEFAULT 10") }
        try query("SELECT idx, id FROM sensor_names") { row in
            sensorIndex[row.text(1) ?? ""] = row.int(0)
        }
    }

    deinit {
        sqlite3_close(db)
    }

    public enum Failure: Error {
        case open(String)
        case sql(String)
    }

    // MARK: Writing

    public func record(_ s: AnalyticsSample) throws {
        try execute("BEGIN")
        defer { try? execute("COMMIT") }
        // «part=value» pairs, short: a JSON object would take three times the room on every row.
        let parts = s.parts.isEmpty ? nil : s.parts.sorted { $0.key < $1.key }
            .map { "\($0.key)=\(String(format: "%.1f", $0.value))" }.joined(separator: " ")
        try run("""
            INSERT OR REPLACE INTO samples (\(Self.columns.joined(separator: ", ")), span)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """, [s.time, r(s.cpu), r(s.cpuMax), r(s.gpu), r(s.gpuMax), r(s.ssd), r(s.battery),
                  s.fans.first.map { $0.rounded() }, s.fans.dropFirst().first.map { $0.rounded() }, s.targets.first ?? nil, s.targets.dropFirst().first ?? nil,
                  s.modes.first, s.modes.dropFirst().first, s.preset, s.rule, s.emergency ? 1 : 0,
                  r(s.cpuLoad), r(s.gpuLoad), s.onPower.map { $0 ? 1 : 0 }, s.batteryPercent, r(s.power), s.app, parts,
                  Self.interval])
        for process in s.processes {
            try run("INSERT INTO processes VALUES (?, ?, ?)", [s.time, process.name, r(process.cpu)])
        }
    }

    /// Tenths are plenty for the history, and keep the file small.
    private func r(_ value: Double?) -> Double? {
        value.map { ($0 * 10).rounded() / 10 }
    }

    public func event(_ kind: String, _ detail: String? = nil, at time: Double = Date().timeIntervalSince1970) throws {
        try run("INSERT INTO events VALUES (?, ?, ?)", [time, kind, detail])
    }

    /// Every sensor at once, in tenths of a degree (two bytes each), by a stable index of its id.
    public func recordSensors(_ values: [(id: String, title: String, value: Double)], at time: Double) throws {
        try execute("BEGIN")
        defer { try? execute("COMMIT") }
        for (id, title, _) in values where sensorIndex[id] == nil {
            let idx = sensorIndex.count
            try run("INSERT OR IGNORE INTO sensor_names VALUES (?, ?, ?)", [idx, id, title])
            sensorIndex[id] = idx
        }
        var data = [Int16](repeating: .min, count: sensorIndex.count)
        for (id, _, value) in values {
            data[sensorIndex[id]!] = Int16(clamping: Int((value * 10).rounded()))
        }
        try run("INSERT OR REPLACE INTO sensors VALUES (?, ?)", [time, data.withUnsafeBytes { Data($0) }])
    }

    /// Removes what is older than `days`, and thins what is older than `fineDays`: of each minute one sample stays,
    /// standing for the whole minute (`span`), with the hottest core of that minute, so peaks survive; the processes
    /// of the samples gone go with them; every sensor stays every ten minutes. About 90 MB for 90 days instead of 400.
    public func prune(days: Int, now: Double = Date().timeIntervalSince1970) throws {
        let limit = now - Double(days) * 86400
        try execute("BEGIN")
        do {
            for table in ["samples", "processes", "events", "sensors"] {
                try run("DELETE FROM \(table) WHERE t < ?", [limit])
            }
            let fine = now - Self.fineDays * 86400
            try run("""
                UPDATE samples SET span = 60,
                    cpu_max = (SELECT MAX(s.cpu_max) FROM samples s WHERE s.t >= samples.t AND s.t < samples.t + 60),
                    gpu_max = (SELECT MAX(s.gpu_max) FROM samples s WHERE s.t >= samples.t AND s.t < samples.t + 60)
                WHERE t < ?1 AND span < 60 AND CAST(t AS INTEGER) % 60 < 10
                """, [fine])
            try run("DELETE FROM samples WHERE t < ?1 AND span < 60", [fine])
            try run("DELETE FROM processes WHERE t < ?1 AND t NOT IN (SELECT t FROM samples WHERE t < ?1)", [fine])
            try run("DELETE FROM sensors WHERE t < ?1 AND CAST(t AS INTEGER) % 600 >= 60", [fine])
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
        try execute("PRAGMA wal_checkpoint(TRUNCATE)")
    }

    static let columns = ["t", "cpu", "cpu_max", "gpu", "gpu_max", "ssd", "battery", "fan0", "fan1", "target0", "target1",
                          "mode0", "mode1", "preset", "rule", "emergency", "cpu_load", "gpu_load", "on_power",
                          "battery_pct", "power_w", "app", "parts"]

    public func eraseAll() throws {
        try execute("DELETE FROM samples; DELETE FROM processes; DELETE FROM events; DELETE FROM sensors; VACUUM;")
    }

    /// The file and its journal, bytes.
    public var size: Int {
        [url.path, url.path + "-wal", url.path + "-shm"].reduce(0) { total, path in
            total + ((try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int) ?? 0)
        }
    }

    // MARK: Reading

    public struct Point: Equatable, Sendable {
        public var time: Double
        public var cpu: Double?
        public var cpuMax: Double?
        public var gpu: Double?
        public var fan: Double?
        public var cpuLoad: Double?
        public var power: Double?
    }

    /// The samples since `from`, averaged in about `points` buckets (the hottest core: its maximum).
    public func series(from: Double, to: Double, points: Int = 300) throws -> [Point] {
        let bucket = max((to - from) / Double(points), Self.interval)
        var result: [Point] = []
        try query("""
            SELECT CAST(t / ?1 AS INTEGER) * ?1 AS b, AVG(cpu), MAX(cpu_max), AVG(gpu), AVG((fan0 + COALESCE(fan1, fan0)) / 2),
                   AVG(cpu_load), AVG(power_w)
            FROM samples WHERE t >= ?2 AND t <= ?3 GROUP BY b ORDER BY b
            """, [bucket, from, to]) { row in
            result.append(Point(time: row.double(0) ?? 0, cpu: row.double(1), cpuMax: row.double(2), gpu: row.double(3),
                                fan: row.double(4), cpuLoad: row.double(5), power: row.double(6)))
        }
        return result
    }

    public struct Group: Equatable, Sendable, Identifiable {
        public var name: String
        /// How long, seconds.
        public var seconds: Double
        public var cpu: Double?
        public var cpuMax: Double?
        public var gpu: Double?
        public var fan: Double?
        /// Degrees above 60 °C of the CPU average summed over time, °C·s: how much it heated the Mac.
        public var heat: Double
        /// For processes: CPU time used, seconds of one core.
        public var cpuTime: Double?
        public var id: String { name }
    }

    /// The apps in front: how long, how hot, how much heat, the hottest first.
    public func apps(from: Double, to: Double, limit: Int = 10) throws -> [Group] {
        try groups(column: "app", from: from, to: to, order: "heat DESC", limit: limit)
    }

    /// The presets in force: how long, the temperatures and the fan speeds under each.
    public func presets(from: Double, to: Double) throws -> [Group] {
        try groups(column: "preset", from: from, to: to, order: "seconds DESC", limit: 20)
    }

    private func groups(column: String, from: Double, to: Double, order: String, limit: Int) throws -> [Group] {
        var result: [Group] = []
        try query("""
            SELECT \(column), SUM(span) AS seconds, AVG(cpu), MAX(cpu_max), AVG(gpu),
                   AVG((fan0 + COALESCE(fan1, fan0)) / 2), SUM(MAX(COALESCE(cpu, 0) - 60, 0) * span) AS heat
            FROM samples WHERE t >= ?1 AND t <= ?2 AND \(column) IS NOT NULL
            GROUP BY \(column) ORDER BY \(order) LIMIT ?4
            """, [from, to, nil, limit]) { row in
            result.append(Group(name: row.text(0) ?? "", seconds: row.double(1) ?? 0, cpu: row.double(2),
                                cpuMax: row.double(3), gpu: row.double(4), fan: row.double(5), heat: row.double(6) ?? 0))
        }
        return result
    }

    /// The processes that used the most CPU time, with the temperatures while they ran.
    public func processes(from: Double, to: Double, limit: Int = 10) throws -> [Group] {
        var result: [Group] = []
        try query("""
            SELECT p.name, SUM(s.span), AVG(s.cpu), MAX(s.cpu_max), AVG(s.gpu), AVG((s.fan0 + COALESCE(s.fan1, s.fan0)) / 2),
                   SUM(MAX(COALESCE(s.cpu, 0) - 60, 0) * p.cpu / 100 * s.span), SUM(p.cpu / 100 * s.span) AS cpu_time
            FROM processes p JOIN samples s ON s.t = p.t
            WHERE p.t >= ?1 AND p.t <= ?2 GROUP BY p.name ORDER BY cpu_time DESC LIMIT ?4
            """, [from, to, nil, limit]) { row in
            result.append(Group(name: row.text(0) ?? "", seconds: row.double(1) ?? 0, cpu: row.double(2),
                                cpuMax: row.double(3), gpu: row.double(4), fan: row.double(5), heat: row.double(6) ?? 0,
                                cpuTime: row.double(7)))
        }
        return result
    }

    public struct Hour: Equatable, Sendable, Identifiable {
        public var hour: Int
        public var cpu: Double
        public var fan: Double?
        public var id: Int { hour }
    }

    /// The CPU average and the fans by hour of the day, local time.
    public func hours(from: Double, to: Double) throws -> [Hour] {
        var result: [Hour] = []
        try query("""
            SELECT CAST(strftime('%H', t, 'unixepoch', 'localtime') AS INTEGER) AS h, AVG(cpu), AVG((fan0 + COALESCE(fan1, fan0)) / 2)
            FROM samples WHERE t >= ?1 AND t <= ?2 AND cpu IS NOT NULL GROUP BY h ORDER BY h
            """, [from, to]) { row in
            result.append(Hour(hour: row.int(0), cpu: row.double(1) ?? 0, fan: row.double(2)))
        }
        return result
    }

    /// Seconds the CPU average spent at or above each threshold, and the hottest core at or above 100 °C.
    public func timeAbove(_ thresholds: [Double], from: Double, to: Double) throws -> (total: Double, above: [Double], core100: Double) {
        var total = 0.0, above = [Double](repeating: 0, count: thresholds.count), core = 0.0
        let sums = thresholds.enumerated().map { "SUM((cpu >= ?\($0.offset + 3)) * span)" }.joined(separator: ", ")
        try query("SELECT SUM(span), SUM((cpu_max >= 100) * span)\(sums.isEmpty ? "" : ", " + sums) FROM samples WHERE t >= ?1 AND t <= ?2",
                  [from, to] + thresholds) { row in
            total = row.double(0) ?? 0
            core = row.double(1) ?? 0
            for i in thresholds.indices { above[i] = row.double(i + 2) ?? 0 }
        }
        return (total, above, core)
    }

    public struct Peak: Equatable, Sendable, Identifiable {
        public var time: Double
        public var cpuMax: Double
        public var cpu: Double?
        public var app: String?
        public var preset: String?
        public var id: Double { time }
    }

    /// The hottest moments, at least `apart` seconds from each other.
    public func peaks(from: Double, to: Double, count: Int = 5, apart: Double = 600) throws -> [Peak] {
        var found: [Peak] = []
        try query("""
            SELECT t, cpu_max, cpu, app, preset FROM samples WHERE t >= ?1 AND t <= ?2 AND cpu_max IS NOT NULL
            ORDER BY cpu_max DESC LIMIT 500
            """, [from, to]) { row in
            let peak = Peak(time: row.double(0) ?? 0, cpuMax: row.double(1) ?? 0, cpu: row.double(2), app: row.text(3),
                            preset: row.text(4))
            if found.count < count, !found.contains(where: { abs($0.time - peak.time) < apart }) { found.append(peak) }
        }
        return found
    }

    /// When the history begins, seconds since 1970; nil: empty.
    public func firstTime() throws -> Double? {
        var first: Double?
        try query("SELECT MIN(t) FROM samples") { first = $0.double(0) }
        return first
    }

    // MARK: Export

    /// Writes the period as CSV files into `folder`: samples, processes, events and every sensor (a column each).
    /// Comma separated, a dot for decimals, times as local «yyyy-MM-dd HH:mm:ss» and as seconds since 1970.
    public func export(from: Double, to: Double, into folder: URL) throws -> [URL] {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        func time(_ t: Double?) -> String { t.map { formatter.string(from: Date(timeIntervalSince1970: $0)) } ?? "" }
        var files: [URL] = []

        func write(_ name: String, header: [String], sql: String, row: (Row) -> [String]) throws {
            var text = header.map(Self.csv).joined(separator: ",") + "\n"
            try query(sql, [from, to]) { text += row($0).map(Self.csv).joined(separator: ",") + "\n" }
            let file = folder.appendingPathComponent(name)
            try text.write(to: file, atomically: true, encoding: .utf8)
            files.append(file)
        }

        let columns = Self.columns + ["span"]
        try write("samples.csv", header: ["time", "unix"] + columns.dropFirst(),
                  sql: "SELECT \(columns.joined(separator: ", ")) FROM samples WHERE t >= ?1 AND t <= ?2 ORDER BY t") { row in
            [time(row.double(0)), row.string(0)] + (1 ..< columns.count).map(row.string)
        }
        try write("processes.csv", header: ["time", "unix", "process", "cpu_percent"],
                  sql: "SELECT t, name, cpu FROM processes WHERE t >= ?1 AND t <= ?2 ORDER BY t, cpu DESC") { row in
            [time(row.double(0)), row.string(0), row.string(1), row.string(2)]
        }
        try write("events.csv", header: ["time", "unix", "event", "detail"],
                  sql: "SELECT t, kind, detail FROM events WHERE t >= ?1 AND t <= ?2 ORDER BY t") { row in
            [time(row.double(0)), row.string(0), row.string(1), row.string(2)]
        }
        var names: [(Int, String)] = []
        try query("SELECT idx, id, title FROM sensor_names ORDER BY idx") { names.append(($0.int(0), "\($0.text(2) ?? "") [\($0.text(1) ?? "")]")) }
        try write("sensors.csv", header: ["time", "unix"] + names.map(\.1),
                  sql: "SELECT t, data FROM sensors WHERE t >= ?1 AND t <= ?2 ORDER BY t") { row in
            let values = row.int16s(1)
            return [time(row.double(0)), row.string(0)] + names.map { idx, _ in
                idx < values.count && values[idx] != .min ? String(format: "%.1f", Double(values[idx]) / 10) : ""
            }
        }
        return files
    }

    static func csv(_ field: String) -> String {
        field.contains(where: { $0 == "," || $0 == "\"" || $0 == "\n" })
            ? "\"" + field.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : field
    }

    // MARK: SQLite

    public struct Row {
        let statement: OpaquePointer?

        func isNull(_ i: Int) -> Bool { sqlite3_column_type(statement, Int32(i)) == SQLITE_NULL }
        func double(_ i: Int) -> Double? { isNull(i) ? nil : sqlite3_column_double(statement, Int32(i)) }
        func int(_ i: Int) -> Int { Int(sqlite3_column_int64(statement, Int32(i))) }
        func text(_ i: Int) -> String? { sqlite3_column_text(statement, Int32(i)).map { String(cString: $0) } }
        /// Any column as text for CSV: numbers without trailing zeros, null as empty.
        func string(_ i: Int) -> String {
            switch sqlite3_column_type(statement, Int32(i)) {
            case SQLITE_NULL: return ""
            case SQLITE_INTEGER: return String(sqlite3_column_int64(statement, Int32(i)))
            case SQLITE_FLOAT:
                let value = sqlite3_column_double(statement, Int32(i))
                return value == value.rounded() && abs(value) < 1e15 ? String(Int64(value)) : String(format: "%.2f", value)
            default: return text(i) ?? ""
            }
        }
        func int16s(_ i: Int) -> [Int16] {
            guard let bytes = sqlite3_column_blob(statement, Int32(i)) else { return [] }
            let count = Int(sqlite3_column_bytes(statement, Int32(i))) / 2
            return Array(UnsafeBufferPointer(start: bytes.assumingMemoryBound(to: Int16.self), count: count))
        }
    }

    private func execute(_ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw Failure.sql(String(cString: sqlite3_errmsg(db))) }
    }

    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private func prepare(_ sql: String, _ values: [Any?]) throws -> OpaquePointer? {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            throw Failure.sql(String(cString: sqlite3_errmsg(db)))
        }
        for (i, value) in values.enumerated() {
            let index = Int32(i + 1)
            switch value {
            case nil: sqlite3_bind_null(statement, index)
            case let v as Double: sqlite3_bind_double(statement, index, v)
            case let v as Int: sqlite3_bind_int64(statement, index, Int64(v))
            case let v as String: sqlite3_bind_text(statement, index, v, -1, Self.transient)
            case let v as Data: _ = v.withUnsafeBytes { sqlite3_bind_blob(statement, index, $0.baseAddress, Int32(v.count), Self.transient) }
            default: sqlite3_bind_null(statement, index)
            }
        }
        return statement
    }

    private func run(_ sql: String, _ values: [Any?]) throws {
        let statement = try prepare(sql, values)
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_DONE else { throw Failure.sql(String(cString: sqlite3_errmsg(db))) }
    }

    private func query(_ sql: String, _ values: [Any?] = [], _ each: (Row) -> Void) throws {
        let statement = try prepare(sql, values)
        defer { sqlite3_finalize(statement) }
        while true {
            let step = sqlite3_step(statement)
            if step == SQLITE_DONE { return }
            guard step == SQLITE_ROW else { throw Failure.sql(String(cString: sqlite3_errmsg(db))) }
            each(Row(statement: statement))
        }
    }
}
