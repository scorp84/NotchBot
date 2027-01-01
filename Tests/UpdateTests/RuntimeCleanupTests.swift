import XCTest
import ResourceCore
@testable import NotchBot

final class RuntimeCleanupTests: XCTestCase {
    func testQuietWindowResetsOnUseGapsAndDisappearance() throws {
        let identity = try XCTUnwrap(ProcessIdentity.identify(getpid()))
        var monitor = RuntimeMonitor()
        func sample(_ second: Int, _ reason: String? = nil, target: RuntimeResource.Target = .unidentified) -> Bool {
            let item = RuntimeResource(process: identity, name: "AVD", target: target, bytes: 42, protection: reason)
            return monitor.update([item], now: Date(timeIntervalSince1970: Double(second)))[0].suggested
        }
        for i in stride(from: 0, to: 600, by: 30) { XCTAssertFalse(sample(i)) }
        XCTAssertTrue(sample(600))
        XCTAssertFalse(sample(630, "Android client attached"))
        XCTAssertFalse(sample(660))
        XCTAssertFalse(sample(1330))
        for i in stride(from: 1360, through: 1930, by: 30) { _ = sample(i) }
        XCTAssertTrue(sample(1960))
        _ = monitor.update([], now: Date(timeIntervalSince1970: 1970))
        XCTAssertFalse(sample(1980))
        for i in stride(from: 2010, through: 2610, by: 30) { XCTAssertFalse(sample(i, target: .service)) }
    }

    func testAndroidTargetRequiresAVDAndValidConsolePort() {
        let target = RuntimeResource.Target.emulator(port: 5554, avd: "Demo")
        XCTAssertEqual(RuntimeCleanup.androidTarget("qemu -avd Demo -port 5554"), target)
        XCTAssertEqual(RuntimeCleanup.androidTarget("qemu -ports 5554,5555 -avd Demo"), target)
        for args in ["-avd Demo", "-port 5554", "-avd Demo -port 5555", "-avd Demo -port 20"] {
            XCTAssertEqual(RuntimeCleanup.androidTarget(args), .unidentified)
        }
    }

    func testOnlyVerifiedQuietDeviceCanReachShutdown() throws {
        let identity = try XCTUnwrap(ProcessIdentity.identify(getpid()))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        for target in [RuntimeResource.Target.service, .unidentified, .simulator(UUID())] {
            let row = RuntimeResource(process: identity, name: "test", target: target,
                                      bytes: nil, protection: nil, quietSeconds: 700)
            XCTAssertThrowsError(try RuntimeCleanup().shutdown(row, queue: ResourceQueue(directory: dir)))
        }
    }
}

extension RuntimeCleanupTests {
    func testInputAgeMustBeKnownAndQuiet() {
        let power = "  lastUserActivityTime=49896858 (10642306 ms ago)"
        XCTAssertTrue(RuntimeCleanup.noRecentInput(power))
        XCTAssertFalse(RuntimeCleanup.noRecentInput(power + "\nlastUserActivityTimeNoChangeLights=23 (100 ms ago)"))
        XCTAssertFalse(RuntimeCleanup.noRecentInput("unknown"))
        XCTAssertFalse(RuntimeCleanup.noRecentInput("lastUserActivityTime=23 (599999 ms ago)"))
    }
}

extension RuntimeCleanupTests {
    func testBootedSimulatorsAreAccountedForAndProtectedDuringTests() throws {
        let owner = try XCTUnwrap(ProcessIdentity.identify(getpid()))
        var job = ResourceJob(title: "UI test", agent: "Test", project: "Demo", kind: .simulator, owner: owner)
        job.state = .running
        var state = QueueState()
        state.jobs = [job]
        // Read-only integration. Do not boot or stop a device for this test.
        let rows = try RuntimeCleanup().scan(state)
        let simulators = rows.filter { $0.target.deviceClass == .simulator }
        if simulators.isEmpty { throw XCTSkip("No booted local simulator available") }
        for item in simulators {
            XCTAssertGreaterThan(item.bytes ?? 0, 0)
            XCTAssertNotNil(item.protection)
            XCTAssertFalse(item.suggested)
        }
    }
}
