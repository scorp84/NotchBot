import XCTest
@testable import NotchBot

final class ClaudeMonitorTests: XCTestCase {
    func testCodexBarProbeIsNotAnAgentSession() {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let probe = home + "/Library/Application Support/CodexBar/ClaudeProbe"
        XCTAssertTrue(ClaudeMonitor.isUsageProbe(cwd: probe))
        XCTAssertTrue(ClaudeMonitor.isUsageProbe(cwd: probe + "/"))
        XCTAssertFalse(ClaudeMonitor.isUsageProbe(cwd: home + "/DEV/ClaudeProbe"))
        XCTAssertFalse(ClaudeMonitor.isUsageProbe(cwd: probe + "Demo"))
        XCTAssertFalse(ClaudeMonitor.isUsageProbe(cwd: nil))
    }
}
