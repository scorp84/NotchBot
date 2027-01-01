import XCTest
@testable import NotchBot

final class LoadLevelTests: XCTestCase {
    func testLoadBandsAndUnavailableSamples() {
        for (value, level) in [(0.0, LoadLevel.easy), (0.499, .easy), (0.50, .elevated),
                               (0.699, .elevated), (0.70, .high), (0.899, .high),
                               (0.90, .maximum), (1, .maximum), (1.2, .maximum)] {
            XCTAssertEqual(LoadLevel.usage(value), level)
        }
        for sample: Double? in [nil, .nan, .infinity, -1] {
            XCTAssertEqual(LoadLevel.usage(sample), .unknown)
        }
    }

    func testMemoryPressureAndThermal() {
        XCTAssertEqual(LoadLevel.health("normal"), .easy)
        XCTAssertEqual(LoadLevel.health("warning"), .elevated)
        XCTAssertEqual(LoadLevel.health("critical"), .maximum)
        XCTAssertEqual(LoadLevel.health("unknown"), .unknown)
        XCTAssertEqual(LoadLevel.health("serious"), .high)
    }
}
