import AppKit
import SwiftUI

enum DashboardTab: String, CaseIterable {
    case activity = "Activity"
    case queue = "Queue"
    case usage = "Usage"
    case cleanup = "Cleanup"
}

@MainActor
final class DashboardNavigation: ObservableObject {
    @Published var tab: DashboardTab = .activity
    @Published var query = ""
    @Published var searching = false
    @Published var focusedJob: UUID?

    func select(_ tab: DashboardTab, job: UUID? = nil) {
        query = ""
        searching = false
        self.tab = tab
        focusedJob = job
    }
}

/// One ordinary window, created on demand. The notch stays a non-activating panel.
@MainActor
final class DashboardWindow: NSObject, NSWindowDelegate, NSToolbarDelegate {
    private let agents: AgentStore
    private let resources: ResourceStore
    private let navigation = DashboardNavigation()
    private let settings: () -> Void
    private(set) var window: NSWindow?
    private static let tabsID = NSToolbarItem.Identifier("NotchBot.views")
    private static let toolsID = NSToolbarItem.Identifier("NotchBot.tools")

    init(agents: AgentStore, resources: ResourceStore, settings: @escaping () -> Void) {
        self.agents = agents
        self.resources = resources
        self.settings = settings
    }

    func show(_ tab: DashboardTab, job: UUID? = nil) {
        if window?.attachedSheet == nil { navigation.select(tab, job: job) }
        let panel = window ?? makeWindow()
        if panel.isMiniaturized { panel.deminiaturize(nil) }
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        resources.dashboardVisible = true
    }

    private func makeWindow() -> NSWindow {
        let panel = DashboardPanel(contentRect: NSRect(x: 0, y: 0, width: 828, height: 592),
                                   styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                   backing: .buffered, defer: false)
        panel.title = "NotchBot"
        panel.titleVisibility = .hidden
        panel.toolbarStyle = .unified
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.backgroundColor = NSColor(white: 0.105, alpha: 1)
        panel.isReleasedWhenClosed = false
        panel.isRestorable = false
        panel.navigation = navigation
        panel.delegate = self
        let toolbar = NSToolbar(identifier: "NotchBot.Dashboard")
        toolbar.displayMode = .iconOnly
        toolbar.delegate = self
        toolbar.centeredItemIdentifiers = [Self.tabsID]
        panel.toolbar = toolbar
        let content = DashboardView(agents: agents, resources: resources, navigation: navigation)
        let host = NSHostingView(rootView: content)
        host.sizingOptions = []
        panel.contentView = host
        panel.contentMinSize = NSSize(width: 756, height: 400)
        panel.center()
        panel.setFrameAutosaveName("NotchBot.Dashboard")
        window = panel
        return panel
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool { sender.attachedSheet == nil }

    func windowWillClose(_ notification: Notification) {
        resources.dashboardVisible = false
        window = nil
    }

    func windowDidMiniaturize(_ notification: Notification) { resources.dashboardVisible = false }
    func windowDidDeminiaturize(_ notification: Notification) { resources.dashboardVisible = true }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.flexibleSpace, Self.tabsID, Self.toolsID]
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.flexibleSpace, Self.tabsID, .flexibleSpace, Self.toolsID]
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        let item = NSToolbarItem(itemIdentifier: id)
        switch id {
        case Self.tabsID:
            item.label = "Dashboard views"
            item.view = NSHostingView(rootView: DashboardTabs(navigation: navigation, resources: resources))
        case Self.toolsID:
            item.label = "Search and settings"
            item.view = NSHostingView(rootView: DashboardTools(navigation: navigation, settings: settings))
        default: return nil
        }
        if #available(macOS 26, *) { item.isBordered = false }
        return item
    }
}

private final class DashboardPanel: NSWindow {
    weak var navigation: DashboardNavigation?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard attachedSheet == nil else { return super.performKeyEquivalent(with: event) }
        guard event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
              let navigation else { return super.performKeyEquivalent(with: event) }
        switch event.charactersIgnoringModifiers {
        case "1": navigation.select(.activity)
        case "2": navigation.select(.queue)
        case "3": navigation.select(.usage)
        case "4": navigation.select(.cleanup)
        case "f": navigation.searching = true
        case "w": performClose(nil)
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }
}

private struct DashboardTabs: View {
    @ObservedObject var navigation: DashboardNavigation
    @ObservedObject var resources: ResourceStore

    var body: some View {
        HStack(spacing: 3) {
            ForEach(DashboardTab.allCases, id: \.self) { tab in
                let selected = navigation.tab == tab
                Button { navigation.select(tab) } label: {
                    HStack(spacing: 7) {
                        Text(tab.rawValue)
                        if tab == .queue, let queue = resources.snapshot?.queue,
                           !queue.waiting.isEmpty || queue.paused {
                            HStack(spacing: 3) {
                                if queue.paused { Image(systemName: "pause.fill") }
                                Text("\(queue.waiting.count)")
                            }
                            .font(.system(size: 11, weight: .semibold).monospacedDigit())
                            .padding(.horizontal, 5)
                            .frame(height: 17)
                            .foregroundStyle(Pulse.gold)
                            .background(Pulse.gold.opacity(0.1), in: RoundedRectangle(cornerRadius: 5))
                        }
                    }
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white.opacity(selected ? 1 : 0.68))
                    .padding(.horizontal, 14)
                    .frame(height: 29)
                    .background(.white.opacity(selected ? 0.115 : 0), in: RoundedRectangle(cornerRadius: 7))
                    .contentShape(Rectangle())
                }
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .buttonStyle(.plain)
        .padding(3)
        .background(.black.opacity(0.2), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.white.opacity(0.065)))
        .fixedSize()
    }
}

