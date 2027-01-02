import Foundation
import Darwin
import IOKit

public struct ObservedWorkload: Codable, Equatable {
    public var name: String
    public var group: Int32
    public init(name: String, group: Int32) { self.name = name; self.group = group }
}

public struct ResourceMetrics: Codable, Equatable {
    public var cpuLoad: Double // fraction of CPU time spent busy over the sampling interval
    public var gpuLoad: Double? // best-effort driver statistic; nil if unavailable
    public var observedHeavy: [ObservedWorkload]
    public var memoryPressure: String
    public var thermal: String
    public var memoryBytes: UInt64
    /// Resident anonymous, wired and compressed memory, excluding purgeable pages.
    /// This display value is separate from the scheduler's headroom estimate.
    public var usedMemoryBytes: UInt64?
    public var reclaimableBytes: UInt64? = nil // free plus estimated file cache, not a guarantee
    public var diskFreeBytes: UInt64?
    public var swapBytes: UInt64?
    public var measuredAt: Date
    var measuredUptime: UInt64?
    var stale: Bool {
        guard let stamp = measuredUptime else { return false }
        let now = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)
        return now < stamp || now - stamp > 3_000_000_000 || abs(measuredAt.timeIntervalSinceNow) > 3
    }

    public init(cpuLoad: Double, memoryPressure: String, thermal: String,
                memoryBytes: UInt64, swapBytes: UInt64? = nil, gpuLoad: Double? = nil, observedHeavy: [ObservedWorkload] = [], measuredAt: Date = Date()) {
        self.cpuLoad = cpuLoad
        self.gpuLoad = gpuLoad
        self.observedHeavy = observedHeavy
        self.memoryPressure = memoryPressure
        self.thermal = thermal
        self.memoryBytes = memoryBytes
        self.swapBytes = swapBytes
        self.measuredAt = measuredAt
    }

    public static func sample() -> Self {
        let first = cpuTicks()
        // Short sample: avoid mislabeling the runnable-process load average as CPU utilization.
        Thread.sleep(forTimeInterval: 0.12)
        let second = cpuTicks()
        let load = cpuFraction(first, second) ?? 1

        var sample = safetySample()
        sample.cpuLoad = load
        sample.observedHeavy = observedWorkloads()
        let home = FileManager.default.homeDirectoryForCurrentUser
        if let space = try? home.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity, space >= 0 {
            sample.diskFreeBytes = UInt64(space)
        }
        sample.readMemory()
        return sample
    }

    /// No sleeps or system process enumeration in a running job's sampling loop.
    static func safetySample() -> Self {
        let info = ProcessInfo.processInfo
        let now = Date()
        let stamp = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)
        var pressure: Int32 = 0
        var size = MemoryLayout.size(ofValue: pressure)
        let pressureResult = sysctlbyname("kern.memorystatus_vm_pressure_level", &pressure, &size, nil, 0)
        let pressureName: String
        switch (pressureResult, pressure) {
        case (0, 1): pressureName = "normal"
        case (0, 2): pressureName = "warning"
        case (0, 4): pressureName = "critical"
        default: pressureName = "unknown"
        }
        let thermalName: String
        switch info.thermalState {
        case .nominal: thermalName = "nominal"
        case .fair: thermalName = "fair"
        case .serious: thermalName = "serious"
        case .critical: thermalName = "critical"
        @unknown default: thermalName = "unknown"
        }
        var swap = xsw_usage()
        var swapSize = MemoryLayout.size(ofValue: swap)
        let swapResult = sysctlbyname("vm.swapusage", &swap, &swapSize, nil, 0)
        var sample = Self(cpuLoad: 1, memoryPressure: pressureName, thermal: thermalName,
                          memoryBytes: info.physicalMemory, swapBytes: swapResult == 0 ? swap.xsu_used : nil,
                          gpuLoad: gpuUtilization(), measuredAt: now)
        sample.measuredUptime = stamp
        return sample
    }

    private mutating func readMemory() {
        var vm = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: vm) / MemoryLayout<integer_t>.size)
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        let result = withUnsafeMutablePointer(to: &vm) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return }
        // Speculative file pages can also be included in the free list.
        let free = vm.free_count - min(vm.free_count, vm.speculative_count)
        let page = UInt64(getpagesize())
        reclaimableBytes = (UInt64(free) + UInt64(vm.external_page_count)) * page
        let anonymous = vm.internal_page_count - min(vm.internal_page_count, vm.purgeable_count)
        usedMemoryBytes = min(memoryBytes, (UInt64(anonymous) + UInt64(vm.wire_count)
            + UInt64(vm.compressor_page_count)) * page)
    }

    // host_statistics can repeat the same cached snapshot for both ends of a
    // short sample. Use per-core counters, including independent 32-bit wraps.
    static func cpuFraction(_ first: [UInt32]?, _ second: [UInt32]?) -> Double? {
        guard let first, let second, first.count == second.count,
              first.count.isMultiple(of: Int(CPU_STATE_MAX)) else { return nil }
        var total: UInt64 = 0
        var idle: UInt64 = 0
        for i in first.indices {
            let ticks = UInt64(second[i] &- first[i])
            total += ticks
            if i % Int(CPU_STATE_MAX) == Int(CPU_STATE_IDLE) { idle += ticks }
        }
        guard total > 0 else { return nil }
        return Double(total - idle) / Double(total)
    }

    private static func cpuTicks() -> [UInt32]? {
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        var processors: natural_t = 0
        var buffer: processor_info_array_t?
        var count: mach_msg_type_number_t = 0
        guard host_processor_info(host, PROCESSOR_CPU_LOAD_INFO, &processors, &buffer, &count) == KERN_SUCCESS,
              let buffer else { return nil }
        defer {
            vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: buffer)),
                          vm_size_t(count) * vm_size_t(MemoryLayout<integer_t>.stride))
        }
        guard Int(count) == Int(processors) * Int(CPU_STATE_MAX) else { return nil }
        return UnsafeBufferPointer(start: buffer, count: Int(count)).map { UInt32(bitPattern: $0) }
    }

    /// Driver counters are not an Apple API guarantee. Missing data stays unknown;
    /// mixed GPU and build workloads then wait for one another.
    private static func gpuUtilization() -> Double? {
        var iterator: io_iterator_t = 0
        guard let matching = IOServiceMatching("IOAccelerator"),
              IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }
        var values: [Double] = []
        while true {
            let entry = IOIteratorNext(iterator)
            if entry == 0 { break }
            defer { IOObjectRelease(entry) }
            guard let raw = IORegistryEntryCreateCFProperty(entry, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? [String: Any],
                  let value = raw["Device Utilization %"] as? NSNumber else { continue }
            if value.doubleValue >= 0 && value.doubleValue <= 100 { values.append(value.doubleValue / 100) }
        }
        return values.max()
    }

    /// Conservative detection of busy, familiar tools started outside NotchBot.
    /// No command arguments are inspected or retained, and no process is controlled.
    private static func observedWorkloads() -> [ObservedWorkload] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/ps")
        process.arguments = ["-axo", "pgid=,pcpu=,comm="]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return [] }
        let bytes = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return [] }
        var result: [ObservedWorkload] = []
        for line in String(decoding: bytes, as: UTF8.self).split(separator: "\n") {
            let fields = line.split(maxSplits: 2, whereSeparator: { $0.isWhitespace })
            guard fields.count == 3, let group = Int32(fields[0]), let cpu = Double(fields[1]), cpu >= 15 else { continue }
            let name = URL(fileURLWithPath: String(fields[2])).lastPathComponent.lowercased()
            let label: String?
            if name == "blender" { label = "Blender" }
            else if name == "ffmpeg" { label = "FFmpeg" }
            else if name.hasPrefix("qemu-system") || name == "emulator" { label = "Android emulator" }
            else if name == "xcodebuild" || name == "xctest" { label = "Xcode tests/build" }
            else if name == "simulator" { label = "iOS simulator" }
            else { label = nil }
            if let label, !result.contains(where: { $0.group == group && $0.name == label }) {
                result.append(.init(name: label, group: group))
            }
        }
        return result
    }
}
