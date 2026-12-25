import XCTest
import CryptoKit
@testable import VaultCore

final class VaultStoreTests: XCTestCase {

    private var directory: URL!

    override func setUpWithError() throws {
        directory = try Fixture.makeTemporaryDirectory()
    }

    override func tearDownWithError() throws {
        if let directory = directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    /// A write that lands after the vault closed is how a journal ends up with
    /// two owners. Every path that changes or reads the store refuses it.
    func testAWriteAfterCloseIsRefused() throws {
        let store = try Fixture.makeStore(directory: directory)
        let item = try store.importMedia(Fixture.pngData(),
                                         kind: .photo,
                                         originalFilename: "IMG_0002.png",
                                         capturedAt: Date(timeIntervalSince1970: 1_700_000_000))
        store.close()

        for attempt in [ { try store.setFavorite(true, id: item.id) },
                         { try store.moveToRecentlyDeleted(id: item.id) },
                         { _ = try store.readMedia(id: item.id) } ] {
            XCTAssertThrowsError(try attempt()) { error in
                XCTAssertEqual(error as? VaultStore.StoreError, .closed,
                               "a closed store answered with \(error) instead of refusing")
            }
        }
    }

    func testImportThenReadBackGivesTheSameBytes() throws {
        let store = try Fixture.makeStore(directory: directory)
        let original = Fixture.pngData()
        let item = try store.importMedia(original,
                                         kind: .photo,
                                         originalFilename: "IMG_0001.png",
                                         capturedAt: Date(timeIntervalSince1970: 1_700_000_000))

        XCTAssertEqual(item.byteSize, original.count)
        XCTAssertEqual(item.kind, .photo)
        XCTAssertFalse(item.isDeleted)
        XCTAssertEqual(try store.readMedia(id: item.id), original)
    }

    func testALargeFileGoesInAndComesOutInOnePiece() throws {
        let store = try Fixture.makeStore(directory: directory)
        let payload = Fixture.sampleBytes(3 * 1024 * 1024 + 999)
        let source = try Fixture.writeTemporaryFile(payload, named: "clip.mov")
        defer { try? FileManager.default.removeItem(at: source) }

        let item = try store.importFile(at: source,
                                        kind: .video,
                                        originalFilename: "clip.mov",
                                        capturedAt: Date())
        XCTAssertEqual(item.byteSize, payload.count)
        XCTAssertEqual(try store.readMedia(id: item.id), payload)
    }

    func testTheFileOnDiskIsNotThePhoto() throws {
        let store = try Fixture.makeStore(directory: directory)
        let marker = "SECRET-MARKER-12345"
        let item = try store.importMedia(Data(marker.utf8),
                                         kind: .video,
                                         originalFilename: "clip.mov",
                                         capturedAt: Date())

        let onDisk = try Data(contentsOf: store.paths.mediaDirectory
            .appendingPathComponent(item.mediaFilename))
        XCTAssertNil(onDisk.range(of: Data(marker.utf8)),
                     "the imported bytes are readable on disk")
        XCTAssertEqual(onDisk[onDisk.startIndex], VaultFileFormat.chunkedVersion)
    }

    func testAFileFromTheOldWholeFileFormatStillOpens() throws {
        let key = SymmetricKey(size: .bits256)
        let store = try Fixture.makeStore(directory: directory, key: key)
        let payload = Data("written by the first version".utf8)
        let identifier = UUID()
        let name = identifier.uuidString + ".bin"
        let url = store.paths.mediaDirectory.appendingPathComponent(name)
        try VaultCipher().seal(payload, using: key).write(to: url)

        let item = VaultItem(id: identifier,
                             kind: .photo,
                             capturedAt: Date(),
                             importedAt: Date(),
                             originalFilename: "old.png",
                             byteSize: payload.count,
                             mediaFilename: name)
        try store.index.add(item)

        XCTAssertEqual(try store.readMedia(id: identifier), payload)
    }

    func testWhatWasImportedIsStillThereAfterARestart() throws {
        let key = SymmetricKey(size: .bits256)
        let original = Fixture.pngData()

        let first = try Fixture.makeStore(directory: directory, key: key)
        let item = try first.importMedia(original,
                                         kind: .photo,
                                         originalFilename: "IMG_0002.png",
                                         capturedAt: Date(timeIntervalSince1970: 1_700_000_500))

        let second = try Fixture.makeStore(directory: directory, key: key)
        XCTAssertEqual(second.items().count, 1)
        let reopened = try XCTUnwrap(second.items().first)
        XCTAssertEqual(reopened.id, item.id)
        XCTAssertEqual(try second.readMedia(id: item.id), original)
    }

    func testAThumbnailSurvivesTheRoundTrip() throws {
        let store = try Fixture.makeStore(directory: directory)
        let thumb = Data("thumbnail-bytes".utf8)
        let item = try store.importMedia(Fixture.pngData(),
                                         kind: .photo,
                                         originalFilename: "IMG_0003.png",
                                         capturedAt: Date(),
                                         thumbnail: thumb)
        XCTAssertNotNil(item.thumbFilename)
        XCTAssertEqual(try store.readThumbnail(id: item.id), thumb)
    }

    func testItemsAreSortedNewestFirstAndFavouritesAreListed() throws {
        let store = try Fixture.makeStore(directory: directory)
        let old = try store.importMedia(Data([1]),
                                        kind: .photo,
                                        originalFilename: "old",
                                        capturedAt: Date(timeIntervalSince1970: 1_000))
        let new = try store.importMedia(Data([2]),
                                        kind: .photo,
                                        originalFilename: "new",
                                        capturedAt: Date(timeIntervalSince1970: 2_000))
        XCTAssertEqual(store.items().map { $0.id }, [new.id, old.id])

        try store.setFavorite(true, id: old.id)
        XCTAssertEqual(store.favorites().map { $0.id }, [old.id])
    }

    func testDeletingMovesItOutOfTheLibraryAndRestoreBringsItBack() throws {
        let store = try Fixture.makeStore(directory: directory)
        let item = try store.importMedia(Data([9]), kind: .photo,
                                         originalFilename: "gone", capturedAt: Date())
        try store.moveToRecentlyDeleted(id: item.id)

        XCTAssertTrue(store.items().isEmpty)
        XCTAssertEqual(store.items(includeDeleted: true).count, 1)
        XCTAssertEqual(store.items(includeDeleted: true).first?.deletedAt != nil, true)

        try store.restore(id: item.id)
        XCTAssertEqual(store.items().count, 1)
    }

    func testRestoringSomethingThatIsNotDeletedIsAnError() throws {
        let store = try Fixture.makeStore(directory: directory)
        let item = try store.importMedia(Data([3]), kind: .photo,
                                         originalFilename: "here", capturedAt: Date())
        XCTAssertThrowsError(try store.restore(id: item.id)) { error in
            XCTAssertEqual(error as? VaultStore.StoreError, .notInRecentlyDeleted)
        }
    }

    func testPurgingRemovesTheRecordAndTheBytes() throws {
        let store = try Fixture.makeStore(directory: directory)
        let item = try store.importMedia(Fixture.pngData(),
                                         kind: .photo,
                                         originalFilename: "bye.png",
                                         capturedAt: Date(),
                                         thumbnail: Data([7]))
        let mediaURL = store.paths.mediaDirectory.appendingPathComponent(item.mediaFilename)
        XCTAssertTrue(FileManager.default.fileExists(atPath: mediaURL.path))

        try store.moveToRecentlyDeleted(id: item.id)
        try store.purge(id: item.id)

        XCTAssertFalse(FileManager.default.fileExists(atPath: mediaURL.path))
        XCTAssertTrue(store.items(includeDeleted: true).isEmpty)
    }

    func testOnlyItemsPastThirtyDaysArePurgedForGood() throws {
        let clock = TestClock()
        let store = try Fixture.makeStore(directory: directory, now: clock.provider)

        let oldItem = try store.importMedia(Data([1]), kind: .photo,
                                            originalFilename: "old", capturedAt: clock.now)
        try store.moveToRecentlyDeleted(id: oldItem.id)

        clock.advance(31 * 24 * 60 * 60)

        let freshItem = try store.importMedia(Data([2]), kind: .photo,
                                              originalFilename: "fresh", capturedAt: clock.now)
        try store.moveToRecentlyDeleted(id: freshItem.id)

        let purged = try store.purgeExpiredDeleted()
        XCTAssertEqual(purged, [oldItem.id])
        XCTAssertEqual(store.items(includeDeleted: true).map { $0.id }, [freshItem.id])
    }

    func testATamperedFileWillNotOpen() throws {
        let store = try Fixture.makeStore(directory: directory)
        let item = try store.importMedia(Data("readable before".utf8), kind: .video,
                                         originalFilename: "clip.mov", capturedAt: Date())
        let url = store.paths.mediaDirectory.appendingPathComponent(item.mediaFilename)
        var bytes = try Data(contentsOf: url)
        let last = bytes.index(before: bytes.endIndex)
        bytes[last] = bytes[last] ^ 0xFF
        try bytes.write(to: url)

        XCTAssertThrowsError(try store.readMedia(id: item.id))
    }

    func testUnknownItemsAndEmptyImportsAreRefused() throws {
        let store = try Fixture.makeStore(directory: directory)
        XCTAssertThrowsError(try store.readMedia(id: UUID())) { error in
            XCTAssertEqual(error as? VaultStore.StoreError, .itemNotFound)
        }
        XCTAssertThrowsError(try store.importMedia(Data(),
                                                   kind: .photo,
                                                   originalFilename: "empty",
                                                   capturedAt: Date())) { error in
            XCTAssertEqual(error as? VaultStore.StoreError, .emptyMedia)
        }
    }

    func testStorageUsedAddsUpTheImportedSizes() throws {
        let store = try Fixture.makeStore(directory: directory)
        try store.importMedia(Data(count: 1_000), kind: .photo,
                              originalFilename: "a", capturedAt: Date())
        try store.importMedia(Data(count: 2_500), kind: .video,
                              originalFilename: "b", capturedAt: Date())
        XCTAssertEqual(store.storageBytes(), 3_500)
    }

    func testTheSameSourceIsFoundByItsIdentifier() throws {
        let store = try Fixture.makeStore(directory: directory)
        let item = try store.importMedia(Data([4]), kind: .photo,
                                         originalFilename: "one", capturedAt: Date(),
                                         sourceIdentifier: "library-42")
        XCTAssertEqual(store.existingItem(sourceIdentifier: "library-42")?.id, item.id)
        XCTAssertNil(store.existingItem(sourceIdentifier: "library-43"))
    }

    func testReconcileQuarantinesFilesNothingPointsAtInsteadOfDeletingThem() throws {
        let store = try Fixture.makeStore(directory: directory)
        let kept = try store.importMedia(Data([5]), kind: .photo,
                                         originalFilename: "kept", capturedAt: Date())
        let orphanURL = store.paths.mediaDirectory.appendingPathComponent("orphan.bin")
        try Data([0, 1, 2]).write(to: orphanURL)

        let report = store.reconcile()
        XCTAssertEqual(report.quarantinedFiles, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: orphanURL.path))
        let quarantine = try XCTUnwrap(report.quarantineDirectory)
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: quarantine.appendingPathComponent("orphan.bin").path),
            "the file is moved aside, never deleted")
        XCTAssertNotNil(store.item(withID: kept.id))
    }

    func testReconcileRefusesToSweepWhenTheIndexIsEmptyButMediaIsNot() throws {
        let store = try Fixture.makeStore(directory: directory)
        for index in 0..<700 {
            try store.importMedia(Data([UInt8(index % 251)]), kind: .photo,
                                  originalFilename: "IMG_\(index).png", capturedAt: Date())
        }
        // A lost or truncated index looks exactly like an empty one, so the
        // sweep must not treat a full Media folder as a folder of orphans.
        let emptyIndexStore = try VaultStore(paths: store.paths,
                                             index: try VaultIndex(fileURL: store.paths.indexFile.appendingPathExtension("missing")),
                                             key: SymmetricKey(size: .bits256))
        let report = emptyIndexStore.reconcile()
        XCTAssertTrue(report.refusedBecauseIndexIsEmpty)
        XCTAssertEqual(report.quarantinedFiles, 0)
        let files = try FileManager.default.contentsOfDirectory(atPath: store.paths.mediaDirectory.path)
        XCTAssertEqual(files.count, 700, "not one encrypted file may be moved or deleted")
    }

    func testADeletedItemDoesNotBlockImportingTheSamePhotoAgain() throws {
        let store = try Fixture.makeStore(directory: directory)
        let first = try store.importMedia(Data([9]), kind: .photo,
                                          originalFilename: "one", capturedAt: Date(),
                                          sourceIdentifier: "library-77")
        try store.moveToRecentlyDeleted(id: first.id)
        XCTAssertNil(store.existingItem(sourceIdentifier: "library-77"),
                     "a photo in Recently Deleted is not 'already in the vault'")
        let second = try store.importMedia(Data([9]), kind: .photo,
                                           originalFilename: "one", capturedAt: Date(),
                                           sourceIdentifier: "library-77")
        XCTAssertNotEqual(first.id, second.id)
        XCTAssertEqual(store.items().count, 1)
    }

    func testPurgeTemporaryExportsRemovesTheDecryptedCopy() throws {
        let store = try Fixture.makeStore(directory: directory)
        let item = try store.importMedia(Data(repeating: 7, count: 4_000), kind: .video,
                                         originalFilename: "clip.mov", capturedAt: Date())
        let url = try store.temporaryExport(id: item.id, fileExtension: "mov")
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        store.purgeTemporaryExports()
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.deletingLastPathComponent().path))
    }

    func testVerifyItemRejectsAFileThatWasChangedOnDisk() throws {
        let store = try Fixture.makeStore(directory: directory)
        let item = try store.importMedia(Data(repeating: 3, count: 8_000), kind: .photo,
                                         originalFilename: "a.png", capturedAt: Date())
        try store.verifyItem(id: item.id)

        let url = store.paths.mediaDirectory.appendingPathComponent(item.mediaFilename)
        var bytes = try Data(contentsOf: url)
        let middle = bytes.count / 2
        bytes[middle] ^= 0xFF
        try bytes.write(to: url)
        assertThrows(try store.verifyItem(id: item.id)) { error in
            XCTAssertEqual(error as? VaultStore.StoreError, .verificationFailed)
        }
    }

    func testImportMediaLeavesNoPlaintextCopyBehind() throws {
        let store = try Fixture.makeStore(directory: directory)
        let before = Set(try FileManager.default.contentsOfDirectory(
            atPath: FileManager.default.temporaryDirectory.path))
        try store.importMedia(Data(repeating: 1, count: 3_000), kind: .photo,
                              originalFilename: "a.png", capturedAt: Date())
        let after = Set(try FileManager.default.contentsOfDirectory(
            atPath: FileManager.default.temporaryDirectory.path))
        XCTAssertTrue(after.subtracting(before).filter { $0.hasPrefix("vault-import-") }.isEmpty,
                      "the import must not write the photo to a temporary file first")
    }

    func testReconcileDropsRecordsWhoseFileIsGone() throws {
        let store = try Fixture.makeStore(directory: directory)
        let item = try store.importMedia(Data([6]), kind: .photo,
                                         originalFilename: "gone", capturedAt: Date())
        try FileManager.default.removeItem(at: store.paths.mediaDirectory
            .appendingPathComponent(item.mediaFilename))

        let report = store.reconcile()
        XCTAssertEqual(report.recordsWithoutFiles, 1)
        XCTAssertNil(store.item(withID: item.id))
    }
}
