import Foundation
import Darwin
import ResourceCore

func stderr(_ text: String) {
    FileHandle.standardError.write(Data((text + "\n").utf8))
}

final class Cancellation {
    private let lock = NSLock()
    private var requested = false
    private var sources: [DispatchSourceSignal] = []
    init() {
        for sig in [SIGINT, SIGTERM, SIGHUP] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .global(qos: .utility))
            source.setEventHandler { [weak self] in
                guard let self else { return }
                self.lock.lock(); self.requested = true; self.lock.unlock()
            }
            source.resume()
            sources.append(source)
        }
    }
    var isRequested: Bool { lock.lock(); defer { lock.unlock() }; return requested }
}

struct RunOptions {
    var kind: JobClass = .heavy
    var agent = ProcessInfo.processInfo.environment["NOTCHBOT_AGENT"] ?? "CLI"
    var project = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).lastPathComponent
    var title: String?
    var waitSeconds: TimeInterval = 3600
    var command: [String] = []
    var profile = JobProfile()

    init(_ args: [String]) throws {
        var i = 0
        while i < args.count {
            let key = args[i]
            if key == "--" { command = Array(args.dropFirst(i + 1)); break }
            guard i + 1 < args.count else { throw CLIError.usage }
            let value = args[i + 1]; i += 2
            switch key {
            case "--class":
                guard let parsed = JobClass(rawValue: value) else { throw CLIError.usage }; kind = parsed
            case "--agent": agent = value
            case "--project": project = value
            case "--title": title = value
            case "--tool": profile.tool = value
            case "--task": profile.task = value
            case "--device-key": profile.deviceKey = value
            case "--build-key": profile.buildKey = value
            case "--wait-timeout":
                guard let seconds = Double(value), seconds.isFinite, seconds > 0 else { throw CLIError.usage }
                waitSeconds = seconds
            default: throw CLIError.usage
            }
        }
        guard !command.isEmpty, !command[0].isEmpty else { throw CLIError.usage }
    }
}

enum CLIError: LocalizedError {
    case usage, identity, spawn(Int32)
    var errorDescription: String? {
        switch self {
        case .usage: return "Invalid arguments. See notchbot-resource help."
        case .identity: return "Could not identify wrapper process"
        case .spawn(let code): return "Cannot launch command: \(String(cString: strerror(code)))"
        }
    }
}

/// Starts a job as a new process group; retains pipes, stdout, stderr, working directory,
/// and environment. The scheduler does not execute shell strings on the user's behalf.
func spawnCommand(_ command: [String]) throws -> Int32 {
    var attr: posix_spawnattr_t?
    var rc = posix_spawnattr_init(&attr)
    guard rc == 0 else { throw CLIError.spawn(rc) }
    defer { posix_spawnattr_destroy(&attr) }
    var defaults = sigset_t()
    sigemptyset(&defaults)
    for sig in [SIGINT, SIGTERM, SIGHUP, SIGPIPE] { sigaddset(&defaults, sig) }
    var mask = sigset_t(); sigemptyset(&mask)
    rc = posix_spawnattr_setsigdefault(&attr, &defaults)
    guard rc == 0 else { throw CLIError.spawn(rc) }
    rc = posix_spawnattr_setsigmask(&attr, &mask)
    guard rc == 0 else { throw CLIError.spawn(rc) }
    rc = posix_spawnattr_setpgroup(&attr, 0)
    guard rc == 0 else { throw CLIError.spawn(rc) }
    rc = posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK))
    guard rc == 0 else { throw CLIError.spawn(rc) }
    var argv: [UnsafeMutablePointer<CChar>?] = command.map { strdup($0) } + [nil]
    defer { for ptr in argv { free(ptr) } }
    // Commands are noninteractive. A background group reading a controlling TTY
    // receives SIGTTIN and can hold a slot forever. Preserve redirected stdin.
    var actions: posix_spawn_file_actions_t?
    rc = posix_spawn_file_actions_init(&actions)
    guard rc == 0 else { throw CLIError.spawn(rc) }
    defer { posix_spawn_file_actions_destroy(&actions) }
    if isatty(STDIN_FILENO) == 1 {
        rc = posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
        guard rc == 0 else { throw CLIError.spawn(rc) }
    }
    var pid: pid_t = 0
    rc = command[0].withCString { executable in
        argv.withUnsafeMutableBufferPointer { buf in
            posix_spawnp(&pid, executable, &actions, &attr, buf.baseAddress!, environ)
        }
    }
    guard rc == 0 else { throw CLIError.spawn(rc) }
    return pid
}

