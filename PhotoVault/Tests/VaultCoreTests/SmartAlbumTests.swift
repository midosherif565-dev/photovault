import XCTest
import CryptoKit
@testable import VaultCore

final class SmartAlbumTests: XCTestCase {

    private func makeStore() throws -> (VaultPaths, VaultStore, SymmetricKey) {
        let root = try Fixture.makeTemporaryDirectory().appendingPathComponent("vault", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let paths = VaultPaths(root: root)
        try paths.prepare()
        let key = SymmetricKey(size: .bits256)
        let index = try VaultIndex(fileURL: paths.indexFile, key: key)
        return (paths, try VaultStore(paths: paths, index: index, key: key), key)
    }

    func testASavedSearchMatchesTheSamePhotosAsTheSearchDid() throws {
        let (_, store, key) = try makeStore()
        defer { store.close() }
        let beach = try store.importMedia(Data("one".utf8), kind: .photo, originalFilename: "beach-sunset.jpg", capturedAt: Date())
        let other = try store.importMedia(Data("two".utf8), kind: .photo, originalFilename: "receipt.png", capturedAt: Date())
        try store.setFavorite(true, id: beach.id)

        let album = SmartAlbum(name: "بحر", query: "beach sunset")
        let matches = album.apply(to: store.items())
        XCTAssertEqual(matches.map(\.id), [beach.id])
        XCTAssertFalse(album.matches(other))

        let videos = SmartAlbum(name: "فيديو", query: "", onlyVideos: true)
        XCTAssertTrue(videos.apply(to: store.items()).isEmpty)

        let favourites = SmartAlbum(name: "مفضلة", query: "", onlyFavorites: true)
        XCTAssertEqual(favourites.apply(to: store.items()).map(\.id), [beach.id])

        let store2 = SmartAlbumStore(fileURL: key2URL(), key: key)
        try store2.save([album])
        XCTAssertEqual(try store2.load(), [album])
    }

    private func key2URL() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("albums-\(UUID().uuidString).json")
    }

    func testTheAlbumFileIsSealedOnDisk() throws {
        let key = SymmetricKey(size: .bits256)
        let url = key2URL()
        let store = SmartAlbumStore(fileURL: url, key: key)
        try store.save([SmartAlbum(name: "المفتاح السري", query: "secret words")])
        let bytes = try Data(contentsOf: url)
        XCTAssertFalse(String(decoding: bytes, as: UTF8.self).contains("secret words"),
                       "album names and queries must not be readable on disk")
        XCTAssertEqual(try store.load().first?.name, "المفتاح السري")
        let afterRemoval = try store.remove(id: UUID())
        XCTAssertEqual(afterRemoval, try store.load(), "removing an unknown id changes nothing")
    }

    func testDuplicatesAreFoundByTheHashOfTheDecryptedOriginal() throws {
        let (_, store, _) = try makeStore()
        defer { store.close() }
        let payload = Fixture.pngData()
        let first = try store.importMedia(payload, kind: .photo, originalFilename: "a.png", capturedAt: Date())
        let second = try store.importMedia(payload, kind: .photo, originalFilename: "b.png", capturedAt: Date())
        _ = try store.importMedia(Data("different".utf8), kind: .photo, originalFilename: "c.txt", capturedAt: Date())

        let groups = try DuplicateScanner.groups(in: store)
        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(Set(groups[0].items.map(\.id)), Set([first.id, second.id]))
        XCTAssertEqual(store.items().count, 3, "finding duplicates never deletes anything")
    }

    func testDifferentLengthsAreNeverHashedTogether() throws {
        let (_, store, _) = try makeStore()
        defer { store.close() }
        _ = try store.importMedia(Data("aa".utf8), kind: .photo, originalFilename: "x", capturedAt: Date())
        _ = try store.importMedia(Data("bb".utf8), kind: .photo, originalFilename: "y", capturedAt: Date())
        XCTAssertTrue(try DuplicateScanner.groups(in: store).isEmpty,
                      "same length, different bytes is not a duplicate")
    }
}
