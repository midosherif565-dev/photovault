import XCTest
import CryptoKit
@testable import VaultCore

final class ActivityAndCancelTests: XCTestCase {

    func testTheLogRecordsOnlyWhatHappened() throws {
        let directory = try Fixture.makeTemporaryDirectory()
        let log = ActivityLog(fileURL: directory.appendingPathComponent(ActivityLog.fileName))
        log.record(.importRun, count: 4)
        log.record(.export, count: 4)
        let entries = log.entries()
        XCTAssertEqual(entries.count, 2)
        XCTAssertEqual(entries.first?.kind, .export, "newest first")
        let raw = try String(contentsOf: directory.appendingPathComponent(ActivityLog.fileName), encoding: .utf8)
        XCTAssertFalse(raw.lowercased().contains("jpg"), "no file names, no photo data")
        log.clear()
        XCTAssertTrue(log.entries().isEmpty)
    }

    func testACancelledExportLeavesNothingBehind() throws {
        let root = try Fixture.makeTemporaryDirectory().appendingPathComponent("vault", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let paths = VaultPaths(root: root)
        try paths.prepare()
        let key = SymmetricKey(size: .bits256)
        let index = try VaultIndex(fileURL: paths.indexFile, key: key)
        let store = try VaultStore(paths: paths, index: index, key: key)
        defer { store.close() }
        for i in 0..<3 {
            _ = try store.importMedia(Data(repeating: UInt8(i), count: 2_048),
                                      kind: .photo, originalFilename: "p\(i).jpg", capturedAt: Date())
        }
        let url = try Fixture.makeTemporaryDirectory().appendingPathComponent("cancelled.pvault")
        var seen = 0
        XCTAssertThrowsError(try VaultArchive.export(store: store,
                                                     password: "pw-123456",
                                                     to: url,
                                                     iterations: 1_000,
                                                     shouldCancel: { seen += 1; return seen > 1 })) { _ in }
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path),
                       "a cancelled export must not leave a file that looks like a backup")
    }
}