private struct DashboardTools: View {
    @ObservedObject var navigation: DashboardNavigation
    let settings: () -> Void

    var body: some View {
        HStack(spacing: 9) {
            Button {
                navigation.query = ""
                navigation.searching.toggle()
            } label: {
                Image(systemName: "magnifyingglass").frame(width: 28, height: 30)
            }
            .help("Search (⌘F)")
            .accessibilityLabel("Search")
            Button(action: settings) {
                Image(systemName: "slider.horizontal.3").frame(width: 28, height: 30)
            }
            .help("NotchBot settings")
            .accessibilityLabel("Settings")
        }
        .font(.system(size: 15, weight: .medium))
        .foregroundStyle(.white.opacity(0.8))
        .buttonStyle(.plain)
        .fixedSize()
    }
}

struct DashboardView: View {
    @ObservedObject var agents: AgentStore
    @ObservedObject var resources: ResourceStore
    @ObservedObject var navigation: DashboardNavigation
    @StateObject private var cleanup = CleanupModel()
    @FocusState private var searching: Bool

    var body: some View {
        VStack(spacing: 0) {
            if navigation.searching {
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Search \(navigation.tab.rawValue.lowercased())", text: $navigation.query)
                        .textFieldStyle(.plain)
                        .focused($searching)
                        .onAppear { searching = true }
                        .onExitCommand { closeSearch() }
                    Button("Done") { closeSearch() }.buttonStyle(.plain)
                }
                .padding(.horizontal, 28).frame(height: 40)
                Divider()
            }
            Group {
                switch navigation.tab {
                case .activity:
                    ActivityView(store: agents, resources: resources, compact: false,
                                 onHeight: { _ in }, onQueue: { navigation.select(.queue) },
                                 onJob: { navigation.select(.queue, job: $0) }, onCleanup: { navigation.select(.cleanup) }, searchText: navigation.query)
                case .queue:
                    ResourceManagerView(store: resources, compact: false, onHeight: { _ in },
                                        focusedJob: navigation.focusedJob, searchText: navigation.query)
                case .usage:
                    PlanUsageView(store: agents, resources: resources, searchText: navigation.query)
                case .cleanup:
                    CleanupView(model: cleanup, agents: agents, resources: resources, query: navigation.query)
                }
            }
            .padding(.horizontal, 28)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            if navigation.tab != .cleanup { Divider(); footer }
        }
        .background(LinearGradient(colors: [Color(red: 0.153, green: 0.135, blue: 0.146),
                                            Color(red: 0.102, green: 0.102, blue: 0.115)],
                                   startPoint: .topLeading, endPoint: .center))
        .preferredColorScheme(.dark)
    }

    private func closeSearch() {
        navigation.query = ""
        navigation.searching = false
    }

    private var footer: some View {
        HStack(spacing: 12) {
            switch navigation.tab {
            case .activity:
                Image(systemName: "checkmark").foregroundStyle(Pulse.mint)
                Text("\(agents.completedToday) finished today")
                if agents.workedToday > 60 { Text(Fmt.friendly(agents.workedToday)) }
            case .queue:
                if resources.undoLabel != nil {
                    QueueUndoLabel(resources: resources)
                } else {
                    Image(systemName: "checkmark.shield").foregroundStyle(Pulse.mint)
                    Text("Running jobs continue when paused")
                }
            case .cleanup:
                Image(systemName: "lock.shield").foregroundStyle(Pulse.mint)
                Text("Manual removal only")
            case .usage:
                Image(systemName: "shield").foregroundStyle(Pulse.mint)
                Text("Read from local session data")
            }
            Spacer()
            ForEach(Array(DashboardTab.allCases.enumerated()), id: \.offset) { index, tab in
                if navigation.tab != tab {
                    Button { navigation.select(tab) } label: {
                        HStack(spacing: 7) {
                            Text(tab == .queue ? "Manage queue" : tab.rawValue)
                            Text("⌘\(index + 1)")
                                .padding(.horizontal, 5).frame(height: 20)
                                .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 5))
                        }
                        .contentShape(Rectangle())
                    }.buttonStyle(DashboardButton(height: 36, padding: 10))
                }
            }
        }
        .lineLimit(1)
        .buttonStyle(.plain)
        .font(.system(size: 12))
        .foregroundStyle(.white.opacity(0.72))
        .padding(.horizontal, 22)
        .frame(height: 58)
        .background(.white.opacity(0.02))
    }
}
