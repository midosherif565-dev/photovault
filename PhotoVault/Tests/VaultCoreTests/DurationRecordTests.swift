import XCTest
import CryptoKit
@testable import VaultCore

/// A film's length is measured once, at import, and then read from the record.
/// Before this, the grid asked for the length of every video it scrolled past,
/// and the answer was produced by decrypting the whole film to a scratch file.
final class DurationRecordTests: XCTestCase {

    private var directory: URL!

    override func setUpWithError() throws {
        directory = try Fixture.makeTemporaryDirectory()
    }

    override func tearDownWithError() throws {
        if let directory = directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func importFilm(into store: VaultStore, duration: Double?) throws -> VaultItem {
        let source = try Fixture.writeTemporaryFile(Fixture.sampleBytes(64 * 1024), named: "clip.mov")
        defer { try? FileManager.default.removeItem(at: source) }
        return try store.importFile(at: source,
                                    kind: .video,
                                    originalFilename: "clip.mov",
                                    capturedAt: Date(timeIntervalSince1970: 1_700_000_000),
                                    duration: duration)
    }

    func testALengthSurvivesTheIndex() throws {
        let key = SymmetricKey(size: .bits256)
        var store: VaultStore? = try Fixture.makeStore(directory: directory, key: key)
        let item = try importFilm(into: store!, duration: 134.5)
        XCTAssertEqual(item.duration, 134.5, "the import has to keep the number it measured")
        store?.close()

        // Reopened the way the app reopens: a new index over the same file.
        store = try Fixture.makeStore(directory: directory, key: key)
        let reopened = try XCTUnwrap(store?.item(withID: item.id))
        XCTAssertEqual(reopened.duration, 134.5, "the grid reads this instead of decrypting the film")
        store?.close()
    }

    /// An index written before the field existed has no `duration` key at all.
    /// Decoding it must give nil and keep every other field.
    func testAnIndexFromBeforeTheLengthStillOpens() throws {
        let original = VaultItem(kind: .video,
                                 capturedAt: Date(timeIntervalSince1970: 1_700_000_000),
                                 importedAt: Date(timeIntervalSince1970: 1_700_000_100),
                                 originalFilename: "old.mov",
                                 byteSize: 2048,
                                 pixelWidth: 1080,
                                 pixelHeight: 1920,
                                 isFavorite: true,
                                 mediaFilename: "old.bin",
                                 thumbFilename: "old.jpg",
                                 sourceIdentifier: "ABC-123")
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: try encoder.encode(original)) as? [String: Any])
        XCTAssertNil(object["duration"], "a film with no measured length must not write one")
        object["duration"] = nil
        object.removeValue(forKey: "duration")

        let data = try JSONSerialization.data(withJSONObject: object)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(VaultItem.self, from: data)

        XCTAssertNil(decoded.duration, "an old index must open, not fail")
        XCTAssertEqual(decoded.id, original.id)
        XCTAssertEqual(decoded.originalFilename, "old.mov")
        XCTAssertEqual(decoded.byteSize, 2048)
        XCTAssertTrue(decoded.isFavorite)
        XCTAssertEqual(decoded.sourceIdentifier, "ABC-123")
        XCTAssertEqual(decoded.thumbFilename, "old.jpg")
    }

    /// A legacy film learns its length the first time it is watched, and the
    /// vault keeps it. A film that already has one is never rewritten.
    func testALearnedLengthIsKeptOnce() throws {
        let key = SymmetricKey(size: .bits256)
        let store = try Fixture.makeStore(directory: directory, key: key)
        let legacy = try importFilm(into: store, duration: nil)
        XCTAssertNil(legacy.duration)

        try store.setDuration(91, id: legacy.id)
        XCTAssertEqual(store.item(withID: legacy.id)?.duration, 91)

        try store.setDuration(200, id: legacy.id)
        XCTAssertEqual(store.item(withID: legacy.id)?.duration, 91,
                       "a measured length is written once, not on every open")

        // Nothing but a positive, finite number is accepted.
        let other = try importFilm(into: store, duration: nil)
        try store.setDuration(.nan, id: other.id)
        try store.setDuration(-4, id: other.id)
        XCTAssertNil(store.item(withID: other.id)?.duration)
        store.close()
    }
}
