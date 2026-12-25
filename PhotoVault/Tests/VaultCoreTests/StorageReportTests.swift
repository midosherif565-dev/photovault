import XCTest
import CryptoKit
@testable import VaultCore

final class StorageReportTests: XCTestCase {

    private func makeStore() throws -> (VaultPaths, VaultStore) {
        let root = try Fixture.makeTemporaryDirectory().appendingPathComponent("vault", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let paths = VaultPaths(root: root)
        try paths.prepare()
        let key = SymmetricKey(size: .bits256)
        let index = try VaultIndex(fileURL: paths.indexFile, key: key)
        return (paths, try VaultStore(paths: paths, index: index, key: key))
    }

    func testTheReportIsTheFilesNotAnEstimate() throws {
        let (_, store) = try makeStore()
        defer { store.close() }
        var components = DateComponents()
        components.year = 2026
        components.month = 3
        components.day = 4
        let march = Calendar.current.date(from: components) ?? Date()
        components.month = 4
        let april = Calendar.current.date(from: components) ?? Date()

        _ = try store.importMedia(Data(repeating: 1, count: 200_000), kind: .photo, originalFilename: "a.jpg", capturedAt: march, thumbnail: Data(repeating: 9, count: 9_000))
        _ = try store.importMedia(Data(repeating: 2, count: 900_000), kind: .video, originalFilename: "b.mov", capturedAt: april, thumbnail: Data(repeating: 8, count: 11_000))

        let report = try StorageBreakdown.report(store: store)
        XCTAssertEqual(report.itemCount, 2)
        XCTAssertEqual(report.plaintextBytes, 1_100_000)
        XCTAssertEqual(report.byKind.first?.kind, .video)
        XCTAssertEqual(report.byKind.first?.plaintextBytes, 900_000)
        XCTAssertEqual(report.byMonth.count, 2)
        XCTAssertEqual(report.byMonth.first?.month, Calendar.current.date(from: DateComponents(year: 2026, month: 4)))
        XCTAssertEqual(report.largest.first?.originalFilename, "b.mov")
        XCTAssertGreaterThan(report.thumbnailBytes, 19_000, "thumbnails are counted from their own directory")
        XCTAssertGreaterThan(report.encryptedMediaBytes, report.plaintextBytes,
                             "the encrypted copy is bigger than the plaintext, never smaller")
        XCTAssertGreaterThan(report.overheadBytes, 0)
        XCTAssertEqual(report.totalOnDiskBytes,
                       report.encryptedMediaBytes + report.thumbnailBytes + report.indexBytes)
    }

    func testAnEmptyVaultReportsZeroesAndNoOverhead() throws {
        let (_, store) = try makeStore()
        defer { store.close() }
        let report = try StorageBreakdown.report(store: store)
        XCTAssertEqual(report.itemCount, 0)
        XCTAssertEqual(report.plaintextBytes, 0)
        XCTAssertEqual(report.overheadBytes, 0)
        XCTAssertTrue(report.largest.isEmpty)
    }
}

final class ThumbnailShardTests: XCTestCase {

    func testAThumbnailIsWrittenIntoItsShardAndReadBack() throws {
        let root = try Fixture.makeTemporaryDirectory().appendingPathComponent("vault", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let paths = VaultPaths(root: root)
        try paths.prepare()
        let key = SymmetricKey(size: .bits256)
        let index = try VaultIndex(fileURL: paths.indexFile, key: key)
        let store = try VaultStore(paths: paths, index: index, key: key)
        defer { store.close() }

        let thumb = Data(repeating: 5, count: 1_024)
        let item = try store.importMedia(Data(repeating: 1, count: 4_096),
                                         kind: .photo,
                                         originalFilename: "a.jpg",
                                         capturedAt: Date(),
                                         thumbnail: thumb)
        let name = try XCTUnwrap(item.thumbFilename)
        let sharded = paths.thumbnailURL(for: name)
        XCTAssertTrue(FileManager.default.fileExists(atPath: sharded.path),
                      "the thumbnail has to live in its two character shard")
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.legacyThumbnailURL(for: name).path))
        XCTAssertEqual(try store.readThumbnail(id: item.id), thumb)
    }

    func testAThumbnailFromBeforeTheShardsIsStillRead() throws {
        let root = try Fixture.makeTemporaryDirectory().appendingPathComponent("vault", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let paths = VaultPaths(root: root)
        try paths.prepare()
        let key = SymmetricKey(size: .bits256)
        let index = try VaultIndex(fileURL: paths.indexFile, key: key)
        let store = try VaultStore(paths: paths, index: index, key: key)
        defer { store.close() }

        let thumb = Data(repeating: 7, count: 512)
        let item = try store.importMedia(Data(repeating: 2, count: 2_048),
                                         kind: .photo,
                                         originalFilename: "b.jpg",
                                         capturedAt: Date(),
                                         thumbnail: thumb)
        let name = try XCTUnwrap(item.thumbFilename)
        // Move it where the old version wrote it, then read again.
        let legacy = paths.legacyThumbnailURL(for: name)
        try FileManager.default.moveItem(at: paths.thumbnailURL(for: name), to: legacy)
        XCTAssertEqual(try store.readThumbnail(id: item.id), thumb,
                       "a v0 thumbnail has to keep working after the shard change")
    }
}
