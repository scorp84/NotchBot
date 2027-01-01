import Darwin
import Foundation

public struct ReservationPeak {
    let bytes: UInt64
    let source: PeakSource

    public init?(bytes: UInt64, samples: Int, source: PeakSource) {
        guard samples >= 3, bytes > 0, bytes <= ProcessInfo.processInfo.physicalMemory else { return nil }
        self.bytes = bytes
        self.source = source
    }
}

/// Read-only attribution. Never put a native PID into childGroup: that field
/// is reserved for processes launched and controlled by the CLI.
public struct ReservationMemory {
    private let job: ResourceJob
    private let client: ProcessIdentity
    private var leader: ProcessIdentity?
    private var invalid = false
    private var pinned = false
    private var count = 0
    private var peak: UInt64 = 0

    public init?(job: ResourceJob, client: ProcessIdentity) {
        guard job.isReservation, job.hasProfile, job.state == .running, job.startedAt != nil,
              client.pid > 1 else { return nil }
        self.job = job
        self.client = client
    }

    public var measurement: ReservationPeak? {
        invalid ? nil : ReservationPeak(bytes: peak, samples: count, source: .observed)
    }

    /// A native adapter can identify a dedicated child before it has accumulated
    /// any measurements, even if it runs outside the project's working directory.
    public mutating func pin(pid: Int32) throws {
        guard !invalid, client.isAlive, job.owner.isAlive,
              let current = candidate(pid, checkDirectory: false),
              leader == nil || leader == current else { throw QueueError.invalidState }
        leader = current
        pinned = true
    }

    public mutating func sample(running: [ResourceJob]) {
        guard !invalid, client.isAlive, job.owner.isAlive,
              running.contains(where: { $0.id == job.id && !$0.cancelRequested }),
              !running.contains(where: { $0.id != job.id && $0.isReservation &&
                  ($0.workload == nil || $0.workload == job.workload) })
        else { invalid = true; return }
        let pids: [Int32]
        if pinned, let leader {
            pids = [leader.pid]
        } else if let all = Self.userPIDs() {
            pids = all
        } else {
            invalid = true
            return
        }
        let candidates = pids.compactMap { candidate($0, checkDirectory: !pinned) }
        guard candidates.count <= 1 else { invalid = true; return }
        guard let current = candidates.first else { return }
        guard leader == nil || leader == current,
              !running.contains(where: { $0.childGroup == current.pid }) else { invalid = true; return }
        leader = current
        let members = JobProcessReading.groupMembers(current.pid, includeApps: false)
        guard members.contains(where: { $0.identity == current }) else { return }
        var total: UInt64 = 0
        for member in members {
            guard let bytes = member.memoryBytes, member.stillBelongs(to: current.pid),
                  bytes <= UInt64.max - total else { return }
            total += bytes
        }
        guard total > 0, current.isAlive else { return }
        count += 1
        peak = max(peak, total)
    }

    private func candidate(_ pid: Int32, checkDirectory: Bool) -> ProcessIdentity? {
        guard pid > 1, let info = JobProcessReading.bsdInfo(pid: pid, group: pid),
              info.pbi_uid == getuid(), let start = job.startedAt else { return nil }
        let identity = JobProcessReading.identity(of: info)
        let born = Double(identity.startSeconds) + Double(identity.startMicroseconds) / 1e6
        guard born >= start.timeIntervalSince1970 else { return nil }
        var name = info.pbi_name
        let tool = withUnsafeBytes(of: &name) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        guard tool.lowercased() == job.workload, belongsToClient(Int32(info.pbi_ppid)),
              (!checkDirectory || matchesProject(pid)), identity.isAlive else { return nil }
        return identity
    }

    private func belongsToClient(_ parent: Int32) -> Bool {
        var pid = parent
        for _ in 0..<12 {
            if pid == client.pid { return client.isAlive }
            guard pid > 1, pid != job.owner.pid,
                  let info = JobProcessReading.bsdInfo(pid: pid, group: nil) else { break }
            pid = Int32(info.pbi_ppid)
        }
        return false
    }

    private func matchesProject(_ pid: Int32) -> Bool {
        var paths = proc_vnodepathinfo()
        let size = Int32(MemoryLayout.size(ofValue: paths))
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &paths, size) == size else { return false }
        let path = withUnsafeBytes(of: &paths.pvi_cdir.vip_path) {
            String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
        }
        return path.split(separator: "/").contains { $0 == job.project }
    }

    private static func userPIDs() -> [Int32]? {
        let type = UInt32(PROC_UID_ONLY)
        let bytes = proc_listpids(type, getuid(), nil, 0)
        guard bytes > 0 else { return nil }
        let stride = MemoryLayout<Int32>.stride
        var pids = [Int32](repeating: 0, count: Int(bytes) / stride + 64)
        let size = pids.withUnsafeMutableBytes { proc_listpids(type, getuid(), $0.baseAddress, Int32($0.count)) }
        guard size > 0, Int(size) < pids.count * stride else { return nil }
        return Array(pids.prefix(Int(size) / stride))
    }
}
