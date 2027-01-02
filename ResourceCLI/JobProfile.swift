import Foundation
import ResourceCore

/// Never parse arbitrary shell expressions, store command text or guess locks from titles.
struct JobProfile {
    var tool: String?
    var task: String?
    var deviceKey: String?
    var buildKey: String?

    func apply(to job: inout ResourceJob, command: [String] = []) throws {
        if let tool, !ResourceJob.toolFamilies.contains(tool) { throw CLIError.usage }
        if let task, !ResourceJob.taskNames.contains(task) { throw CLIError.usage }
        for key in [deviceKey, buildKey].compactMap({ $0 }) {
            guard ResourceJob.validKey(key) else { throw CLIError.usage }
        }
        if deviceKey != nil && !job.kind.isDevice { throw CLIError.usage }
        job.deviceKey = deviceKey?.lowercased()
        job.buildKey = buildKey?.lowercased()
        job.task = task
        job.workload = tool
        guard !command.isEmpty else { return }
        var args = command[...]
        func name() -> String {
            guard let first = args.first else { return "" }
            return URL(fileURLWithPath: first).lastPathComponent.lowercased()
        }
        if name() == "env" {
            args = args.dropFirst().drop(while: { $0.contains("=") })
        }
        if name() == "xcrun" {
            args = args.dropFirst()
            if ["-sdk", "--sdk"].contains(args.first ?? "") { args = args.dropFirst(2) }
        }
        let executable = name()
        if job.workload == nil {
            if ResourceJob.toolFamilies.contains(executable) {
                job.workload = executable
            } else if executable == "xcodebuild_shared.sh" {
                job.workload = "xcodebuild"
            } else {
                job.workload = "other"
            }
        }
        guard job.task == nil else { return }
        let flags = args.dropFirst()
        if executable == "swift", let action = flags.first, ["test", "build"].contains(action) {
            job.task = action
        } else if executable == "xcodebuild" || executable == "xcodebuild_shared.sh" {
            if flags.contains("archive") { job.task = "archive" }
            else if flags.contains("test") || flags.contains("test-without-building") { job.task = "test" }
            else if flags.contains("build") { job.task = "build" }
        } else if ["gradle", "gradlew"].contains(executable) {
            let names = flags.filter { !$0.hasPrefix("-") }.compactMap { $0.split(separator: ":").last?.lowercased() }
            if names.contains(where: { $0.hasPrefix("test") || $0.hasPrefix("connected") }) { job.task = "test" }
            else if names.contains(where: { $0.hasPrefix("assemble") || $0 == "build" }) { job.task = "build" }
        } else if executable == "verify.sh" {
            job.task = "verify"
        }
    }
}
