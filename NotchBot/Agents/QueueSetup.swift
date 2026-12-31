import AppKit

/// The signed bundle supplies the installer, hook, skill and CLI. Nothing is
/// written to an agent's configuration until the user chooses Install.
@MainActor
enum QueueSetup {
    private static let clients = [("Codex", "Codex", ".codex"), ("Claude", "Claude Code", ".claude"),
                                  ("Cursor", "Cursor", ".cursor")]
    private static let prompted = "resourceQueueSetupOfferedV1"
    private static var installing = false

    private static var script: URL? {
        Bundle.main.url(forResource: "install-resource-guards", withExtension: "py", subdirectory: "Queue")
    }

    private static func detected(_ directory: String) -> Bool {
        FileManager.default.fileExists(atPath: FileUtil.home.appendingPathComponent(directory).path)
    }

    static func offerOnce() {
        guard script != nil, !UserDefaults.standard.bool(forKey: prompted),
              clients.contains(where: { detected($0.2) }) else { return }
        show()
    }

    static func show() {
        guard !installing else { return }
        guard let script else {
            alert("Queue setup unavailable", "Open the packaged NotchBot app to install agent hooks.")
            return
        }
        let dialog = NSAlert()
        dialog.messageText = "Connect agents to the resource queue?"
        dialog.informativeText = """
        Choose which agents should queue large builds, device tests and renders. Everyday coding stays unrestricted.

        NotchBot installs a local helper, hooks, instructions, skill and MCP entry for each selected agent. Existing files are backed up in ~/.notchbot/backups. Requires Python 3.9+ from Xcode or Command Line Tools.
        """
        let checks = clients.map { client in
            let check = NSButton(checkboxWithTitle: client.1, target: nil, action: nil)
            check.state = detected(client.2) ? .on : .off
            return check
        }
        let stack = NSStackView(views: checks)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.frame.size = stack.fittingSize
        dialog.accessoryView = stack
        dialog.addButton(withTitle: "Install or Update")
        dialog.addButton(withTitle: "Cancel")
        dialog.addButton(withTitle: "Disconnect Selected…")
        NSApp.activate(ignoringOtherApps: true)
        installing = true
        defer { installing = false }
        let result = dialog.runModal()
        UserDefaults.standard.set(true, forKey: prompted)
        let remove = result == .alertThirdButtonReturn
        guard result == .alertFirstButtonReturn || remove else { return }
        let selected = zip(clients, checks).compactMap { client, check in check.state == .on ? client.0 : nil }
        guard !selected.isEmpty else {
            alert("No agents selected", "Choose Set Up Agent Queue in the menu to try again.")
            return
        }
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
            var detail = output + "\nRestart the selected agents to reload their configuration."
            if !remove && selected.contains("Codex") {
                detail += " In Codex, open /hooks to review and trust the two NotchBot hooks."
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
