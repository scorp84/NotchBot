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
    for line in AnyIterator({ readLine() }) {
        guard let bytes = line.data(using: .utf8),
              let request = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any],
              let method = request["method"] as? String else { continue }
        let params = request["params"] as? [String: Any] ?? [:]
        if method == "notifications/cancelled", let id = params["requestId"] as? AnyHashable {
            waits.cancel(id)
        }
        guard let id = request["id"] else { continue }
        do {
            let result: [String: Any]
            switch method {
            case "initialize":
                let requested = params["protocolVersion"] as? String ?? "2024-11-05"
                let supported = ["2024-11-05", "2025-03-26", "2025-06-18", "2025-11-25"]
                result = ["protocolVersion": supported.contains(requested) ? requested : "2025-06-18",
                          "capabilities": ["tools": [:]], "serverInfo": ["name": "notchbot-resource", "version": "1.1.1"]]
            case "ping": result = [:]
            case "tools/list":
                result = ["tools": [
                    ["name": "queue_status", "description": "Read the local Mac resource queue and current admission signals.",
                     "inputSchema": ["type": "object", "properties": [:]], "annotations": ["readOnlyHint": true]],
                    ["name": "job_status", "description": "Read a specific queued job by UUID.", "inputSchema": [
                        "type": "object", "properties": ["id": ["type": "string"]], "required": ["id"]], "annotations": ["readOnlyHint": true]],
                    ["name": "run_instructions", "description": "Get the queue-aware wrapper syntax for a heavy command; execute it through your normal shell tool.",
                     "inputSchema": ["type": "object", "properties": [:]], "annotations": ["readOnlyHint": true]],
                    ["name": "request_slot", "description": "Queue a cooperative reservation before using a heavy native tool. Call poll_slot with waitSeconds=50 until granted; always release when the workload really ends. Do not combine with the CLI wrapper for the same job.",
                     "inputSchema": ["type": "object", "properties": [
                        "title": ["type": "string"], "agent": ["type": "string"], "project": ["type": "string"],
                        "class": ["type": "string", "enum": JobClass.allCases.map(\.rawValue)]],
                        "required": ["title", "class"]], "annotations": ["readOnlyHint": false, "destructiveHint": false]],
                    ["name": "poll_slot", "description": "Use waitSeconds=50 to wait locally without repeated model calls. On timeout repeat with the same id. Start only if granted. Respect priorityNotice. On stop, clean up and release.",
                     "inputSchema": ["type": "object", "properties": ["id": ["type": "string"],
                         "waitSeconds": ["type": "integer", "minimum": 0, "maximum": 50, "default": 0]], "required": ["id"]],
                     "annotations": ["readOnlyHint": false, "destructiveHint": false]],
                    ["name": "release_slot", "description": "Release your reservation only after the actual external workload has ended; pass success=false if it failed.",
                     "inputSchema": ["type": "object", "properties": ["id": ["type": "string"], "success": ["type": "boolean"]], "required": ["id", "success"]],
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
                    let job = ResourceJob(title: title, agent: args["agent"] as? String ?? "MCP",
                                          project: args["project"] as? String ?? "Native tools", kind: kind,
                                          owner: owner, mode: .reservation)
                    let position = try queue.submit(job)
                    value = try object(ReservationStatus(job: job, granted: false, reason: "Call poll_slot with waitSeconds=50",
                                                         queuePosition: position))
                case "poll_slot":
                    guard let owner, let raw = args["id"] as? String, let uuid = UUID(uuidString: raw) else { throw CLIError.usage }
                    guard let seconds = (args["waitSeconds"] ?? 0) as? Int, (0...50).contains(seconds),
                          let key = id as? AnyHashable else { throw CLIError.usage }
                    if seconds > 0 {
                        try waits.start(key, job: uuid, seconds: seconds)
                        continue
                    }
                    guard !waits.isWaiting(uuid) else { throw QueueError.invalidState }
                    value = try object(queue.pollReservation(uuid, owner: owner, metrics: .sample()))
                case "release_slot":
                    guard let owner, let raw = args["id"] as? String, let uuid = UUID(uuidString: raw),
                          let success = args["success"] as? Bool else { throw CLIError.usage }
                    try queue.releaseReservation(uuid, owner: owner, success: success)
                    value = try object(queue.job(uuid))
                default: throw CLIError.usage
                }
                let data = try JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys])
                result = ["content": [["type": "text", "text": String(decoding: data, as: UTF8.self)]]]
            default:
                waits.send(["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "Method not found"]])
                continue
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
