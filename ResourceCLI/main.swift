import Foundation
import Darwin
import ResourceCore

let args = Array(CommandLine.arguments.dropFirst())
let queue = ResourceQueue(directory: ProcessInfo.processInfo.environment["NOTCHBOT_RESOURCE_DIR"].map {
    URL(fileURLWithPath: $0, isDirectory: true)
} ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".notchbot/resources", isDirectory: true))

func printJSON<T: Encodable>(_ value: T) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    print(String(decoding: try encoder.encode(value), as: UTF8.self))
}
func jobID(_ index: Int) throws -> UUID {
    guard args.count > index, let id = UUID(uuidString: args[index]) else { throw CLIError.usage }
    return id
}

do {
    switch args.first {
    case "run": exit(try runJob(RunOptions(Array(args.dropFirst())), queue: queue))
    case "status": try printJSON(queue.snapshot())
    case "job": try printJSON(queue.job(jobID(1)))
    case "pause": try queue.setPaused(true)
    case "resume": try queue.setPaused(false)
    case "cancel": try queue.cancel(jobID(1))
    case "release-orphan": try queue.releaseOrphanedReservation(jobID(1))
    case "move":
        guard args.count == 3, let index = Int(args[2]), index >= 1 else { throw CLIError.usage }
        try queue.move(jobID(1), to: index - 1)
    case "mcp": serveMCP(queue: queue)
    case "help", "--help", "-h", nil:
        print("""
        NotchBot Resource Manager
          notchbot-resource run [--class build|simulator|emulator|render|heavy]
            [--tool FAMILY] [--task ACTION] [--device-key ID] [--build-key ID]
            [--agent NAME] [--project NAME] [--title TITLE] [--wait-timeout SECONDS]
            -- COMMAND [ARGUMENTS...]
          notchbot-resource status | job UUID | pause | resume | cancel UUID | move UUID POSITION | release-orphan UUID
          notchbot-resource mcp
        """)
    default: throw CLIError.usage
    }
} catch {
    stderr("[NotchBot] \(error.localizedDescription)")
    exit(1)
}
