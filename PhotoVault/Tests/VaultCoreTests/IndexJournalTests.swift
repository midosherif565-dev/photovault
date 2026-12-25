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

    /// A closed index must not reopen its handle: that is how a stale offset
    /// gets written over lines another index already owns.
    func testAppendingAfterCloseIsRefused() throws {
        let index = try VaultIndex(fileURL: indexURL)
        try index.add(makeItem(1))
        index.close()
        XCTAssertThrowsError(try index.add(makeItem(2))) { error in
            XCTAssertEqual(error as? VaultIndex.IndexError, .closed)
        }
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

    func testACorruptLineInTheMiddleIsReportedWithItsNumber() throws {
        // A line that will not decode is only tolerated as the very last line,
        // where a half written append leaves a torn tail. Anywhere else the
        // file is damaged and the caller has to know.
        try Data("{\"op\":\"header\",\"v\":2}\nnot json\n{\"op\":\"header\",\"v\":2}\n".utf8).write(to: indexURL)
        assertThrows(try VaultIndex(fileURL: indexURL)) { error in
            XCTAssertEqual(error as? VaultIndex.IndexError, .corruptLine(2))
        }
    }

    func testATornLastLineIsDroppedAndEverythingBeforeItIsKept() throws {
        let index = try VaultIndex(fileURL: indexURL)
        for position in 0..<600 {
            try index.add(makeItem(position))
        }
        let good = index.count
        // Cut the file in the middle of the last append, which is what a kill
        // during an import leaves behind.
        var data = try Data(contentsOf: indexURL)
        let torn = Data("{\"op\":\"add\",\"id\":\"AAAAAAAA-".utf8)
        data.append(torn)
        try data.write(to: indexURL)

        let reopened = try VaultIndex(fileURL: indexURL)
        XCTAssertEqual(reopened.count, good)
        XCTAssertFalse(reopened.recoveredFromBackup, "a torn tail is not a reason to fall back")
        XCTAssertEqual(reopened.droppedLines, 1)
    }

    func testWithAKeyTheJournalKeepsNoFilenamesInTheClear() throws {
        let key = SymmetricKey(size: .bits256)
        let index = try VaultIndex(fileURL: indexURL, key: key)
        try index.add(makeItem(7))
        try index.compact()

        let raw = try Data(contentsOf: indexURL)
        let text = String(decoding: raw, as: UTF8.self)
        XCTAssertFalse(text.contains("IMG_7.png"), "the filename must not be readable on disk")
        XCTAssertFalse(text.contains("0.bin"), "the media filename must not be readable on disk")

        let reopened = try VaultIndex(fileURL: indexURL, key: key)
        XCTAssertEqual(reopened.count, 1)
        XCTAssertEqual(reopened.allItems.first?.originalFilename, "IMG_7.png")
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
        // Exactly the copy taken before the last fold: the first 512 items. A
        // file with one item in it used to pass this test.
        XCTAssertEqual(recovered.count, 512)
        for position in 0..<512 {
            XCTAssertTrue(recovered.allItems.contains { $0.originalFilename == "IMG_\(position).png" },
                          "item \(position) is missing from the recovered index")
        }
        XCTAssertFalse(recovered.allItems.contains { $0.originalFilename == "IMG_512.png" })
    }

    func testARecoveryNeverOverwritesTheGoodCopyWithTheDamagedOne() throws {
        let index = try VaultIndex(fileURL: indexURL)
        for position in 0..<700 {
            try index.add(makeItem(position))
        }
        let backupURL = URL(fileURLWithPath: indexURL.path + ".bak")
        let backupBytes = try Data(contentsOf: backupURL)
        try Data("wrecked".utf8).write(to: indexURL)

        let recovered = try VaultIndex(fileURL: indexURL)
        XCTAssertTrue(recovered.recoveredFromBackup)
        XCTAssertEqual(try Data(contentsOf: backupURL), backupBytes,
                       "the good copy must survive the recovery")
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        XCTAssertTrue(names.contains { $0.contains("index.json.corrupt-") },
                      "the damaged file is kept, not thrown away")
    }

    func testWithoutABackupACorruptFileIsAnErrorNotAnEmptyVault() throws {
        try Data("wrecked".utf8).write(to: indexURL)
        XCTAssertThrowsError(try VaultIndex(fileURL: indexURL))
    }

    func testAFutureVersionOpensReadOnlyInsteadOfRefusingToOpen() throws {
        try Data("{\"op\":\"header\",\"v\":99}\n".utf8).write(to: indexURL)
        let index = try VaultIndex(fileURL: indexURL)
        XCTAssertTrue(index.isReadOnly)
        assertThrows(try index.add(makeItem(1))) { error in
            XCTAssertEqual(error as? VaultIndex.IndexError, .readOnly)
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
