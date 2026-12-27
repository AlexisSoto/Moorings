import Darwin
import Foundation

/// A process, identified by pid *and* start time: pids get recycled, so a pid alone is never safe to signal.
public struct Proc: Hashable, Sendable {
    public var pid: Int32
    public var ppid: Int32
    public var start: Date
    public var path: String
    public var cwd: String
    public var args: [String]
    /// Only the variables listed in `ProcessSnapshot.trackedVariables`; the rest of the environment is never kept.
    public var env: [String: String]
    public var ports: [Int]
    /// Among `ports`, the ones other machines can reach (not bound to localhost).
    public var publicPorts: Set<Int>

    public init(
        pid: Int32, ppid: Int32, start: Date = .distantPast, path: String, cwd: String,
        args: [String] = [], env: [String: String] = [:], ports: [Int] = [],
        publicPorts: Set<Int> = []
    ) {
        self.pid = pid
        self.ppid = ppid
        self.start = start
        self.path = path
        self.cwd = cwd
        self.args = args
        self.env = env
        self.ports = ports
        self.publicPorts = publicPorts
    }

    public var name: String { (path as NSString).lastPathComponent }
}

/// Every process of the current user at one instant, read straight from the kernel (no `ps`/`lsof` spawned).
public struct ProcessSnapshot: Sendable {
    /// Set on everything Moorings launches; survives an app restart, unlike in-memory state.
    public static let marker = "SERVER_BAR_WORKTREE"
    /// Name of the single app that was launched, absent when the whole project was.
    public static let targetMarker = "SERVER_BAR_TARGET"
    /// Set on what is not expected to listen: without a port, it is running, not starting.
    static let workerMarker = "SERVER_BAR_WORKER"
    /// The port a command of its own is expected on.
    static let portMarker = "SERVER_BAR_PORT"
    static let trackedVariables = Set([marker, targetMarker, workerMarker, portMarker, "CLAUDE_PID"] + CodingAgent.all.flatMap(\.variables))

    public let procs: [Int32: Proc]
    private let children: [Int32: [Int32]]

    public init(_ list: [Proc]) {
        procs = Dictionary(list.map { ($0.pid, $0) }, uniquingKeysWith: { first, _ in first })
        children = Dictionary(grouping: list, by: \.ppid).mapValues { $0.map(\.pid) }
    }

    /// `pid` and all its descendants.
    public func tree(of pid: Int32) -> [Proc] {
        var result: [Proc] = []
        var seen: Set<Int32> = []
        var queue = [pid]
        while let next = queue.popLast() {
            guard seen.insert(next).inserted, let proc = procs[next] else { continue }
            result.append(proc)
            queue.append(contentsOf: children[next] ?? [])
        }
        return result
    }

    /// Its parent, the parent of that one, and so on.
    public func ancestors(of pid: Int32) -> [Int32] {
        var found: [Int32] = []
        var current = pid
        while let parent = procs[current]?.ppid, parent > 1, !found.contains(parent) {
            found.append(parent)
            current = parent
        }
        return found
    }

    public func isAlive(_ proc: Proc) -> Bool { procs[proc.pid]?.start == proc.start }