func runJob(_ options: RunOptions, queue: ResourceQueue) throws -> Int32 {
    guard let owner = ProcessIdentity.identify(getpid()) else { throw CLIError.identity }
    var job = ResourceJob(title: options.title ?? URL(fileURLWithPath: options.command[0]).lastPathComponent,
                          agent: options.agent, project: options.project, kind: options.kind, owner: owner)
    job.applicationBundleID = JobApplication.bundleIdentifier(forExecutable: options.command[0])
    try options.profile.apply(to: &job, command: options.command)
    let cancel = Cancellation()
    let initialPosition = try queue.submit(job)
    stderr("[NotchBot] Queued \(job.id.uuidString) at #\(initialPosition)")
    var lastChange: PriorityChange?
    let deadline = Date().addingTimeInterval(options.waitSeconds)
    var lastReason = ""
    var child: Int32?
    do {
        while true {
            if cancel.isRequested || Date() >= deadline {
                try queue.cancel(job.id, timedOut: !cancel.isRequested)
                stderr(cancel.isRequested ? "[NotchBot] Cancelled while waiting" : "[NotchBot] Wait timeout")
                return cancel.isRequested ? 130 : 124
            }
            do {
                // A command-line process has no AppKit run loop to drain
                // temporary Foundation objects during a long wait.
                let status = try autoreleasepool {
                    try queue.deferredStatus(job.id, owner: owner)
                        ?? queue.claimCommand(job.id, owner: owner, metrics: .sample())
                }
                if let change = status.job.priorityChange, change != lastChange {
                    stderr("[NotchBot] \(change.message)")
                    lastChange = change
                }
                if status.granted { job = status.job }
                if !status.granted {
                    guard let reason = status.reason, let position = status.queuePosition else { throw QueueError.invalidState }
                    let update = "Waiting at #\(position): \(reason)"
                    if update != lastReason { stderr("[NotchBot] \(update)"); lastReason = update }
                    Thread.sleep(forTimeInterval: 1)
                    continue
                }
            } catch QueueError.invalidState {
                if try queue.job(job.id).state == .cancelled { return 130 }
                throw QueueError.invalidState
            }
            break
        }
        if try cancel.isRequested || queue.job(job.id).cancelRequested {
            try queue.finish(job.id, owner: owner, code: 130, cancelled: true)
            return 130
        }
        stderr("[NotchBot] Started \(job.id.uuidString)")
        let pid = try spawnCommand(options.command)
        child = pid
        try queue.attachChild(job.id, owner: owner, group: pid)
        job.childGroup = pid
        let monitor = RunMonitor()
        var stopped = false
        var nextSample = Date.distantPast
        var code: Int32?
        var cancelled = false
        var terminatingAt: Date?
        while true {
            if code == nil {
                var status: Int32 = 0
                let result = waitpid(pid, &status, WNOHANG | WUNTRACED | WCONTINUED)
                if result == pid {
                    let signal = status & 0x7f
                    if signal == 0x7f {
                        // Darwin WIFSTOPPED / WIFCONTINUED. Neither means the group exited.
                        stopped = (status >> 8) != SIGCONT
                        stderr(stopped ? "[NotchBot] Suspended · slot retained" : "[NotchBot] Continued")
                        try? queue.updateRun(job.id, owner: owner, peak: monitor.peak,
                                             observation: monitor.observation, suspended: stopped)
                    } else {
                        code = signal == 0 ? (status >> 8) & 0xff : 128 + signal
                    }
                } else if result < 0 && errno != EINTR { code = 1 }
            }
            // Child process groups may contain still-active worker processes.
            if code != nil && !ProcessIdentity.groupAlive(pid) { break }
            if !cancelled && Date() >= nextSample {
                nextSample = Date().addingTimeInterval(1)
                autoreleasepool { try? monitor.sampleCommand(job, queue: queue) }
            }
            if try cancel.isRequested || autoreleasepool(invoking: { try queue.job(job.id).cancelRequested }) {
                cancelled = true
                if terminatingAt == nil {
                    terminatingAt = Date()
                    _ = kill(-pid, SIGTERM)
                    if stopped || monitor.suspended { _ = kill(-pid, SIGCONT) }
                } else if Date().timeIntervalSince(terminatingAt!) > 10 {
                    _ = kill(-pid, SIGKILL)
                }
            }
            Thread.sleep(forTimeInterval: 0.25)
        }
        child = nil
        let result = cancelled ? 130 : (code ?? 1)
        try queue.finish(job.id, owner: owner, code: result, cancelled: cancelled, peakBytes: monitor.measuredPeak, observation: monitor.observation)
        stderr("[NotchBot] Finished \(job.id.uuidString), exit \(result)")
        return result
    } catch {
        if let pid = child {
            // No untracked work on bookkeeping failure. Terminate only our own group.
            _ = kill(-pid, SIGTERM)
            let stop = Date().addingTimeInterval(3)
            while ProcessIdentity.groupAlive(pid) && Date() < stop {
                var status: Int32 = 0; _ = waitpid(pid, &status, WNOHANG)
                Thread.sleep(forTimeInterval: 0.1)
            }
            if ProcessIdentity.groupAlive(pid) { _ = kill(-pid, SIGKILL) }
            var status: Int32 = 0
            while waitpid(pid, &status, 0) < 0 && errno == EINTR {}
            // If remaining descendants exist, leave the reservation for reconciliation.
            if ProcessIdentity.groupAlive(pid) { throw error }
        }
        try? queue.finish(job.id, owner: owner, code: 1, cancelled: false)
        throw error
    }
}
