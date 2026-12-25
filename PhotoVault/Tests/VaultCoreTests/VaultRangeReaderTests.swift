import XCTest
import CryptoKit
@testable import VaultCore

/// The reader AVFoundation talks to through the resource loader. It has to
/// answer exactly the bytes it was asked for, out of order, from a file that is
/// still encrypted, and it must not decrypt the whole thing to do it.
final class VaultRangeReaderTests: XCTestCase {

    private func makeChunkedFile() throws -> (url: URL, itemID: UUID, key: SymmetricKey, plaintext: Data) {
        let directory = try Fixture.makeTemporaryDirectory()
        let url = directory.appendingPathComponent("film.bin")
        let itemID = UUID()
        let key = SymmetricKey(size: .bits256)
        // Six chunks with an odd tail, so ranges cross boundaries.
        let plaintext = Data((0..<(6 * VaultFileFormat.defaultChunkSize + 1_234)).map { UInt8(($0 * 7) % 251) })
        let writer = try ChunkedFileWriter(url: url, itemID: itemID, masterKey: key)
        var offset = 0
        let chunk = VaultFileFormat.defaultChunkSize
        while offset < plaintext.count {
            let end = min(offset + chunk, plaintext.count)
            try writer.append(plaintext.subdata(in: offset..<end))
            offset = end
        }
        try writer.finish()
        return (url, itemID, key, plaintext)
    }

    func testItReportsTheWholeLengthAndEveryChunk() throws {
        let (url, itemID, key, plaintext) = try makeChunkedFile()
        let reader = try VaultRangeReader(url: url, itemID: itemID, masterKey: key)
        XCTAssertEqual(reader.plaintextLength, Int64(plaintext.count))
        XCTAssertEqual(reader.chunkCount, 7)
    }

    func testRangesComeBackExactlyOutOfOrder() throws {
        let (url, itemID, key, plaintext) = try makeChunkedFile()
        let reader = try VaultRangeReader(url: url, itemID: itemID, masterKey: key)
        let chunk = VaultFileFormat.defaultChunkSize

        // The shape AVFoundation asks in: a header, then a jump to the end.
        let requests: [(Int64, Int)] = [
            (0, 4_096),
            (Int64(plaintext.count - 2_000), 2_000),
            (Int64(chunk) - 10, 20),                       // across a boundary
            (Int64(3 * chunk + 500), 3 * chunk),           // three chunks at once
            (Int64(plaintext.count - 1), 1)
        ]
        for (offset, length) in requests {
            let got = try reader.read(offset: offset, length: length)
            let expectedEnd = min(Int(offset) + length, plaintext.count)
            XCTAssertEqual(got, plaintext.subdata(in: Int(offset)..<expectedEnd),
                           "range \(offset)+\(length) has to be exact")
        }
    }

    func testAPastTheEndRequestIsClampedNotFailed() throws {
        let (url, itemID, key, plaintext) = try makeChunkedFile()
        let reader = try VaultRangeReader(url: url, itemID: itemID, masterKey: key)
        let got = try reader.read(offset: Int64(plaintext.count - 10), length: 5_000)
        XCTAssertEqual(got.count, 10)
        XCTAssertThrowsError(try reader.read(offset: Int64(plaintext.count) + 1, length: 10))
    }

    func testAWrongKeyIsRefusedBeforeAnyPayloadIsServed() throws {
        let (url, itemID, _, _) = try makeChunkedFile()
        XCTAssertThrowsError(try VaultRangeReader(url: url,
                                                  itemID: itemID,
                                                  masterKey: SymmetricKey(size: .bits256))) { error in
            XCTAssertEqual(error as? VaultRangeReader.RangeError, .corrupt)
        }
    }

    /// Version 1 files are one envelope and cannot be range read; the app has to
    /// keep its old whole-file path for them, so this is a named refusal rather
    /// than a crash.
    func testALegacyFileSaysSoInsteadOfFailingObscurely() throws {
        let directory = try Fixture.makeTemporaryDirectory()
        let url = directory.appendingPathComponent("legacy.bin")
        let key = SymmetricKey(size: .bits256)
        let itemID = UUID()
        let envelope = try VaultCipher().seal(Data("old format".utf8),
                                              using: key,
                                              authenticating: VaultFileFormat.keyAAD(itemID: itemID))
        try envelope.write(to: url)
        XCTAssertThrowsError(try VaultRangeReader(url: url, itemID: itemID, masterKey: key)) { error in
            XCTAssertEqual(error as? VaultRangeReader.RangeError, .legacyFormat)
        }
    }
}
