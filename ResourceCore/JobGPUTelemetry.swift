import Foundation
import IOKit

struct GPUQueueReading {
    let api: String
    let nanoseconds: UInt64
    let lastSubmittedTime: UInt64?

    func delta(from previous: Self) -> UInt64? {
        guard api == previous.api, nanoseconds >= previous.nanoseconds else { return nil }
        if let lastSubmittedTime, let oldTime = previous.lastSubmittedTime, lastSubmittedTime < oldTime { return nil }
        return nanoseconds - previous.nanoseconds
    }
}

struct GPUClientReading {
    // nil means the driver exposed a shape we cannot read. An empty array is valid.
    let queues: [GPUQueueReading]?
}

struct GPUProcessReading {
    var clients: [UInt64: GPUClientReading] = [:]

    var hasCounters: Bool { clients.values.contains { $0.queues?.isEmpty != true } }

    func delta(from previous: Self) -> Double? {
        guard hasCounters, clients.count == previous.clients.count else { return nil }
        var nanoseconds: Double = 0
        for (clientID, client) in clients {
            guard let queues = client.queues, let oldQueues = previous.clients[clientID]?.queues,
                  queues.count == oldQueues.count else { return nil }
            // AGX does not expose a queue identifier. Compare the rows in driver order
            // and discard the interval if any counter regresses.
            for (queue, oldQueue) in zip(queues, oldQueues) {
                guard let change = queue.delta(from: oldQueue) else { return nil }
                nanoseconds += Double(change)
            }
        }
        return nanoseconds
    }
}

struct GPUInterval {
    let nanoseconds: Double
    let elapsedNanoseconds: Double

    func level(including previous: Self?) -> GPULevel {
        let time = nanoseconds + (previous?.nanoseconds ?? 0)
        let elapsed = elapsedNanoseconds + (previous?.elapsedNanoseconds ?? 0)
        let rate = time / elapsed
        if rate == 0 { return .idle }
        if rate < 0.20 { return .low }
        if rate < 0.65 { return .medium }
        return .high
    }
}

enum JobGPURegistry {
    /// Driver counters are best-effort. A PID with no readable AppUsage stays unknown.
    static func sample(pids: Set<Int32>) -> [Int32: GPUProcessReading] {
        guard !pids.isEmpty else { return [:] }
        var accelerators: io_iterator_t = 0
        guard let matching = IOServiceMatching("IOAccelerator"),
              IOServiceGetMatchingServices(kIOMainPortDefault, matching, &accelerators) == KERN_SUCCESS else { return [:] }
        defer { IOObjectRelease(accelerators) }

        var readings: [Int32: GPUProcessReading] = [:]
        while case let accelerator = IOIteratorNext(accelerators), accelerator != 0 {
            defer { IOObjectRelease(accelerator) }
            var clients: io_iterator_t = 0
            guard IORegistryEntryGetChildIterator(accelerator, kIOServicePlane, &clients) == KERN_SUCCESS else { return [:] }
            defer { IOObjectRelease(clients) }
            while case let client = IOIteratorNext(clients), client != 0 {
                defer { IOObjectRelease(client) }
                guard let creator = property("IOUserClientCreator", of: client) as? String,
                      let pid = creatorPID(creator), pids.contains(pid),
                      let usage = property("AppUsage", of: client) else { continue }
                var clientID: UInt64 = 0
                guard IORegistryEntryGetRegistryEntryID(client, &clientID) == KERN_SUCCESS else { return [:] }
                readings[pid, default: GPUProcessReading()].clients[clientID] = GPUClientReading(queues: queues(usage))
            }
            guard IOIteratorIsValid(clients) != 0 else { return [:] }
        }
        return IOIteratorIsValid(accelerators) != 0 ? readings : [:]
    }

    static func creatorPID(_ creator: String) -> Int32? {
        guard creator.hasPrefix("pid "), let comma = creator.firstIndex(of: ","),
              let pid = Int32(creator[creator.index(creator.startIndex, offsetBy: 4)..<comma]), pid > 0 else { return nil }
        return pid
    }

    private static func property(_ key: String, of entry: io_registry_entry_t) -> CFTypeRef? {
        IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }

    private static func queues(_ usage: CFTypeRef) -> [GPUQueueReading]? {
        guard let entries = usage as? [[String: Any]] else { return nil }
        var readings: [GPUQueueReading] = []
        for entry in entries {
            guard let api = entry["API"] as? String,
                  let time = entry["accumulatedGPUTime"] as? UInt64 else { return nil }
            readings.append(GPUQueueReading(api: api, nanoseconds: time, lastSubmittedTime: entry["lastSubmittedTime"] as? UInt64))
        }
        return readings
    }
}
