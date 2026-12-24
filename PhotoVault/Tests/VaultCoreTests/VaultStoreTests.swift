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

    func testReconcileSweepsFilesNothingPointsAt() throws {
        let store = try Fixture.makeStore(directory: directory)
        let kept = try store.importMedia(Data([5]), kind: .photo,
                                         originalFilename: "kept", capturedAt: Date())
        let orphanURL = store.paths.mediaDirectory.appendingPathComponent("orphan.bin")
        try Data([0, 1, 2]).write(to: orphanURL)

        let report = store.reconcile()
        XCTAssertEqual(report.orphanFilesRemoved, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: orphanURL.path))
        XCTAssertNotNil(store.item(withID: kept.id))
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
