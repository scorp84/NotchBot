import SwiftUI

struct QueueSetupView: View {
    let agents: [Harness]
    let detected: Set<Harness>
    let installed: Set<Harness>
    let cancel: () -> Void
    let apply: ([Harness], Bool) -> Void
    @State private var selected: Set<Harness>
    @State private var details = false

    init(agents: [Harness], detected: Set<Harness>, installed: Set<Harness>,
         cancel: @escaping () -> Void, apply: @escaping ([Harness], Bool) -> Void) {
        self.agents = agents
        self.detected = detected
        self.installed = installed
        self.cancel = cancel
        self.apply = apply
        _selected = State(initialValue: detected.union(installed))
    }

    private var selection: [Harness] { agents.filter(selected.contains) }
    private var removable: [Harness] { selection.filter(installed.contains) }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(alignment: .center, spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable().frame(width: 64, height: 64)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Resource Queue").font(.system(size: 22, weight: .semibold))
                    Text("Choose which agents share your Mac for builds, device tests and renders.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            VStack(spacing: 0) {
                ForEach(agents) { agent in
                    if agent != agents.first { Divider().padding(.leading, 56) }
                    row(agent)
                }
            }
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 13))
            .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(.quaternary))
            HStack(spacing: 6) {
                Image(systemName: "checkmark.shield").foregroundStyle(.secondary)
                Text("Settings are backed up before changes.").foregroundStyle(.secondary)
                Button("Details") { details.toggle() }
                    .buttonStyle(.link)
                    .popover(isPresented: $details) {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("What gets installed").font(.headline)
                            Text("A shared local helper, plus hooks, instructions, a skill and an MCP entry for each selected agent.")
                            Text("Requires Python 3.9 or later from Xcode or Command Line Tools.")
                            Text("Backups are stored in ~/.notchbot/backups/.").foregroundStyle(.secondary)
                        }
                        .frame(width: 272, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(18)
                    }
            }
            .font(.callout)
            HStack(spacing: 10) {
                if !removable.isEmpty {
                    Menu {
                        Button("Disconnect Selected…", role: .destructive) { apply(removable, true) }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("Manage queue connections")
                    .accessibilityLabel("Manage queue connections")
                }
                Spacer()
                Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
                Button(installed.isSuperset(of: selected) && !selected.isEmpty ? "Apply Queue Settings" : "Connect Agents") {
                    apply(selection, false)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(selected.isEmpty)
            }
            .controlSize(.large)
        }
        .padding(.horizontal, 26)
        .padding(.top, 10)
        .padding(.bottom, 24)
        .frame(width: 468)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func row(_ agent: Harness) -> some View {
        let name = agent == .claude ? "Claude Code" : agent.displayName
        let checked = Binding<Bool>(
            get: { selected.contains(agent) },
            set: { enabled in
                if enabled { selected.insert(agent) } else { selected.remove(agent) }
            })
        return HStack(spacing: 12) {
            HStack(spacing: 12) {
                HarnessIcon(harness: agent, size: 23)
                    .frame(width: 32, height: 32)
                    .background(Color(white: 0.1), in: RoundedRectangle(cornerRadius: 8))
                    .accessibilityHidden(true)
                Text(name).font(.body.weight(.medium))
                Spacer()
                Text(installed.contains(agent) ? "Hooks installed" : detected.contains(agent) ? "Detected" : "Not detected")
                    .font(.callout).foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
            .onTapGesture { checked.wrappedValue.toggle() }
            Toggle(name, isOn: checked).labelsHidden().toggleStyle(.checkbox)
        }
        .padding(.horizontal, 14)
        .frame(height: 54)
    }
}
