import AppKit
import ResourceCore

@MainActor
final class AppUpdater {
    private let app = Bundle.main.bundleURL
    private let defaults = UserDefaults.standard
    private let queue = ResourceQueue()
    private var pending: GitHubRelease?
    private var checking = false
    private var retryAfter = Date.distantPast
    private(set) var status: String?
    var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "" }

    var supported: Bool {
        #if arch(arm64)
        let paths = ["/Applications/NotchBot.app", NSHomeDirectory() + "/Applications/NotchBot.app"]
        return paths.contains(app.path) && app.resolvingSymlinksInPath().path == app.path
            && Bundle.main.bundleIdentifier == "com.florian.notchbot"
        #else
        return false
        #endif
    }

    var automatic: Bool {
        get { !defaults.bool(forKey: "disableAutomaticUpdates") }
        set {
            defaults.set(!newValue, forKey: "disableAutomaticUpdates")
            if !newValue { pending = nil; status = nil }
        }
    }

    func start() {
        guard supported else { return }
        // Only a local timer. No agent, daemon or scheduled background service.
        let timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.check() }
        }
        timer.tolerance = 5
        check()
    }

    func check(manual: Bool = false) {
        guard supported, !checking, manual || ((automatic || pending != nil) && Date() >= retryAfter) else { return }
        let last = defaults.object(forKey: "lastReleaseCheck") as? Date ?? .distantPast
        guard manual || pending != nil || Date().timeIntervalSince(last) >= 86400 else { return }
        let explicit = manual || (!automatic && pending != nil)
        checking = true
        Task {
            defer { checking = false }
            do {
                if pending == nil || manual {
                    status = "Checking GitHub…"
                    let release = try await GitHubRelease.latest()
                    guard explicit || automatic else { status = nil; return }
                    pending = release.newer(than: version) ? release : nil
                    if pending == nil { defaults.set(Date(), forKey: "lastReleaseCheck") }
                }
                guard let release = pending else { status = manual ? "Up to date" : nil; return }
                let waiting = "Update \(release.version) pending"
                status = waiting
                guard canRestart, try queue.performIfIdle({}) else { return }
                status = "Preparing \(release.version)…"
                let original = try app.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier
                let folder = app.deletingLastPathComponent().appendingPathComponent(".notchbot-\(UUID().uuidString)")
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                        attributes: [.posixPermissions: 0o700])
                var cleanup = true
                defer { if cleanup { try? FileManager.default.removeItem(at: folder) } }
                let replacement = try await release.stage(in: folder, current: version)
                guard explicit || automatic else { status = nil; return }
                status = waiting
                guard canRestart, try queue.performIfIdle({
                    // Another installation may have replaced this path during the download.
                    let current = try app.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier
                    guard original?.isEqual(current) == true else { throw CocoaError(.fileWriteFileExists) }
                    try Self.swap(app, replacement)
                }) else { return }
                // The old bundle stays intact until Launch Services confirms the new launch.
                cleanup = false
                do {
                    let config = NSWorkspace.OpenConfiguration()
                    config.createsNewApplicationInstance = true
                    config.activates = false
                    _ = try await NSWorkspace.shared.openApplication(at: app, configuration: config)
                } catch {
                    try Self.swap(app, replacement)
                    cleanup = true
                    throw error
                }
                try? FileManager.default.removeItem(at: folder)
                NSApp.terminate(nil)
            } catch {
                pending = nil
                retryAfter = Date().addingTimeInterval(3600)
                status = "Update failed · retry later"
                NSLog("NotchBot update: %@", error.localizedDescription)
            }
        }
    }

    private var canRestart: Bool {
        !QueueSetup.isOpen && NSApp.modalWindow == nil && !NSApp.windows.contains { $0.attachedSheet != nil }
    }

    /// Same-volume atomic exchange. An interrupted or refused rename leaves both bundles intact.
    static func swap(_ a: URL, _ b: URL) throws {
        guard renamex_np(a.path, b.path, UInt32(RENAME_SWAP)) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }
}
