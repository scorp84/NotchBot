import Foundation
import ResourceCore

/// A host process lifetime, not a reusable device name or port, identifies each suggestion.
struct RuntimeResource: Identifiable, Equatable {
    enum Target: Equatable {
        case simulator(UUID)
        case emulator(port: Int, avd: String)
        case unidentified
        case mirrored
        case service

        var deviceClass: JobClass? {
            switch self {
            case .simulator: return .simulator
            case .emulator: return .emulator
            default: return nil
            }
        }
    }

    let process: ProcessIdentity
    let name: String
    let target: Target
    let bytes: UInt64?
    let protection: String?
    var quietSeconds: Int = 0
    var id: String { "\(process.pid)-\(process.startSeconds)-\(process.startMicroseconds)" }
    var suggested: Bool { protection == nil && target != .service && quietSeconds >= 600 }
}

struct RuntimeMonitor {
    private var since = [String: Date]()
    private var previous: Date?

    mutating func update(_ rows: [RuntimeResource], now: Date) -> [RuntimeResource] {
        // Sleep, failed scans and long gaps cannot establish inactivity.
        if let previous, !(0...75).contains(now.timeIntervalSince(previous)) { since = [:] }
        previous = now
        var next = [String: Date]()
        let result = rows.map { row in
            var item = row
            if row.protection == nil {
                let start = since[row.id] ?? now
                next[row.id] = start
                item.quietSeconds = Int(now.timeIntervalSince(start))
            }
            return item
        }
        since = next
        return result
    }
}

struct RuntimeCleanup {
    struct Entry {
        let pid: Int32
        let parent: Int32
        let cpu: Double
        let name: String
    }

    private let home = FileManager.default.homeDirectoryForCurrentUser
    private var adb: String { home.appendingPathComponent("Library/Android/sdk/platform-tools/adb").path }

    // Only inspect arguments for specific tool families. Never persist them or read environments.
    private func arguments(_ pid: Int32) throws -> String {
        try CleanupCommand.run("/bin/ps", ["-ww", "-p", String(pid), "-o", "args="], timeout: 4)
    }

    static func androidTarget(_ command: String) -> RuntimeResource.Target {
        let parts = command.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        func value(_ flag: String) -> String? {
            guard let i = parts.firstIndex(of: flag), i + 1 < parts.count else { return nil }
            return parts[i + 1]
        }
        guard let avd = value("-avd"), !avd.isEmpty,
              let raw = value("-port") ?? value("-ports")?.components(separatedBy: ",").first,
              let port = Int(raw), (5554...5682).contains(port), port.isMultiple(of: 2)
        else { return .unidentified }
        return .emulator(port: port, avd: avd)
    }

    private func simulator(_ command: String) -> (String, RuntimeResource.Target) {
        guard let key = command.components(separatedBy: "/CoreSimulator/Devices/").dropFirst().first?
            .components(separatedBy: "/").first, let uuid = UUID(uuidString: key) else {
            return ("Apple simulator", .unidentified)
        }
        let url = home.appendingPathComponent("Library/Developer/CoreSimulator/Devices/\(uuid.uuidString)/device.plist")
        guard let data = try? Data(contentsOf: url),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              plist["UDID"] as? String == uuid.uuidString, let name = plist["name"] as? String
        else { return ("Apple simulator", .unidentified) }
        return (name, .simulator(uuid))
    }

    private func processes() throws -> [Entry] {
        let lines = try CleanupCommand.run("/bin/ps", ["-axww", "-o", "pid=,ppid=,uid=,pcpu=,comm="], timeout: 5)
        return lines.split(separator: "\n").compactMap { line in
            let fields = line.split(maxSplits: 4, whereSeparator: { $0.isWhitespace })
            guard fields.count == 5, let pid = Int32(fields[0]), let parent = Int32(fields[1]),
                  UInt32(fields[2]) == getuid(), let cpu = Double(fields[3]) else { return nil }
            return Entry(pid: pid, parent: parent, cpu: cpu, name: String(fields[4]).lastPathComponent)
        }
    }

