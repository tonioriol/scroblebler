import XCTest
@testable import Scroblebler

final class LogFileTests: XCTestCase {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    override func tearDown() {
        try? FileManager.default.removeItem(at: folder)
    }

    private func text(_ log: LogFile) -> String {
        String(decoding: log.contents(), as: UTF8.self)
    }

    func testSecretsAreNeverWritten() {
        let log = LogFile(folder: folder)
        log.hide("")
        log.hide("session-key")
        log.append("ERROR request failed: https://last.fm/?sk=session-key&artist=Cher")

        XCTAssertFalse(text(log).contains("session-key"))
        XCTAssertTrue(text(log).contains("sk=[hidden]&artist=Cher"))
    }

    func testAFullFileKeepsThePreviousOneAndNoMore() {
        let log = LogFile(folder: folder, maxSize: 100)
        // Each line takes more than half a file, so every one starts a new file.
        for name in ["first", "second", "third"] {
            log.append(name + String(repeating: ".", count: 40))
        }

        let lines = text(log).split(separator: "\n")
        XCTAssertEqual(lines.count, 2)
        XCTAssertTrue(lines[0].contains("second"))
        XCTAssertTrue(lines[1].contains("third"))
    }

    func testTwoCopiesOfTheAppKeepEachOthersLines() {
        let one = LogFile(folder: folder)
        let other = LogFile(folder: folder)
        for _ in 1...10 {
            one.append("one")
            other.append("other")
        }

        XCTAssertEqual(text(one).split(separator: "\n").count, 20)
    }

    func testTheLogStartsAgainAfterItsFolderIsDeleted() throws {
        let log = LogFile(folder: folder)
        log.append("before")
        try FileManager.default.removeItem(at: folder)
        log.append("after")

        XCTAssertTrue(text(log).contains("after"))
    }

    func testTheLogContinuesAfterARelaunch() {
        LogFile(folder: folder).append("before")
        let relaunched = LogFile(folder: folder)
        relaunched.append("after")

        XCTAssertEqual(text(relaunched).split(separator: "\n").count, 2)
    }
}
