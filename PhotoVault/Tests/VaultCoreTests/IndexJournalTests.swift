import XCTest
import CryptoKit
@testable import VaultCore

/// The journal index: one line per change, a dictionary for lookups, a fold
/// every 512 changes, and a backup that survives a corrupt file.
final class IndexJournalTests: XCTestCase {

    private var directory: URL!

    override func setUpWithError() throws {
        directory = try Fixture.makeTemporaryDirectory()
    }

    override func tearDownWithError() throws {
        if let directory = directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private var indexURL: URL {
        directory.appendingPathComponent("index.json")
    }

    private func makeItem(_ index: Int) -> VaultItem {
        VaultItem(kind: .photo,
                  capturedAt: Date(timeIntervalSince1970: 1_700_000_000 + Double(index)),
                  importedAt: Date(timeIntervalSince1970: 1_700_000_000),
                  originalFilename: "IMG_\(index).png",
                  byteSize: 1_000,
                  mediaFilename: "\(index).bin")
    }

    func testAnAddCostsOneLineNotTheWholeFile() throws {
        let index = try VaultIndex(fileURL: indexURL)
        for position in 0..<200 {
            try index.add(makeItem(position))
        }
        XCTAssertEqual(index.count, 200)
        XCTAssertLessThan(index.totalBytesWritten, 200 * 500,
                          "an add should cost one line, not a rewrite")
    }

    func testTheJournalIsFoldedEveryFiveHundredChanges() throws {
        let index = try VaultIndex(fileURL: indexURL)
        for position in 0..<1_100 {
            try index.add(makeItem(position))
        }
        XCTAssertGreaterThanOrEqual(index.compactionCount, 2)
        XCTAssertLessThanOrEqual(index.compactionCount, 3,
                                 "compaction should happen on the threshold, not on every write")
    }

    func testLookupsAndRemovalsAreReflectedAfterAReopen() throws {
        let index = try VaultIndex(fileURL: indexURL)
        let first = makeItem(1)
        let second = makeItem(2)
        try index.add(first)
        try index.add(second)
        var updated = first
        updated.isFavorite = true
        try index.update(updated)
        try index.remove(id: second.id)

        let reopened = try VaultIndex(fileURL: indexURL)
        XCTAssertEqual(reopened.count, 1)
        XCTAssertEqual(reopened.item(withID: first.id)?.isFavorite, true)
        XCTAssertNil(reopened.item(withID: second.id))
    }

    func testACorruptLineIsReportedWithItsNumber() throws {
        try Data("{\"op\":\"header\",\"v\":1}\nnot json\n".utf8).write(to: indexURL)
        assertThrows(try VaultIndex(fileURL: indexURL)) { error in
            XCTAssertEqual(error as? VaultIndex.IndexError, .corruptLine(2))
        }
    }

    func testACorruptFileFallsBackToTheCopyTakenBeforeCompaction() throws {
        let index = try VaultIndex(fileURL: indexURL)
        for position in 0..<700 {
            try index.add(makeItem(position))
        }
        // Compaction leaves a .bak behind, so damage the main file only.
        XCTAssertTrue(FileManager.default.fileExists(atPath: indexURL.path + ".bak"))

        try Data("wrecked".utf8).write(to: indexURL)

        let recovered = try VaultIndex(fileURL: indexURL)
        XCTAssertTrue(recovered.recoveredFromBackup)
        XCTAssertGreaterThan(recovered.count, 0)
    }

    func testWithoutABackupACorruptFileIsAnErrorNotAnEmptyVault() throws {
        try Data("wrecked".utf8).write(to: indexURL)
        XCTAssertThrowsError(try VaultIndex(fileURL: indexURL))
    }

    func testAFutureVersionIsRefused() throws {
        try Data("{\"op\":\"header\",\"v\":99}\n".utf8).write(to: indexURL)
        assertThrows(try VaultIndex(fileURL: indexURL)) { error in
            XCTAssertEqual(error as? VaultIndex.IndexError, .unsupportedVersion(99))
        }
    }

    func testAnOlderArrayFormatStillLoads() throws {
        let items = [makeItem(1), makeItem(2)]
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(items)
        try data.write(to: indexURL)
        let index = try VaultIndex(fileURL: indexURL)
        XCTAssertEqual(index.count, 2)
    }
}
