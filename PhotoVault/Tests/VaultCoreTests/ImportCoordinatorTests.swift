import XCTest
@testable import VaultCore

final class ImportCoordinatorTests: XCTestCase {

    private var directory: URL!
    private var settings: VaultSettings!
    private var library: RecordingPhotoLibrary!
    private var store: VaultStore!
    private var coordinator: ImportCoordinator!

    override func setUpWithError() throws {
        directory = try Fixture.makeTemporaryDirectory()
        settings = Fixture.makeSettings()
        library = RecordingPhotoLibrary()
        store = try Fixture.makeStore(directory: directory)
        coordinator = ImportCoordinator(store: store, settings: settings, library: library)
    }

    override func tearDownWithError() throws {
        if let directory = directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func photoFile(_ data: Data = Fixture.pngData(), named name: String = "IMG_4242.png") throws -> URL {
        try Fixture.writeTemporaryFile(data, named: name)
    }

    private func photoRequest(identifier: String? = "library-asset-1",
                              livePhoto: Bool = false,
                              file: URL? = nil) throws -> ImportRequest {
        ImportRequest(sourceURL: try file ?? photoFile(),
                      kind: .photo,
                      originalFilename: "IMG_4242.png",
                      libraryIdentifier: identifier,
                      isLivePhoto: livePhoto)
    }

    /// The one that matters most: on a fresh install the switch is off, so the
    /// copy in Photos is never touched.
    func testDeletingTheOriginalIsOffUnlessItWasTurnedOn() async throws {
        XCTAssertFalse(settings.deleteOriginalsAfterImport)

        let request = try photoRequest()
        let outcome = try await coordinator.importOne(request)

        XCTAssertEqual(outcome.deletion, .notRequested)
        XCTAssertTrue(library.deletedIdentifierBatches.isEmpty,
                      "an original was deleted even though the switch is off")
        XCTAssertEqual(store.items().count, 1)
        XCTAssertEqual(try store.readMedia(id: outcome.item.id), Fixture.pngData())
        try? FileManager.default.removeItem(at: request.sourceURL)
    }

    func testTurningTheSwitchOnDeletesExactlyTheImportedOriginal() async throws {
        settings.deleteOriginalsAfterImport = true

        let request = try photoRequest(identifier: "library-asset-9")
        let outcome = try await coordinator.importOne(request)

        XCTAssertEqual(outcome.deletion, .deleted)
        XCTAssertEqual(library.deletedIdentifierBatches, [["library-asset-9"]])
        XCTAssertEqual(store.items().count, 1)
        try? FileManager.default.removeItem(at: request.sourceURL)
    }

    /// An empty fetch used to be reported as a successful delete.
    func testADeleteThatFindsNothingIsAFailureNotASuccess() async throws {
        settings.deleteOriginalsAfterImport = true
        library.assetsFound = 0

        let request = try photoRequest()
        let outcome = try await coordinator.importOne(request)

        XCTAssertEqual(outcome.deletion, .failed,
                       "an empty photo fetch must not be reported as deleted")
        XCTAssertTrue(library.deletedIdentifierBatches.isEmpty)
        XCTAssertEqual(store.items().count, 1, "the photo is still safely in the vault")
        try? FileManager.default.removeItem(at: request.sourceURL)
    }

    func testWithoutPermissionTheDeleteIsAFailureAndThePhotoStays() async throws {
        settings.deleteOriginalsAfterImport = true
        library.authorizationGranted = false

        let request = try photoRequest()
        let outcome = try await coordinator.importOne(request)

        XCTAssertEqual(outcome.deletion, .failed)
        XCTAssertEqual(store.items().count, 1)
        try? FileManager.default.removeItem(at: request.sourceURL)
    }

    func testALivePhotoNeverHasItsOriginalDeleted() async throws {
        settings.deleteOriginalsAfterImport = true

        let request = try photoRequest(livePhoto: true)
        let outcome = try await coordinator.importOne(request)

        XCTAssertEqual(outcome.deletion, .skippedLivePhoto)
        XCTAssertTrue(library.deletedIdentifierBatches.isEmpty,
                      "deleting a Live Photo original takes its video half with it")
        try? FileManager.default.removeItem(at: request.sourceURL)
    }

    func testTheSamePhotoImportedTwiceIsOneItem() async throws {
        let first = try await coordinator.importOne(try photoRequest(identifier: "library-same"))
        let second = try await coordinator.importOne(try photoRequest(identifier: "library-same"))

        XCTAssertTrue(second.isDuplicate)
        XCTAssertEqual(first.item.id, second.item.id)
        XCTAssertEqual(store.items().count, 1)
    }

    func testWithoutALibraryIdentifierNothingIsDeleted() async throws {
        settings.deleteOriginalsAfterImport = true

        let request = try photoRequest(identifier: nil)
        let outcome = try await coordinator.importOne(request)

        XCTAssertEqual(outcome.deletion, .notRequested)
        XCTAssertTrue(library.deletedIdentifierBatches.isEmpty)
        try? FileManager.default.removeItem(at: request.sourceURL)
    }

    func testAFailedImportLeavesTheOriginalInTheLibrary() async throws {
        settings.deleteOriginalsAfterImport = true
        let file = try photoFile(Fixture.notAnImage, named: "notes.txt")
        let bad = ImportRequest(sourceURL: file,
                                kind: .photo,
                                originalFilename: "notes.txt",
                                libraryIdentifier: "library-asset-2")

        do {
            _ = try await coordinator.importOne(bad)
            XCTFail("a file that is not an image was accepted")
        } catch {
            XCTAssertEqual(error as? ImportError, .notAnImage)
        }
        XCTAssertTrue(library.deletedIdentifierBatches.isEmpty,
                      "the original was deleted after a failed import")
        XCTAssertTrue(store.items().isEmpty)
    }

    func testWhenDeletingTheOriginalFailsThePhotoIsStillInTheVault() async throws {
        settings.deleteOriginalsAfterImport = true
        library.deleteError = PhotoLibraryError.deleteFailed

        let request = try photoRequest()
        let outcome = try await coordinator.importOne(request)

        XCTAssertEqual(outcome.deletion, .failed)
        XCTAssertEqual(store.items().count, 1)
        XCTAssertEqual(try store.readMedia(id: outcome.item.id), Fixture.pngData())
        try? FileManager.default.removeItem(at: request.sourceURL)
    }

    func testExportHandsAFileWithTheOriginalBytesBackToTheLibrary() async throws {
        let request = try photoRequest()
        let outcome = try await coordinator.importOne(request)
        try await coordinator.exportToLibrary(id: outcome.item.id)

        XCTAssertEqual(library.savedFiles.count, 1)
        let saved = try XCTUnwrap(library.savedFiles.first)
        XCTAssertEqual(saved.kind, .photo)
        XCTAssertEqual(saved.data, Fixture.pngData())
        try? FileManager.default.removeItem(at: request.sourceURL)
    }

    func testAVideoIsExportedAsAVideo() async throws {
        let videoBytes = Fixture.sampleBytes(2 * 1024 * 1024)
        let file = try Fixture.writeTemporaryFile(videoBytes, named: "clip.mov")
        let request = ImportRequest(sourceURL: file, kind: .video, originalFilename: "clip.mov")

        let outcome = try await coordinator.importOne(request)
        try await coordinator.exportToLibrary(id: outcome.item.id)

        let saved = try XCTUnwrap(library.savedFiles.first)
        XCTAssertEqual(saved.kind, .video)
        XCTAssertEqual(saved.url.pathExtension, "mov")
        XCTAssertEqual(saved.data, videoBytes)
        XCTAssertFalse(FileManager.default.fileExists(atPath: saved.url.path),
                       "the decrypted copy should be removed after the export")
    }

    func testAVideoIsImportedWithoutImageParsing() async throws {
        let videoBytes = Fixture.sampleBytes(4096)
        let file = try Fixture.writeTemporaryFile(videoBytes, named: "clip.mov")
        let request = ImportRequest(sourceURL: file, kind: .video, originalFilename: "clip.mov")

        let outcome = try await coordinator.importOne(request)

        XCTAssertEqual(outcome.item.kind, .video)
        XCTAssertEqual(try store.readMedia(id: outcome.item.id), videoBytes)
    }

    func testThePhotoSizeIsReadFromTheImage() async throws {
        let request = try photoRequest()
        let outcome = try await coordinator.importOne(request)
        XCTAssertEqual(outcome.item.pixelWidth, 4)
        XCTAssertEqual(outcome.item.pixelHeight, 3)
        XCTAssertNotNil(outcome.item.thumbFilename, "a photo should get a thumbnail")
        try? FileManager.default.removeItem(at: request.sourceURL)
    }


    func testTheDuplicatePathStillDeletesTheOriginalWhenTheSettingIsOn() async throws {
        settings.deleteOriginalsAfterImport = true

        _ = try await coordinator.importOne(try photoRequest(identifier: "library-same"))
        let second = try await coordinator.importOne(try photoRequest(identifier: "library-same"))

        XCTAssertTrue(second.isDuplicate)
        XCTAssertEqual(second.deletion, .deleted,
                       "the photo is already in the vault, so the original can go")
        // Both passes delete it: the first because the setting is on, the
        // second because the photo is already in the vault either way.
        XCTAssertEqual(library.deletedIdentifierBatches, [["library-same"], ["library-same"]])
    }
}
