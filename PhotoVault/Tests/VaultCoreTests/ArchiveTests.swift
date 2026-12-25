import XCTest
import CryptoKit
@testable import VaultCore

/// The archive is the only thing that survives a deleted app, a changed Apple
/// ID or a new phone, so it is tested here as a round trip and as a refusal:
/// every byte has to come back, and a single flipped byte has to stop the
/// restore before it writes anything.
final class ArchiveTests: XCTestCase {

    private func makeVault(named name: String = "vault") throws -> (VaultPaths, VaultStore, SymmetricKey) {
        let root = try Fixture.makeTemporaryDirectory().appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let paths = VaultPaths(root: root)
        try paths.prepare()
        let key = SymmetricKey(size: .bits256)
        let index = try VaultIndex(fileURL: paths.indexFile, key: key)
        let store = try VaultStore(paths: paths, index: index, key: key)
        return (paths, store, key)
    }

    private func archiveURL() throws -> URL {
        try Fixture.makeTemporaryDirectory().appendingPathComponent("backup.pvault")
    }

    func testHeaderIsSixtyFourBytesAndSaysWhatItIs() throws {
        let url = try archiveURL()
        let writer = try VaultArchiveWriter(url: url, password: "correct horse", iterations: 1_000)
        try writer.finish()
        let data = try Data(contentsOf: url)
        XCTAssertEqual(data.count, ArchiveHeader.size, "the header is the whole file when nothing was written")
        XCTAssertEqual(Data(data.prefix(4)), Data("PVAR".utf8))
        let header = try ArchiveHeader.decode(data)
        XCTAssertEqual(header.version, 1)
        XCTAssertEqual(header.kdf, 1, "kdf 1 is PBKDF2-HMAC-SHA256")
        XCTAssertEqual(header.iterations, 1_000)
        XCTAssertEqual(header.salt.count, 16)
        XCTAssertEqual(header.nonce.count, 12)
        XCTAssertEqual(header.encoded(), data, "the encoder has to be the inverse of the decoder")
    }

    func testTheDefaultIterationCountIsSixHundredThousand() throws {
        let url = try archiveURL()
        let writer = try VaultArchiveWriter(url: url, password: "pw")
        try writer.finish()
        let header = try ArchiveHeader.decode(try Data(contentsOf: url))
        XCTAssertEqual(header.iterations, 600_000)
    }

    func testEveryByteComesBackThroughAFreshVault() throws {
        let (paths, store, _) = try makeVault(named: "source")
        defer { store.close() }

        let small = Fixture.pngData()
        let large = Data((0..<(300 * 1024)).map { UInt8($0 % 251) })
        let emptyish = Data("tiny".utf8)

        let first = try store.importMedia(small, kind: .photo, originalFilename: "one.png", capturedAt: Date(timeIntervalSince1970: 1_700_000_000))
        let second = try store.importMedia(large, kind: .video, originalFilename: "two.mov", capturedAt: Date(timeIntervalSince1970: 1_700_000_500))
        _ = try store.importMedia(emptyish, kind: .photo, originalFilename: "three.txt", capturedAt: Date(timeIntervalSince1970: 1_700_001_000))
        try store.setFavorite(true, id: second.id)

        let url = try archiveURL()
        let written = try VaultArchive.export(store: store, password: "banana-bread-42", to: url, iterations: 1_000)
        XCTAssertEqual(written, 3)

        // A completely separate vault, as on a phone that has never seen this key.
        let (targetPaths, targetStore, targetKey) = try makeVault(named: "target")
        defer { targetStore.close() }
        targetStore.close()

        let restored = try VaultArchive.importArchive(at: url,
                                                      password: "banana-bread-42",
                                                      into: targetPaths,
                                                      masterKey: targetKey)
        XCTAssertEqual(restored, 3)

        let reopenedIndex = try VaultIndex(fileURL: targetPaths.indexFile, key: targetKey)
        let reopened = try VaultStore(paths: targetPaths, index: reopenedIndex, key: targetKey)
        defer { reopened.close() }

        XCTAssertEqual(reopened.items().count, 3)
        for original in store.items() {
            guard let copy = reopened.item(withID: original.id) else {
                return XCTFail("entry \(original.originalFilename) did not come back")
            }
            XCTAssertEqual(copy.originalFilename, original.originalFilename)
            XCTAssertEqual(copy.capturedAt.timeIntervalSince1970,
                           original.capturedAt.timeIntervalSince1970, accuracy: 1,
                           "capture dates have to survive the round trip")
            XCTAssertEqual(copy.isFavorite, original.isFavorite)
            XCTAssertEqual(VaultArchive.sha256Hex(try reopened.readMedia(id: copy.id)),
                           VaultArchive.sha256Hex(try store.readMedia(id: original.id)),
                           "every byte of \(original.originalFilename) has to come back")
        }
        XCTAssertTrue(reopened.item(withID: first.id)?.isFavorite == false)
    }

