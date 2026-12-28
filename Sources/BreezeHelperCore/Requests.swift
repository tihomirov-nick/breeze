import Darwin
import Foundation

/// What the helper learns about processes. The system answers in `SystemProcesses`; tests give a list of their own.
public protocol ProcessTable {
    /// The PIDs of the processes running now.
    func pids() -> [pid_t]
    /// The executable and the user of a live process; nil when no process has this PID (a zombie counts as none).
    func process(_ pid: pid_t) -> (executable: String, uid: uid_t)?
}

/// The live processes, from the kernel: proc_pidinfo for the user and the state, proc_pidpath for the executable.
public struct SystemProcesses: ProcessTable {
    public init() {}

    public func pids() -> [pid_t] {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(count) + 64)
        let found = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        return found > 0 ? Array(pids.prefix(Int(found))) : []
    }

    public func process(_ pid: pid_t) -> (executable: String, uid: uid_t)? {
        guard pid > 1 else { return nil }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size, info.pbi_status != UInt32(SZOMB) else { return nil }
        var path = [CChar](repeating: 0, count: Int(4 * MAXPATHLEN))
        guard proc_pidpath(pid, &path, UInt32(path.count)) > 0 else { return nil }
        return (String(cString: path), info.pbi_uid)
    }
}

/// Breeze's request: what each fan should do, and the emergency threshold. A small text file in `Helper.requests` named
/// after the user's uid:
///
///     breeze 1
///     pid 4242
///     emergency 100
///     fan 0 system
///     fan 1 3400
///
/// Breeze writes it while it controls the fans and renews it every few seconds; it removes it when it lets go or quits.
public struct FanRequest: Equatable, Sendable {
    public var pid: pid_t
    /// °C; nil: Breeze keeps no threshold (the helper still keeps its own while any fan is forced).
    public var emergency: Double?
    public var targets: [FanTarget]

    public init(pid: pid_t, emergency: Double?, targets: [FanTarget]) {
        self.pid = pid
        self.emergency = emergency
        self.targets = targets
    }

    /// The largest file the helper reads.
    static let maximumSize = 512

    public var text: String {
        var lines = ["breeze 1", "pid \(pid)"]
        if let emergency { lines.append("emergency \(Int(emergency.rounded()))") }
        for (i, target) in targets.enumerated() {
            switch target {
            case .system: lines.append("fan \(i) system")
            case .rpm(let rpm): lines.append("fan \(i) \(rpm)")
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// Strict: anything unexpected makes the whole request void.
    public init?(text: String) {
        let lines = text.split(separator: "\n").map { $0.split(separator: " ").map(String.init) }
        guard lines.first == ["breeze", "1"] else { return nil }
        var pid: pid_t?
        var emergency: Double?
        var targets: [Int: FanTarget] = [:]
        for words in lines.dropFirst() {
            switch (words.first, words.count) {
            case ("pid", 2):
                guard let value = pid_t(words[1]), value > 1 else { return nil }
                pid = value
            case ("emergency", 2):
                guard let value = Double(words[1]), value.isFinite else { return nil }
                emergency = value
            case ("fan", 3):
                guard let index = Int(words[1]), (0 ..< 8).contains(index), targets[index] == nil else { return nil }
                if words[2] == "system" {
                    targets[index] = .system
                } else if let rpm = Int(words[2]), (0 ... 20_000).contains(rpm) {
                    targets[index] = .rpm(rpm)
                } else {
                    return nil
                }
            default:
                return nil
            }
        }
        guard let pid else { return nil }
        let count = (targets.keys.max() ?? -1) + 1
        self.init(pid: pid, emergency: emergency, targets: (0 ..< count).map { targets[$0] ?? .system })
    }
}

public enum HelperRequest {
    /// Breeze's side. Puts the request in place whole (a hidden file renamed into place, so the helper never reads half
    /// of it); false when the folder is missing, which means there is no helper. A request that says the same is only
    /// touched, which renews it.
    @discardableResult
    public static func write(_ request: FanRequest, uid: uid_t = getuid(), in folder: String = Helper.requests) -> Bool {
        let path = folder + "/\(uid)"
        if let present = read(path), present.request == request, present.owner == uid {
            return utimes(path, nil) == 0
        }
        let temporary = folder + "/.\(uid).\(request.pid)"
        unlink(temporary)
        let file = open(temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o644)
        guard file >= 0 else { return false }
        let text = Array(request.text.utf8)
        let written = text.withUnsafeBytes { Darwin.write(file, $0.baseAddress, $0.count) }
        close(file)
        guard written == text.count, rename(temporary, path) == 0 else {
            unlink(temporary)
            return false
        }
        return true
    }

    /// Breeze's side: the request goes, the helper gives the fans back within a second.
    public static func remove(uid: uid_t = getuid(), in folder: String = Helper.requests) {
        unlink(folder + "/\(uid)")
    }

    /// The helper's side: the request of a live Breeze, renewed within `Helper.freshness`; nil when there is none.
    /// The helper starts from the Breezes that run, not from the folder, where anyone may put anything. With several
    /// (two users), the first found wins.
    public static func live(in folder: String, processes: ProcessTable, now: Date = Date()) -> FanRequest? {
        guard isOccupied(folder) else { return nil }
        for pid in processes.pids() {
            guard let process = processes.process(pid), Helper.isBreeze(executable: process.executable),
                  let found = read(folder + "/\(process.uid)"), found.request.pid == pid, found.owner == process.uid,
                  now.timeIntervalSince(found.modified) < Helper.freshness else { continue }
            return found.request
        }
        return nil
    }

    static func isOccupied(_ folder: String) -> Bool {
        guard let directory = opendir(folder) else { return false }
        defer { closedir(directory) }
        while let entry = readdir(directory) {
            let name = withUnsafeBytes(of: entry.pointee.d_name) { String(decoding: $0.prefix(Int(entry.pointee.d_namlen)), as: UTF8.self) }
            if name != ".", name != ".." { return true }
        }
        return false
    }

    /// The request in a file, its owner and when it was last written; nil for anything but a small plain file with a
    /// valid request.
    static func read(_ path: String) -> (request: FanRequest, owner: uid_t, modified: Date)? {
        var before = stat()
        guard lstat(path, &before) == 0, before.st_mode & S_IFMT == S_IFREG,
              before.st_size <= Int64(FanRequest.maximumSize) else { return nil }
        // No following a link put in its place meanwhile, and no waiting on a pipe.
        let file = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard file >= 0 else { return nil }
        defer { close(file) }
        var opened = stat()
        guard fstat(file, &opened) == 0, opened.st_mode & S_IFMT == S_IFREG, opened.st_ino == before.st_ino,
              opened.st_dev == before.st_dev else { return nil }
        var bytes = [UInt8](repeating: 0, count: FanRequest.maximumSize + 1)
        let count = Darwin.read(file, &bytes, bytes.count)
        guard count > 0, count <= FanRequest.maximumSize,
              let request = FanRequest(text: String(decoding: bytes[..<count], as: UTF8.self)) else { return nil }
        let modified = Date(timeIntervalSince1970: TimeInterval(opened.st_mtimespec.tv_sec))
        return (request, opened.st_uid, modified)
    }
}
