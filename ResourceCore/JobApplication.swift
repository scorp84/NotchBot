import Foundation
import Darwin

/// Resolve an executable to the app that ships it, including tools in Contents/Developer,
/// plug-ins, XPC services and embedded helper apps. No command arguments are inspected.
public enum JobApplication {
    public static func enclosingApp(of executable: URL) -> URL? {
        guard executable.isFileURL, executable.path.lowercased().contains(".app/") else { return nil }
        var dir = executable.deletingLastPathComponent()
        var candidate: URL?
        while dir.path.count > 1 {
            if dir.pathExtension.lowercased() == "app" {
                if let inner = candidate, !inner.path.hasPrefix(dir.appendingPathComponent("Contents").path + "/") {
                    break
                }
                candidate = dir
            }
            dir.deleteLastPathComponent()
        }
        return candidate
    }

    /// The queue may outlive the process. Persist only the bundle identifier, never
    /// the program path, its arguments or the contents of PATH.
    public static func bundleIdentifier(forExecutable command: String) -> String? {
        guard !command.isEmpty else { return nil }
        let executable: URL
        if command.contains("/") {
            executable = URL(fileURLWithPath: command)
        } else {
            let path = ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin"
            guard let match = path.split(separator: ":", omittingEmptySubsequences: false)
                .lazy.map({ URL(fileURLWithPath: $0.isEmpty ? "." : String($0)).appendingPathComponent(command) })
                .first(where: { FileManager.default.isExecutableFile(atPath: $0.path) }) else { return nil }
            executable = match
        }
        guard let app = enclosingApp(of: executable.resolvingSymlinksInPath()) else { return nil }
        return Bundle(url: app)?.bundleIdentifier
    }

    static func url(forPID pid: Int32) -> URL? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let count = buffer.withUnsafeMutableBytes { proc_pidpath(pid, $0.baseAddress, UInt32($0.count)) }
        guard count > 0 else { return nil }
        let path = String(cString: buffer)
        guard path.hasPrefix("/") else { return nil }
        return enclosingApp(of: URL(fileURLWithPath: path))
    }
}
