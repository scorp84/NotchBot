import Foundation
import ResourceCore
import Darwin

/// Local stdio adapter. Reservations coordinate native tools but never execute
/// arbitrary commands or bypass any existing tool approval.
func serveMCP(queue: ResourceQueue) {
    let owner = ProcessIdentity.identify(ProcessInfo.processInfo.processIdentifier)
    func object<T: Encodable>(_ value: T) throws -> Any {
        try JSONSerialization.jsonObject(with: JSONEncoder().encode(value))
    }
    signal(SIGPIPE, SIG_IGN)
    let waits = MCPWaits(queue: queue, owner: owner)
    defer { waits.disconnect() }
    while let line = readLine() {
        autoreleasepool { handle(line) }
    }

    func handle(_ line: String) {
        guard let bytes = line.data(using: .utf8),
              let request = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any],
              let method = request["method"] as? String else { return }
        let params = request["params"] as? [String: Any] ?? [:]
        if method == "notifications/cancelled", let id = params["requestId"] as? AnyHashable {
            waits.cancel(id)
        }
        guard let id = request["id"] else { return }
        do {
            let result: [String: Any]
            switch method {
            case "initialize":
                let requested = params["protocolVersion"] as? String ?? "2024-11-05"
                let supported = ["2024-11-05", "2025-03-26", "2025-06-18", "2025-11-25"]
                result = ["protocolVersion": supported.contains(requested) ? requested : "2025-06-18",
                          "capabilities": ["tools": [:]], "serverInfo": ["name": "notchbot-resource", "version": "1.4.0"]]
            case "ping": result = [:]
            case "tools/list":
                result = ["tools": [
                    ["name": "queue_status", "description": "Read the local Mac resource queue and current admission signals.",
                     "inputSchema": ["type": "object", "properties": [:]], "annotations": ["readOnlyHint": true]],
                    ["name": "job_status", "description": "Read a specific queued job by UUID.", "inputSchema": [
                        "type": "object", "properties": ["id": ["type": "string"]], "required": ["id"]], "annotations": ["readOnlyHint": true]],
                    ["name": "run_instructions", "description": "Get the queue-aware wrapper syntax for a heavy command; execute it through your normal shell tool.",
                     "inputSchema": ["type": "object", "properties": [:]], "annotations": ["readOnlyHint": true]],
                    ["name": "request_slot", "description": "Queue a cooperative reservation before using a heavy native tool. Call poll_slot with waitSeconds=50 until granted; always release when the workload really ends. Include the project folder name and exact tool family when known to enable adaptive RAM budgets. Never guess. Do not combine with the CLI wrapper for the same job.",
                     "inputSchema": ["type": "object", "properties": [
                        "title": ["type": "string"], "agent": ["type": "string"], "project": ["type": "string"],
                        "tool": ["type": "string", "enum": ResourceJob.toolFamilies],
                        "task": ["type": "string", "enum": ResourceJob.taskNames],
                        "deviceKey": ["type": "string", "description": "Known, stable device lock ID. Omit for unknown or shared targets."],
                        "buildKey": ["type": "string", "description": "Known, stable build root lock ID. Never send a path. Supply both keys only with independent locks."],
                        "class": ["type": "string", "enum": JobClass.allCases.map(\.rawValue)]],
                        "required": ["title", "class"]], "annotations": ["readOnlyHint": false, "destructiveHint": false]],
                    ["name": "poll_slot", "description": "Use waitSeconds=50 to wait locally without repeated model calls. On timeout repeat with the same id. Start only if granted. Respect priorityNotice. On stop, clean up and release.",
                     "inputSchema": ["type": "object", "properties": ["id": ["type": "string"],
                         "waitSeconds": ["type": "integer", "minimum": 0, "maximum": 50, "default": 0]], "required": ["id"]],
                     "annotations": ["readOnlyHint": false, "destructiveHint": false]],
                    ["name": "track_process", "description": "Optional after grant: identify the native tool’s own newly launched process group leader for RAM sampling when its working directory differs. Only pass a PID explicitly returned by the tool. Never guess or pass a shared worker.",
                     "inputSchema": ["type": "object", "properties": ["id": ["type": "string"],
                         "pid": ["type": "integer", "minimum": 2, "maximum": 2147483647]], "required": ["id", "pid"]],
                     "annotations": ["readOnlyHint": false, "destructiveHint": false]],
                    ["name": "release_slot", "description": "Release your reservation only after the actual external workload has ended; pass success=false if it failed. Only include peakBytes and sampleCount for actual job-specific memory measured by the tool at one-second intervals. Never estimate or report system memory.",
                     "inputSchema": ["type": "object", "properties": ["id": ["type": "string"], "success": ["type": "boolean"],
                        "peakBytes": ["type": "integer", "minimum": 1],
                        "sampleCount": ["type": "integer", "minimum": 3]], "required": ["id", "success"]],
                     "annotations": ["readOnlyHint": false, "destructiveHint": false]]
                ]]
            case "tools/call":
                let name = params["name"] as? String ?? ""
                let args = params["arguments"] as? [String: Any] ?? [:]
                let value: Any
                switch name {
                case "queue_status": value = try object(queue.snapshot())
                case "job_status":
                    guard let raw = args["id"] as? String, let uuid = UUID(uuidString: raw) else { throw CLIError.usage }
                    value = try object(queue.job(uuid))
                case "run_instructions": value = ["command": "notchbot-resource run --class emulator --agent Codex --title 'Android test' -- <command> <args>",
                                                    "classes": JobClass.allCases.map(\.rawValue),
                                                    "behavior": "The wrapper waits for admission, streams output and returns the original exit status. Never launch heavy work directly. Use an existing shell approval flow."]
                case "request_slot":
                    guard let owner, let title = args["title"] as? String, !title.isEmpty,
                          let raw = args["class"] as? String, let kind = JobClass(rawValue: raw) else { throw CLIError.usage }
                    var job = ResourceJob(title: title, agent: args["agent"] as? String ?? "MCP",
                                          project: args["project"] as? String ?? "Native tools", kind: kind,
                                          owner: owner, mode: .reservation)
                    if let tool = args["tool"] {
                        guard let family = tool as? String, ResourceJob.toolFamilies.contains(family),
                              let project = args["project"] as? String, project.count <= 100,
                              !project.contains("/"), !project.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                              project != "Native tools" else { throw CLIError.usage }
                        job.workload = family
                    }
                    for field in ["task", "deviceKey", "buildKey"] where args[field] != nil {
                        guard args[field] is String else { throw CLIError.usage }
                    }
                    try JobProfile(tool: job.workload, task: args["task"] as? String,
                                   deviceKey: args["deviceKey"] as? String,
                                   buildKey: args["buildKey"] as? String).apply(to: &job)
                    let position = try queue.submit(job)
                    value = try object(ReservationStatus(job: job, granted: false, reason: "Call poll_slot with waitSeconds=50",
                                                         queuePosition: position))
                case "poll_slot":
                    guard let owner, let raw = args["id"] as? String, let uuid = UUID(uuidString: raw) else { throw CLIError.usage }
                    guard let seconds = (args["waitSeconds"] ?? 0) as? Int, (0...50).contains(seconds),
                          let key = id as? AnyHashable else { throw CLIError.usage }
                    if seconds > 0 {
                        try waits.start(key, job: uuid, seconds: seconds)
                        return
                    }
                    guard !waits.isWaiting(uuid) else { throw QueueError.invalidState }
                    let status = try queue.deferredStatus(uuid, owner: owner)
                        ?? queue.pollReservation(uuid, owner: owner, metrics: .sample())
                    waits.memory.granted(status)
                    value = try object(status)
                case "track_process":
                    guard let raw = args["id"] as? String, let uuid = UUID(uuidString: raw),
                          let pid = args["pid"] as? Int32, pid > 1 else { throw CLIError.usage }
                    try waits.memory.pin(uuid, pid: pid)
                    value = ["tracking": true]
                case "release_slot":
                    guard let owner, let raw = args["id"] as? String, let uuid = UUID(uuidString: raw),
                          let success = args["success"] as? Bool else { throw CLIError.usage }
                    // Unusable optional telemetry must never strand a slot.
                    var report: ReservationPeak?
                    if let bytes = args["peakBytes"] as? NSNumber, let samples = args["sampleCount"] as? NSNumber,
                       CFGetTypeID(bytes) != CFBooleanGetTypeID(), CFGetTypeID(samples) != CFBooleanGetTypeID(),
                       let peak = UInt64(bytes.stringValue), let count = Int(samples.stringValue) {
                        report = ReservationPeak(bytes: peak, samples: count, source: .reported)
                    }
                    try waits.memory.release(uuid, owner: owner, success: success, report: report)
                    value = try object(queue.job(uuid))
                default: throw CLIError.usage
                }
                let data = try JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys])
                result = ["content": [["type": "text", "text": String(decoding: data, as: UTF8.self)]]]
            default:
                waits.send(["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "Method not found"]])
                return
            }
            waits.send(["jsonrpc": "2.0", "id": id, "result": result])
        } catch {
            if method == "tools/call" {
                waits.send(["jsonrpc": "2.0", "id": id, "result": ["isError": true, "content": [["type": "text", "text": error.localizedDescription]]]])
            } else {
                waits.send(["jsonrpc": "2.0", "id": id, "error": ["code": -32603, "message": error.localizedDescription]])
            }
        }
    }
}