    private func footprint(_ pid: Int32) -> UInt64? {
        var usage = rusage_info_v0()
        let result = withUnsafeMutablePointer(to: &usage) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V0, $0)
            }
        }
        return result == 0 ? usage.ri_phys_footprint : nil
    }

    func scan(_ queue: QueueState) throws -> [RuntimeResource] {
        let entries = try processes()
        let names = Set(entries.map(\.name))
        let children = Dictionary(grouping: entries, by: \.parent)
        var androidClient = false
        var mirroring = names.contains("scrcpy")
        for entry in entries where entry.name == "adb" {
            guard let command = try? arguments(entry.pid) else { androidClient = true; continue }
            if command.contains("com.genymobile.scrcpy.Server") { mirroring = true }
            else if !command.contains("fork-server server") { androidClient = true }
        }
        let appleClient = !names.isDisjoint(with: ["xcodebuild", "xctest", "simctl", "Simulator"])
        let active = queue.running + queue.waiting
        var result = [RuntimeResource]()
        for entry in entries {
            let apple = entry.name == "launchd_sim"
            let android = entry.name.hasPrefix("qemu-system-")
            guard apple || android || entry.name == "java" || entry.name == "SWBBuildService",
                  let identity = ProcessIdentity.identify(entry.pid) else { continue }
            let name: String
            let target: RuntimeResource.Target
            var protection: String?
            if apple {
                (name, target) = simulator((try? arguments(entry.pid)) ?? "")
                if appleClient || active.contains(where: { $0.kind == .simulator }) {
                    protection = "Simulator or Xcode in use"
                }
            } else if android {
                let command = (try? arguments(entry.pid)) ?? ""
                guard command.contains("/emulator/qemu/") || command.contains(" -avd ") else { continue }
                let detected = Self.androidTarget(command)
                if case .emulator(_, let avd) = detected { name = avd } else { name = "Android emulator" }
                // A stale mirroring bridge may outlive its session for hours.
                // Offer a review, but never disconnect an attached stream here.
                target = mirroring ? .mirrored : detected
                if androidClient || active.contains(where: { $0.kind == .emulator }) {
                    protection = "Android client or job active"
                }
            } else {
                target = .service
                if entry.name == "SWBBuildService" {
                    name = "Xcode build service"
                    if names.contains("xcodebuild") { protection = "Xcode build attached" }
                } else {
                    guard let command = try? arguments(entry.pid) else { continue }
                    if command.contains("org.gradle.launcher.daemon.bootstrap.GradleDaemon") { name = "Gradle daemon" }
                    else if command.contains("org.jetbrains.kotlin.daemon.KotlinCompileDaemon") { name = "Kotlin compiler" }
                    else { continue }
                }
                if !queue.running.isEmpty { protection = "Job running" }
            }
            var members = [entry]
            if apple {
                var visited = Set([entry.pid])
                var index = 0
                while index < members.count {
                    for child in children[members[index].pid] ?? [] where visited.insert(child.pid).inserted {
                        members.append(child)
                        if child.name.hasSuffix("-Runner") || child.name == "xctest" { protection = "Test runner attached" }
                    }
                    index += 1
                }
            }
            let memory = members.compactMap { footprint($0.pid) }
            let bytes = memory.isEmpty ? nil : memory.reduce(0, +)
            let cpu = members.reduce(0.0) { $0 + $1.cpu }
            let busyThreshold: Double = android ? 15 : apple ? 10 : 1
            if protection == nil && cpu >= busyThreshold { protection = "CPU active" }
            guard identity.isAlive else { continue }
            result.append(.init(process: identity, name: name, target: target, bytes: bytes, protection: protection))
        }
        return result.sorted { ($0.bytes ?? 0) > ($1.bytes ?? 0) }
    }

    static func noRecentInput(_ power: String) -> Bool {
        let ages = power.split(whereSeparator: \.isNewline).compactMap { line -> Int? in
            let field = line.trimmingCharacters(in: .whitespaces)
            guard field.hasPrefix("lastUserActivityTime=") || field.hasPrefix("lastUserActivityTimeNoChangeLights="),
                  let start = field.lastIndex(of: "("), field.hasSuffix(" ms ago)") else { return nil }
            return Int(field[field.index(after: start)...].prefix(while: { $0.isNumber }))
        }
        return ages.min().map { $0 >= 600_000 } ?? false
    }

    func shutdown(_ item: RuntimeResource, queue: ResourceQueue) throws {
        guard item.suggested, let kind = item.target.deviceClass else { throw CleanupError("Device is protected.") }
        try queue.withDeviceCleanup(kind: kind) {
            let fresh = try scan(queue.snapshot().queue)
            guard fresh.contains(where: { $0.id == item.id && $0.target == item.target && $0.protection == nil }),
                  item.process.isAlive else { throw CleanupError("Device changed or is in use. Shutdown skipped.") }
            switch item.target {
            case .simulator(let uuid):
                try CleanupCommand.run("/usr/bin/xcrun", ["simctl", "shutdown", uuid.uuidString], timeout: 20)
            case .emulator(let port, let avd):
                let args = ["-s", "emulator-\(port)"]
                let answer = try CleanupCommand.run(adb, args + ["emu", "avd", "name"], timeout: 5)
                guard answer.split(whereSeparator: \.isNewline).first.map(String.init) == avd,
                      item.process.isAlive else { throw CleanupError("Emulator identity changed. Shutdown skipped.") }
                let power = try CleanupCommand.run(adb, args + ["shell", "dumpsys", "power"], timeout: 5)
                let activity = try CleanupCommand.run(adb, args + ["shell", "dumpsys", "activity"], timeout: 6)
                guard Self.noRecentInput(power), activity.contains("ACTIVITY MANAGER"),
                      !activity.localizedCaseInsensitiveContains("InstrumentationRecord"),
                      !activity.localizedCaseInsensitiveContains("Active instrumentation"),
                      try scan(queue.snapshot().queue).contains(where: {
                          $0.id == item.id && $0.target == item.target && $0.protection == nil
                      }), item.process.isAlive else {
                    throw CleanupError("Recent input or uncertain emulator activity. Shutdown skipped.")
                }
                let reply = try CleanupCommand.run(adb, args + ["emu", "kill"], timeout: 10)
                guard reply.hasPrefix("OK") else { throw CleanupError("Emulator did not confirm shutdown.") }
            default: throw CleanupError("No verified shutdown target.")
            }
            for _ in 0..<40 where item.process.isAlive { Thread.sleep(forTimeInterval: 0.25) }
            if item.process.isAlive { throw CleanupError("Shutdown requested. Device is still running.") }
        }
    }
}
