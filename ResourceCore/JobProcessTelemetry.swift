import Darwin
import Foundation

struct JobProcessReading {
    let identity: ProcessIdentity
    let parentPID: Int32
    let name: String
    let cpuTicks: UInt64?
    let memoryBytes: UInt64?
    let suspended: Bool
    let applicationURL: URL?

    var pid: Int32 { identity.pid }

    static func groupMembers(_ group: Int32, includeApps: Bool = true) -> [Self] {
        var complete = true
        return groupMembers(group, includeApps: includeApps, complete: &complete)
    }

    static func groupMembers(_ group: Int32, includeApps: Bool, complete: inout Bool) -> [Self] {
        guard group > 1 else { return [] }
        let pidSize = MemoryLayout<pid_t>.stride
        var pids = [pid_t](repeating: 0, count: 32)
        while true {
            let bytes = pids.withUnsafeMutableBytes {
                proc_listpids(UInt32(PROC_PGRP_ONLY), UInt32(group), $0.baseAddress, Int32($0.count))
            }
            guard bytes > 0 else { return [] }
            let count = Int(bytes) / pidSize
            if count < pids.count || pids.count >= 4096 {
                let found = pids.prefix(count).compactMap { read(pid: $0, group: group, includeApp: includeApps) }
                if found.count != count || count >= pids.count { complete = false }
                return found
            }
            pids += [pid_t](repeating: 0, count: pids.count)
        }
    }

    /// Recheck membership and PID lifetime after the process and GPU counters are read.
    func stillBelongs(to group: Int32) -> Bool {
        guard let info = Self.bsdInfo(pid: pid, group: group) else { return false }
        return Self.identity(of: info) == identity
    }

    static func read(pid: Int32, group: Int32? = nil, includeApp: Bool = true) -> Self? {
        guard var info = bsdInfo(pid: pid, group: group) else { return nil }
        var name = withUnsafeBytes(of: &info.pbi_name) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        if name.isEmpty {
            name = withUnsafeBytes(of: &info.pbi_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        }

        var usage = rusage_info_v0()
        let result = withUnsafeMutablePointer(to: &usage) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V0, $0)
            }
        }
        let cpuTicks: UInt64?
        let memoryBytes: UInt64?
        if result == 0 {
            let (time, overflow) = usage.ri_user_time.addingReportingOverflow(usage.ri_system_time)
            cpuTicks = overflow ? nil : time
            memoryBytes = usage.ri_phys_footprint
        } else {
            cpuTicks = nil
            var task = proc_taskinfo()
            let size = Int32(MemoryLayout<proc_taskinfo>.size)
            memoryBytes = proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &task, size) == size ? task.pti_resident_size : nil
        }

        return Self(identity: identity(of: info), parentPID: Int32(info.pbi_ppid),
                    name: name.isEmpty ? "PID \(pid)" : name, cpuTicks: cpuTicks, memoryBytes: memoryBytes,
                    suspended: info.pbi_status == SSTOP, applicationURL: includeApp ? JobApplication.url(forPID: pid) : nil)
    }

    static func bsdInfo(pid: Int32, group: Int32?) -> proc_bsdinfo? {
        guard pid > 0 else { return nil }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size,
              info.pbi_pid == UInt32(pid) else { return nil }
        if let group, info.pbi_pgid != UInt32(group) { return nil }
        return info
    }

    static func identity(of info: proc_bsdinfo) -> ProcessIdentity {
        .init(pid: Int32(info.pbi_pid), startSeconds: info.pbi_start_tvsec, startMicroseconds: info.pbi_start_tvusec)
    }
}