    public static func current() -> ProcessSnapshot {
        let uid = getuid()
        var pids = [Int32](repeating: 0, count: Int(proc_listallpids(nil, 0)) + 128)
        let count = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<Int32>.size))
        var argsBuffer = [UInt8](repeating: 0, count: argMax())
        var list: [Proc] = []
        for pid in pids.prefix(max(0, Int(count))) where pid > 0 {
            guard let info = basicInfo(pid), info.pbi_uid == uid, info.pbi_status != UInt32(SZOMB) else { continue }
            let (args, env) = arguments(pid, &argsBuffer)
            let listening = listeningPorts(pid)
            list.append(Proc(
                pid: pid,
                ppid: Int32(info.pbi_ppid),
                start: Date(timeIntervalSince1970: Double(info.pbi_start_tvsec) + Double(info.pbi_start_tvusec) / 1e6),
                path: executablePath(pid),
                cwd: workingDirectory(pid),
                args: args,
                env: env,
                ports: listening.keys.sorted(),
                publicPorts: Set(listening.filter(\.value).keys)
            ))
        }
        return ProcessSnapshot(list)
    }

    // MARK: Kernel reads

    private static func argMax() -> Int {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        var mib = [CTL_KERN, KERN_ARGMAX]
        return sysctl(&mib, 2, &value, &size, nil, 0) == 0 ? Int(value) : 1 << 20
    }

    static func basicInfo(_ pid: Int32) -> proc_bsdinfo? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size ? info : nil
    }

    private static func executablePath(_ pid: Int32) -> String {
        var buffer = [CChar](repeating: 0, count: 4096)
        return proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 ? String(cString: buffer) : ""
    }

    private static func workingDirectory(_ pid: Int32) -> String {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return "" }
        return withUnsafeBytes(of: info.pvi_cdir.vip_path) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
    }

    private static func descriptors(_ pid: Int32, _ type: Int32) -> [Int32] {
        let needed = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard needed > 0 else { return [] }
        let stride = MemoryLayout<proc_fdinfo>.stride
        var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(needed) / stride + 16)
        let used = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &fds, Int32(fds.count * stride))
        return fds.prefix(max(0, Int(used)) / stride).filter { $0.proc_fdtype == UInt32(type) }.map(\.proc_fd)
    }

    /// Paths of the files a process has open. Not part of a snapshot: few processes are worth asking.
    static func openFiles(of pid: Int32) -> [String] {
        descriptors(pid, PROX_FDTYPE_VNODE).compactMap { fd in
            var info = vnode_fdinfowithpath()
            let size = Int32(MemoryLayout<vnode_fdinfowithpath>.size)
            guard proc_pidfdinfo(pid, fd, PROC_PIDFDVNODEPATHINFO, &info, size) == size else { return nil }
            return withUnsafeBytes(of: info.pvip.vip_path) { raw in String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self) }
        }
    }

    /// Port → reachable from other machines.
    private static func listeningPorts(_ pid: Int32) -> [Int: Bool] {
        var ports: [Int: Bool] = [:]
        for fd in descriptors(pid, PROX_FDTYPE_SOCKET) {
            var info = socket_fdinfo()
            let size = Int32(MemoryLayout<socket_fdinfo>.size)
            guard proc_pidfdinfo(pid, fd, PROC_PIDFDSOCKETINFO, &info, size) == size,
                  info.psi.soi_kind == Int32(SOCKINFO_TCP),
                  info.psi.soi_proto.pri_tcp.tcpsi_state == Int32(TSI_S_LISTEN)
            else { continue }
            let socket = info.psi.soi_proto.pri_tcp.tcpsi_ini
            let port = Int(UInt16(bigEndian: UInt16(truncatingIfNeeded: socket.insi_lport)))
            ports[port] = ports[port] == true || !isLoopback(socket)
        }
        return ports
    }

    private static func isLoopback(_ socket: in_sockinfo) -> Bool {
        // A socket open to both families has both flags, and is only ever a wildcard one.
        if socket.insi_vflag & UInt8(INI_IPV6) == 0 {
            return UInt32(bigEndian: socket.insi_laddr.ina_46.i46a_addr4.s_addr) >> 24 == 127
        }
        return withUnsafeBytes(of: socket.insi_laddr.ina_6) { $0.dropLast().allSatisfy { $0 == 0 } && $0.last == 1 }
    }

    private static func arguments(_ pid: Int32, _ buffer: inout [UInt8]) -> ([String], [String: String]) {
        var mib = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = buffer.count
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0, size > 4 else { return ([], [:]) }
        return parseArguments(buffer[0..<size])
    }

    /// Layout: argc, executable path, NUL padding, argv, env. Node rewrites its argv in place (`process.title`),
    /// which can shift the boundary, so tracked variables are looked up by prefix anywhere after the path.
    static func parseArguments(_ data: ArraySlice<UInt8>) -> ([String], [String: String]) {
        guard data.count > 4 else { return ([], [:]) }
        let argc = data.prefix(4).enumerated().reduce(0) { $0 | Int($1.element) << (8 * $1.offset) }
        let strings = data.dropFirst(4).split(separator: 0, omittingEmptySubsequences: true).dropFirst()
        var env: [String: String] = [:]
        for entry in strings {
            guard let equal = entry.firstIndex(of: UInt8(ascii: "=")), entry.distance(from: entry.startIndex, to: equal) < 32
            else { continue }
            let key = String(decoding: entry[..<equal], as: UTF8.self)
            if trackedVariables.contains(key) {
                env[key] = String(decoding: entry[entry.index(after: equal)...], as: UTF8.self)
            }
        }
        let args = strings.prefix(argc).map {
            String(decoding: $0, as: UTF8.self).trimmingCharacters(in: .whitespaces)
        }
        return (args, env)
    }
}
