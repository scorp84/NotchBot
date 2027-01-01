import Foundation
import XCTest
@testable import ResourceCore

final class JobApplicationTests: XCTestCase {
    func testAppRootsAndNestedHelpersAreGeneric() {
        let root = "/Volumes/Tools/My Editor.app"
        for path in ["Contents/MacOS/Editor", "Contents/Developer/usr/bin/build",
                     "Contents/Frameworks/Renderer Helper.app/Contents/MacOS/Renderer"] {
            XCTAssertEqual(JobApplication.enclosingApp(of: URL(fileURLWithPath: root + "/" + path))?.path, root)
        }
        XCTAssertNil(JobApplication.enclosingApp(of: URL(fileURLWithPath: "/usr/bin/python3")))
        XCTAssertNil(JobApplication.enclosingApp(of: URL(fileURLWithPath: "/tmp/Not.appdata/run")))
    }

    func testExecutableAndSymlinkResolveWithoutStoringArguments() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let contents = root.appendingPathComponent("Example.app/Contents")
        let executable = contents.appendingPathComponent("MacOS/Example")
        try FileManager.default.createDirectory(at: executable.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        let info = ["CFBundleIdentifier": "dev.test.example", "CFBundlePackageType": "APPL",
                    "CFBundleExecutable": "Example"]
        let data = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try data.write(to: contents.appendingPathComponent("Info.plist"))
        try Data().write(to: executable)
        let alias = root.appendingPathComponent("linked-tool")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: executable)
        XCTAssertEqual(JobApplication.bundleIdentifier(forExecutable: alias.path), "dev.test.example")
        XCTAssertNil(JobApplication.bundleIdentifier(forExecutable: "/bin/sh"))
    }

    func testWorkerFromAppTakesPrecedenceOverShell() {
        let shell = ProcessUsage(pid: 12, parentPID: 1, name: "sh", cpu: nil, memoryBytes: 512, gpu: nil)
        let app = ProcessUsage(pid: 13, parentPID: 12, name: "Worker", cpu: nil, memoryBytes: 128,
                               gpu: nil, applicationURL: URL(fileURLWithPath: "/Applications/Example.app"))
        XCTAssertEqual(JobUsage(cpu: nil, memoryBytes: nil, gpu: nil, processes: [shell, app]).mainProcess, app)
    }
}
