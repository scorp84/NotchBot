import AppKit
import SwiftUI

/// The signed bundle supplies the installer, hook, skill and CLI. Nothing is
/// written to an agent's configuration until the user chooses Install.
@MainActor
enum QueueSetup {
    private static let agents: [Harness] = [.codex, .claude, .grokBuild]
    private static var window: NSWindow?
    private static let prompted = "resourceQueueSetupOfferedV1"
    private static var installing = false

    private static var script: URL? {
        Bundle.main.url(forResource: "install-resource-guards", withExtension: "py", subdirectory: "Queue")
    }

    private static func detected(_ agent: Harness) -> Bool {
        FileManager.default.fileExists(atPath: FileUtil.home.appendingPathComponent("." + agent.rawValue).path)
    }

    static var isOpen: Bool { installing || window?.isVisible == true }

    static func offerOnce() {
        guard script != nil, !UserDefaults.standard.bool(forKey: prompted),
              agents.contains(where: detected) else { return }
        show()
    }

    static func show() {
        guard !installing else { return }
        if let window, window.isVisible {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            return
        }
        guard let script else {
            alert("Queue setup unavailable", "Open the packaged NotchBot app to install agent hooks.")
            return
        }
        let installed = Set(agents.filter { agent in
            let name = agent == .claude ? "settings.json" : "hooks.json"
            let url = FileUtil.home.appendingPathComponent(".\(agent.rawValue)/\(name)")
            return (try? String(contentsOf: url, encoding: .utf8))?.contains(".notchbot/resource_guard.py") == true
        })
        let view = QueueSetupView(agents: agents, detected: Set(agents.filter(detected)), installed: installed,
                                  cancel: { window?.close() }) { selected, remove in
            apply(selected.map(\.displayName), remove: remove, script: script)
        }
        let panel = NSWindow(contentViewController: NSHostingController(rootView: view))
        panel.styleMask = [.titled, .closable, .fullSizeContentView]
        panel.title = "NotchBot Resource Queue"
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isReleasedWhenClosed = false
        panel.isMovableByWindowBackground = true
        if let content = panel.contentView { panel.setContentSize(content.fittingSize) }
        panel.center()
        window = panel
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        UserDefaults.standard.set(true, forKey: prompted)
    }

    private static func apply(_ selected: [String], remove: Bool, script: URL) {
        guard !installing, !selected.isEmpty else { return }
        installing = true
        defer { installing = false }
        if remove {
            let confirm = NSAlert()
            confirm.messageText = "Disconnect \(selected.joined(separator: ", "))?"
            confirm.informativeText = "Remove queue hooks, rules, bundled skills and server entries. The shared helper, queue history and running jobs stay in place."
            confirm.addButton(withTitle: "Cancel")
            confirm.addButton(withTitle: "Disconnect")
            guard confirm.runModal() == .alertSecondButtonReturn else { return }
        }
        do {
            // Avoid invoking the Python shim's install dialog on a Mac without developer tools.
            let check = Process()
            check.executableURL = URL(fileURLWithPath: "/usr/bin/xcode-select")
            check.arguments = ["-p"]
            check.standardOutput = FileHandle.nullDevice
            check.standardError = FileHandle.nullDevice
            try check.run()
            check.waitUntilExit()
            guard check.terminationStatus == 0 else {
                alert("Developer tools required", "Install Xcode or Command Line Tools, then choose Set Up Agent Queue again.")
                return
            }
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            process.arguments = ["-IS", script.path] + (remove ? ["--remove"] : []) + selected
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            try process.run()
            let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            process.waitUntilExit()
            guard process.terminationStatus == 0 else {
                alert("Couldn’t update agent setup", output)
                return
            }
            window?.close()
            var detail = "Restart the selected agents to reload their configuration."
            if !remove && selected.contains("Codex") {
                detail += " In Codex, open /hooks to review and trust the two NotchBot hooks."
            }
            if output.contains("Previous files saved") {
                detail += "\n\nPrevious settings are in ~/.notchbot/backups/."
            }
            alert(remove ? "Queue connections removed" : "Queue setup complete", detail)
        } catch {
            alert("Couldn’t update agent setup", error.localizedDescription)
        }
    }

    private static func alert(_ title: String, _ detail: String) {
        let dialog = NSAlert()
        dialog.messageText = title
        dialog.informativeText = detail
        dialog.runModal()
    }
}