    func testASingleFlippedByteStopsTheRestore() throws {
        let (_, store, _) = try makeVault(named: "source")
        defer { store.close() }
        let payload = Data((0..<(200 * 1024)).map { UInt8($0 % 253) })
        _ = try store.importMedia(payload, kind: .photo, originalFilename: "big.bin", capturedAt: Date())

        let url = try archiveURL()
        try VaultArchive.export(store: store, password: "pw-123456", to: url, iterations: 1_000)

        var bytes = try Data(contentsOf: url)
        let target = bytes.count / 2
        bytes[target] ^= 0x01
        try bytes.write(to: url)

        let (targetPaths, _, targetKey) = try makeVault(named: "target")
        XCTAssertThrowsError(try VaultArchive.importArchive(at: url,
                                                            password: "pw-123456",
                                                            into: targetPaths,
                                                            masterKey: targetKey)) { error in
            guard case VaultArchiveError.authenticationFailed = error else {
                return XCTFail("a tampered chunk has to fail its tag, got \(error)")
            }
        }
        let leftovers = (try? FileManager.default.contentsOfDirectory(atPath: targetPaths.mediaDirectory.path)) ?? []
        XCTAssertTrue(leftovers.isEmpty, "a refused import must not leave a partial vault behind")
        XCTAssertFalse(FileManager.default.fileExists(atPath: targetPaths.indexFile.path))
        let staging = (try? FileManager.default.contentsOfDirectory(atPath: targetPaths.root.path)) ?? []
        XCTAssertFalse(staging.contains { $0.hasPrefix("import-") }, "staging has to be cleaned up")
    }

    func testAWrongPasswordIsRefused() throws {
        let (_, store, _) = try makeVault(named: "source")
        defer { store.close() }
        _ = try store.importMedia(Fixture.pngData(), kind: .photo, originalFilename: "one.png", capturedAt: Date())
        let url = try archiveURL()
        try VaultArchive.export(store: store, password: "right-one", to: url, iterations: 1_000)

        let (targetPaths, _, targetKey) = try makeVault(named: "target")
        XCTAssertThrowsError(try VaultArchive.importArchive(at: url,
                                                            password: "wrong-one",
                                                            into: targetPaths,
                                                            masterKey: targetKey))
    }

    func testATruncatedArchiveIsRefused() throws {
        let (_, store, _) = try makeVault(named: "source")
        defer { store.close() }
        _ = try store.importMedia(Data(repeating: 7, count: 150 * 1024), kind: .video, originalFilename: "clip.mov", capturedAt: Date())
        let url = try archiveURL()
        try VaultArchive.export(store: store, password: "pw-123456", to: url, iterations: 1_000)

        let bytes = try Data(contentsOf: url)
        try Data(bytes.prefix(bytes.count - 100)).write(to: url)

        let (targetPaths, _, targetKey) = try makeVault(named: "target")
        XCTAssertThrowsError(try VaultArchive.importArchive(at: url,
                                                            password: "pw-123456",
                                                            into: targetPaths,
                                                            masterKey: targetKey))
    }

