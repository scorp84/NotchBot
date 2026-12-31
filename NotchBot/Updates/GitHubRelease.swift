import Foundation
import CryptoKit

struct GitHubRelease: Decodable {
    struct Asset: Decodable {
        let name: String
        let size: Int
        let digest: String?
    }

    let tag_name: String
    let draft: Bool
    let prerelease: Bool
    let assets: [Asset]
    var version: String { String(tag_name.dropFirst()) }

    static func latest() async throws -> Self {
        let url = URL(string: "https://api.github.com/repos/scorp84/NotchBot/releases/latest")!
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return try JSONDecoder().decode(Self.self, from: data)
    }

    func newer(than current: String) -> Bool {
        func parts(_ value: String) -> [Int]? {
            let fields = value.split(separator: ".", omittingEmptySubsequences: false)
            guard fields.count == 3 else { return nil }
            let numbers = fields.compactMap { Int($0) }
            guard numbers.count == 3, numbers.allSatisfy({ $0 >= 0 }),
                  numbers.map(String.init).joined(separator: ".") == value else { return nil }
            return numbers
        }
        guard !draft, !prerelease, tag_name.hasPrefix("v"),
              let old = parts(current), let new = parts(version) else { return false }
        return old.lexicographicallyPrecedes(new)
    }

    // Only the expected release filename and GitHub repository are eligible.
    func stage(in folder: URL, current: String) async throws -> URL {
        let name = "NotchBot-\(version).dmg"
        guard newer(than: current), let asset = assets.first(where: { $0.name == name }),
              (1...64 * 1024 * 1024).contains(asset.size), let digest = asset.digest,
              let url = URL(string: "https://github.com/scorp84/NotchBot/releases/download/\(tag_name)/\(name)")
        else { throw URLError(.badServerResponse) }
        let (download, response) = try await URLSession.shared.download(from: url)
        defer { try? FileManager.default.removeItem(at: download) }
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              try download.resourceValues(forKeys: [.fileSizeKey]).fileSize == asset.size else {
            throw URLError(.badServerResponse)
        }
        let hash = SHA256.hash(data: try Data(contentsOf: download, options: .mappedIfSafe))
        guard digest == "sha256:" + hash.map({ String(format: "%02x", $0) }).joined() else {
            throw URLError(.cannotDecodeContentData)
        }

        let image = folder.appendingPathComponent(name)
        try FileManager.default.moveItem(at: download, to: image)
        let signer = #"anchor apple generic and certificate leaf[subject.OU] = "8QFBNKRSD7" and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"#
        try run("/usr/bin/codesign", ["--verify", "--strict", "-R=" + signer, image.path])
        let mount = folder.appendingPathComponent("mount")
        try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: false)
        try run("/usr/bin/hdiutil", ["attach", image.path, "-readonly", "-nobrowse", "-noautoopen", "-mountpoint", mount.path])
        defer { try? run("/usr/bin/hdiutil", ["detach", mount.path]) }
        let app = folder.appendingPathComponent("NotchBot.app")
        try run("/usr/bin/ditto", [mount.appendingPathComponent("NotchBot.app").path, app.path])
        let requirement = signer + #" and identifier "com.florian.notchbot""#
        try run("/usr/bin/codesign", ["--verify", "--deep", "--strict", "-R=" + requirement, app.path])
        try run("/usr/sbin/spctl", ["--assess", "--type", "execute", app.path])
        guard let bundle = Bundle(url: app), bundle.bundleIdentifier == "com.florian.notchbot",
              bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String == version,
              let minimum = bundle.object(forInfoDictionaryKey: "LSMinimumSystemVersion") as? String,
              NSString(string: minimum).compare(Self.osVersion, options: .numeric) != .orderedDescending
        else { throw URLError(.unsupportedURL) }
        return app
    }

    private static var osVersion: String {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        return "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"
    }

    private func run(_ path: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw CocoaError(.fileReadCorruptFile) }
    }
}
