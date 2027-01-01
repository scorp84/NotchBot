import Foundation

public enum GPULevel: String, Sendable, Equatable {
    case idle = "Idle"
    case low = "Low"
    case medium = "Medium"
    case high = "High"
}

public struct ProcessUsage: Identifiable, Sendable, Equatable {
    public var id: Int32 { pid }
    public let pid: Int32
    public let parentPID: Int32
    public let name: String
    /// Ephemeral, for resolving this particular installation's icon.
    public let applicationURL: URL?
    public let cpu: Double?
    public let memoryBytes: UInt64?
    public let gpu: GPULevel?

    public init(pid: Int32, parentPID: Int32, name: String, cpu: Double?, memoryBytes: UInt64?, gpu: GPULevel?,
                applicationURL: URL? = nil) {
        self.pid = pid
        self.parentPID = parentPID
        self.name = name
        self.applicationURL = applicationURL
        self.cpu = cpu
        self.memoryBytes = memoryBytes
        self.gpu = gpu
    }
}

public struct JobUsage: Sendable, Equatable {
    /// Observed CPU time as a fraction of all logical CPUs over the interval.
    public let cpu: Double?
    public let memoryBytes: UInt64?
    public let gpu: GPULevel?
    public let processes: [ProcessUsage]

    /// Keep a shell or language runtime from obscuring an app launched by the job.
    public var mainProcess: ProcessUsage? {
        processes.max {
            ($0.applicationURL == nil ? 0 : 1, $0.memoryBytes ?? 0, $0.cpu ?? 0)
                < ($1.applicationURL == nil ? 0 : 1, $1.memoryBytes ?? 0, $1.cpu ?? 0)
        }
    }

    public init(cpu: Double?, memoryBytes: UInt64?, gpu: GPULevel?, processes: [ProcessUsage]) {
        self.cpu = cpu
        self.memoryBytes = memoryBytes
        self.gpu = gpu
        self.processes = processes
    }
}
