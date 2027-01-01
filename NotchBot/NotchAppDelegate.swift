import SwiftUI
import ServiceManagement

/// App delegate that wires the agent store to the notch window and menu bar icon.
@MainActor class NotchAppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    var notchWindow: NotchWindow?
    var statusItem: NSStatusItem?
    let store = AgentStore()
    private(set) lazy var resources = ResourceStore(agents: store)
    private lazy var dashboard = DashboardWindow(agents: store, resources: resources) { [weak self] in
        self?.popSettingsMenu(at: NSEvent.mouseLocation)
    }
    private let updater = AppUpdater()

    func applicationDidFinishLaunching(_ notification: Notification) {
        if CommandLine.arguments.contains("--dump") { dumpAndExit() }

        setupMenuBar()
        NotificationCenter.default.addObserver(self, selector: #selector(showResourcesFromNotification(_:)),
            name: .init("NotchBotShowResources"), object: nil)
        notchWindow = NotchWindow(store: store, resources: resources)
        notchWindow?.onDashboard = { [weak self] tab, job in self?.dashboard.show(tab, job: job) }
        notchWindow?.onOpenSettings = { [weak self] point in
            self?.popSettingsMenu(at: point)
        }
        if CommandLine.arguments.contains("--resource-preview") {
            notchWindow?.open(.resources, preview: true)
            #if DEBUG
            let args = CommandLine.arguments
            if let index = args.firstIndex(of: "--resource-preview-png"), args.count > index + 1 {
                let path = args[index + 1]
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                    self?.notchWindow?.writePreviewPNG(to: path)
                }
            }
            #endif
            return
        }
        store.start()
        if CommandLine.arguments.contains("--dashboard") { showDashboard() }
        DispatchQueue.main.async {
            QueueSetup.offerOnce()
            self.updater.start()
        }

        // Preview helpers: `open NotchBot.app --args --show` / `--peek`
        let args = CommandLine.arguments
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
            guard let self else { return }
            if args.contains("--show") { self.notchWindow?.expand() }
            if args.contains("--peek"), let s = self.store.sessions.first {
                var done = s
                done.lastTurnDuration = 252
                self.notchWindow?.peek(PeekEvent(kind: .finished, session: done))
            }
        }
    }

    /// `NotchBot --dump` prints what the monitors see, for debugging detection.
    private func dumpAndExit() {
        HookInstaller.prepare()
        let monitors: [AgentMonitor] = [ClaudeMonitor(), CodexMonitor(), GrokBuildMonitor()]
        let now = Date()
        for s in monitors.flatMap({ $0.poll(now: now) }).sorted(by: { $0.lastActivity > $1.lastActivity }) {
            let since = s.workingSince.map { Fmt.duration(now.timeIntervalSince($0)) } ?? "-"
            print("[\(s.harness.displayName)] \(s.state.label.padding(toLength: 9, withPad: " ", startingAt: 0)) \(since.padding(toLength: 7, withPad: " ", startingAt: 0)) \(s.project) — \(s.title.clipped(50)) | \(s.activity ?? "") \(s.helpers > 0 ? "(+\(s.helpers) helpers)" : "")")
        }
        print("Grok Build hooks installed: \(HookInstaller.isGrokBuildInstalled) (all events: \(HookInstaller.grokBuildHasAllEvents))")
        print("claude hook installed: \(HookInstaller.isClaudeInstalled)")
        for plan in PlanUsageMonitor().poll(now: now) {
            let windows = plan.windows.map { "\($0.label) \(Int($0.percent.rounded()))%" }.joined(separator: ", ")
            let note = plan.note.map { " (\($0))" } ?? ""
            print("plan \(plan.harness.displayName): \(windows)\(note)")
        }
        exit(0)
    }

    // MARK: - Menu Bar

    func setupMenuBar() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        guard let button = statusItem?.button else { return }
        button.image = NSImage(systemSymbolName: "sparkle", accessibilityDescription: "NotchBot")
        button.image?.size = NSSize(width: 14, height: 14)
        button.image?.isTemplate = true

        let menu = NSMenu()
        menu.delegate = self
        statusItem?.menu = menu
    }

    /// Rebuilt every time it opens so toggles and session counts are current.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        let summary: String
        if !store.waiting.isEmpty { summary = "\(store.waiting.count) waiting on you" }
        else if !store.failed.isEmpty { summary = "\(store.failed.count) failed" }
        else if !store.working.isEmpty { summary = "\(store.working.count) working" }
        else { summary = "All quiet" }
        menu.addItem(NSMenuItem(title: "NotchBot — \(summary)", action: nil, keyEquivalent: ""))
        if store.completedToday > 0 {
            menu.addItem(NSMenuItem(title: "✓ \(store.completedToday) finished today", action: nil, keyEquivalent: ""))
        }
        for plan in store.plans {
            let windows = plan.windows.map { "\($0.label) \(Int($0.percent.rounded()))%" }.joined(separator: " · ")
            let note = plan.note.map { " · \($0)" } ?? ""
            menu.addItem(NSMenuItem(title: "\(plan.harness.displayName)  \(windows)\(note)", action: nil, keyEquivalent: ""))
        }
        menu.addItem(.separator())

        menu.addItem(item("Show Dashboard", #selector(showDashboard), key: "d"))
        menu.addItem(item("Show Activity in Notch", #selector(showAgents), key: "a"))
        menu.addItem(item("Show Queue in Notch", #selector(showResources), key: "r"))
        menu.addItem(item("Show Plan Usage", #selector(showUsage)))
        menu.addItem(item("Set Up Agent Queue…", #selector(setUpAgentQueue)))
        menu.addItem(.separator())

        if store.grokBuildConnected {
            menu.addItem(item("Disconnect Grok Build Hooks", #selector(disconnectGrokBuild)))
        } else {
            menu.addItem(item("Connect Grok Build…", #selector(connectGrokBuild)))
        }
        if store.claudeConnected {
            menu.addItem(item("Disconnect Claude Approvals", #selector(disconnectClaude)))
        } else {
            menu.addItem(item("Show Claude Approvals…", #selector(connectClaude)))
        }
        menu.addItem(.separator())

        menu.addItem(item("Sounds", #selector(toggleSounds), state: store.soundsOn))
        menu.addItem(item("Pop Open When Agents Finish", #selector(togglePeek), state: store.peekOnFinish))
        menu.addItem(item("Launch at Login", #selector(toggleLogin), state: SMAppService.mainApp.status == .enabled))
        menu.addItem(.separator())
        if updater.supported {
            let subtitle = [updater.version, updater.status].compactMap { $0 }.joined(separator: " · ")
            menu.addItem(NSMenuItem(title: "NotchBot " + subtitle, action: nil, keyEquivalent: ""))
            menu.addItem(item("Automatic Updates", #selector(toggleUpdates), state: updater.automatic))
            menu.addItem(item("Check and Install Updates", #selector(checkUpdates)))
            menu.addItem(.separator())
        }
        menu.addItem(item("Quit NotchBot", #selector(quitApp), key: "q"))
    }

    private func item(_ title: String, _ action: Selector, key: String = "", state: Bool? = nil) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
        i.target = self
        if let state { i.state = state ? .on : .off }
        return i
    }

    /// Same menu as the status item, anchored at the pointer. The notch panel
    /// sits above the menu bar and can cover its own icon, so the tray gear
    /// and a right-click on the notch open it from here instead.
    private func popSettingsMenu(at screenPoint: NSPoint) {
        let menu = NSMenu()
        menu.delegate = self
        notchWindow?.popUp(menu, at: screenPoint)
    }

    @objc private func showResourcesFromNotification(_ notification: Notification) { showResources() }

    @objc func setUpAgentQueue() { DispatchQueue.main.async { QueueSetup.show() } }
    @objc func showDashboard() { dashboard.show(.activity) }
    @objc func showUsage() { dashboard.show(.usage) }
    @objc func showResources() { notchWindow?.open(.resources) }
    @objc func showAgents() { notchWindow?.open(.agents) }
    @objc func toggleSounds() { store.soundsOn.toggle() }
    @objc func togglePeek() { store.peekOnFinish.toggle() }
    @objc func disconnectGrokBuild() { store.disconnectGrokBuild() }

    @objc func connectGrokBuild() { store.connectGrokBuild() }
    @objc func connectClaude() { store.connectClaude() }
    @objc func disconnectClaude() { store.disconnectClaude() }

    @objc func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    @objc func toggleUpdates() {
        updater.automatic.toggle()
        if updater.automatic { updater.check(manual: true) }
    }
    @objc func checkUpdates() { updater.check(manual: true) }

    @objc func quitApp() {
        NSApplication.shared.terminate(nil)
    }

    // MARK: - Clean Quit

    func applicationWillTerminate(_ notification: Notification) {
        store.stop()
        notchWindow?.destroy()
        notchWindow = nil
        if let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
        }
    }
}
