import AppKit
import ResourceCore
import SwiftUI

/// The process that owns the work can be in the background. Never infer its
/// identity from the frontmost app, a job title or a running app's display name.
@MainActor
enum ApplicationIcons {
    private static let icons: NSCache<NSURL, NSImage> = {
        let cache = NSCache<NSURL, NSImage>()
        cache.countLimit = 96
        return cache
    }()

    static func icon(process: ProcessUsage?, bundleID: String?) -> NSImage? {
        if let url = process?.applicationURL { return icon(at: url) }
        if let process, let app = NSRunningApplication(processIdentifier: process.pid),
           let url = app.bundleURL, app.executableURL?.lastPathComponent == process.name {
            return icon(at: url)
        }
        guard let bundleID, !bundleID.isEmpty,
              let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        return icon(at: url)
    }

    private static func icon(at url: URL) -> NSImage? {
        if let hit = icons.object(forKey: url as NSURL) { return hit }
        guard url.isFileURL, url.pathExtension.lowercased() == "app",
              FileManager.default.fileExists(atPath: url.path) else { return nil }
        let icon = NSWorkspace.shared.icon(forFile: url.path)
        icons.setObject(icon, forKey: url as NSURL)
        return icon
    }
}

struct ApplicationIcon<Fallback: View>: View {
    var process: ProcessUsage? = nil
    let bundleID: String?
    let size: CGFloat
    @ViewBuilder let fallback: () -> Fallback
    @State private var icon: NSImage?

    private struct Key: Hashable {
        let pid: Int32?
        let name: String?
        let url: URL?
        let bundleID: String?
    }

    var body: some View {
        Group {
            if let icon {
                Image(nsImage: icon)
                    .renderingMode(.original)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
            } else {
                fallback()
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
        .task(id: Key(pid: process?.pid, name: process?.name, url: process?.applicationURL, bundleID: bundleID)) {
            icon = ApplicationIcons.icon(process: process, bundleID: bundleID)
        }
    }
}