    func testAChunkCannotBeMovedToAnotherPosition() throws {
        let (_, store, _) = try makeVault(named: "source")
        defer { store.close() }
        _ = try store.importMedia(Data(repeating: 3, count: 200 * 1024), kind: .video, originalFilename: "clip.mov", capturedAt: Date())
        let url = try archiveURL()
        try VaultArchive.export(store: store, password: "pw-123456", to: url, iterations: 1_000)

        // Split the body into frames and swap the first two whole frames.
        var bytes = try Data(contentsOf: url)
        var cursor = ArchiveHeader.size
        var frames: [Range<Int>] = []
        while cursor + 4 <= bytes.count {
            let length = Int(bytes[cursor]) << 24 | Int(bytes[cursor + 1]) << 16
                | Int(bytes[cursor + 2]) << 8 | Int(bytes[cursor + 3])
            let start = cursor
            cursor += 4 + length
            frames.append(start..<min(cursor, bytes.count))
        }
        XCTAssertGreaterThanOrEqual(frames.count, 3, "200 KiB has to be at least three 64 KiB chunks")
        let first = Data(bytes[frames[0]])
        let second = Data(bytes[frames[1]])
        bytes.replaceSubrange(frames[0], with: second)
        bytes.replaceSubrange(frames[1], with: first)
        try bytes.write(to: url)

        let (targetPaths, _, targetKey) = try makeVault(named: "target")
        XCTAssertThrowsError(try VaultArchive.importArchive(at: url,
                                                            password: "pw-123456",
                                                            into: targetPaths,
                                                            masterKey: targetKey)) { error in
            guard case VaultArchiveError.authenticationFailed = error else {
                return XCTFail("a chunk out of place has to fail, got \(error)")
            }
        }
    }

    func testImportRefusesToOverwriteAVaultThatAlreadyHasPhotos() throws {
        let (paths, store, key) = try makeVault(named: "target")
        defer { store.close() }
        _ = try store.importMedia(Fixture.pngData(), kind: .photo, originalFilename: "keep.png", capturedAt: Date())
        store.close()

        let (sourcePaths, sourceStore, _) = try makeVault(named: "source")
        defer { sourceStore.close() }
        _ = try sourceStore.importMedia(Fixture.pngData(), kind: .photo, originalFilename: "other.png", capturedAt: Date())
        let url = try archiveURL()
        try VaultArchive.export(store: sourceStore, password: "pw-123456", to: url, iterations: 1_000)

        XCTAssertThrowsError(try VaultArchive.importArchive(at: url,
                                                            password: "pw-123456",
                                                            into: paths,
                                                            masterKey: key)) { error in
            XCTAssertEqual(error as? VaultArchiveError, .destinationNotEmpty)
        }
        let survivors = (try? FileManager.default.contentsOfDirectory(atPath: paths.mediaDirectory.path)) ?? []
        XCTAssertEqual(survivors.count, 1, "the photo that was already there must still be there")
    }

    func testTheKeyDerivationMatchesTheReferenceVector() {
        // Cross-checked against Python's hashlib.pbkdf2_hmac, which is the
        // published reference for PBKDF2-HMAC-SHA256.
        let one = PasscodeHasher.pbkdf2(password: Data("password".utf8),
                                        salt: Data("salt".utf8),
                                        iterations: 1,
                                        keyLength: 32)
        XCTAssertEqual(one.map { String(format: "%02x", $0) }.joined(),
                       "120fb6cffcf8b32c43e7225256c4f837a86548c92ccc35480805987cb70be17b")
        let many = PasscodeHasher.pbkdf2(password: Data("password".utf8),
                                         salt: Data("salt".utf8),
                                         iterations: 4096,
                                         keyLength: 32)
        XCTAssertEqual(many.map { String(format: "%02x", $0) }.joined(),
                       "c5e478d59288c841aa530db6845c4c8d962893a001ce4e11a4963873aa98134a")
    }
}
