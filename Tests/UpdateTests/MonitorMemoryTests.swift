import XCTest
@testable import NotchBot

final class MonitorMemoryTests: XCTestCase {
    private func scan(_ text: String, limit: Int) throws -> [String] {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        try Data(text.utf8).write(to: path)
        return FileUtil.reverseLines(path, bytes: UInt64(limit)).map { String(decoding: $0, as: UTF8.self) }
    }

    func testBoundedTailSkipsPartialFirstRowAndKeepsLastRow() throws {
        XCTAssertEqual(try scan("old\nnew\n", limit: 4), ["new"])
        XCTAssertEqual(try scan("old\nnew", limit: 5), ["new"])
        XCTAssertEqual(try scan("old\nnew", limit: 6), ["new"])
        XCTAssertEqual(try scan("old\nnew\n\n", limit: 40), ["new", "old"])
        XCTAssertEqual(try scan("old", limit: 2), [])
        XCTAssertEqual(try scan("", limit: 100), [])
    }

    func testMultibyteTextAndLongRecordsAcrossChunks() throws {
        let big = String(repeating: "🏜️", count: 15_000)
        let text = "first\n" + big + "\nlast\n"
        XCTAssertEqual(try scan(text, limit: text.utf8.count), ["last", big, "first"])
        XCTAssertEqual(try scan(text, limit: 32_768), ["last"])
        XCTAssertEqual(try scan(text, limit: text.utf8.count - 6), ["last", big])
    }
}
