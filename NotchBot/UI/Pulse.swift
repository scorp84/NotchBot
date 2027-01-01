import SwiftUI
import ResourceCore

enum Pulse {
    static let coral = Color(red: 1, green: 0.45, blue: 0.42)
    static let mint = Color(red: 0.41, green: 0.86, blue: 0.70)
    static let gold = Color(red: 1, green: 0.79, blue: 0.46)
}

struct QueuePolicyLabel: View {
    @ObservedObject var resources: ResourceStore

    var body: some View {
        let paused = resources.snapshot?.queue.paused
        Menu {
            if let paused {
                Button(paused ? "Resume queue" : "Pause new starts") {
                    resources.perform { try $0.setPaused(!paused) }
                }
                .disabled(resources.updating)
            }
            Button("Set Up Agent Queue…") { QueueSetup.show() }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: paused == true ? "pause.circle" : "checkmark.shield")
                    .foregroundStyle(paused == true ? Pulse.gold : paused == nil ? .gray : Pulse.mint)
                Text(paused == true ? "New starts paused" : paused == nil ? "Queue" : "Automatic")
                Image(systemName: "chevron.down").font(.system(size: 10)).foregroundStyle(.secondary)
            }
            .font(.system(size: 13, weight: .medium))
            .fixedSize()
        }
        .menuIndicator(.hidden)
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Manage new job starts. Active jobs continue.")
    }
}

struct QueueUndoLabel: View {
    @ObservedObject var resources: ResourceStore

    var body: some View {
        if let message = resources.undoLabel {
            HStack(spacing: 9) {
                Image(systemName: "checkmark")
                Text(message).lineLimit(1).truncationMode(.middle)
                Button("Undo") { resources.undoMove() }
                    .foregroundStyle(.white)
                    .disabled(!resources.canUndoMove)
                    .keyboardShortcut("z")
                    .fixedSize()
            }
            .foregroundStyle(Pulse.mint)
            .font(.system(size: 12, weight: .medium))
        }
    }
}
