import XCTest
import CryptoKit
@testable import VaultCore

/// The version 2 envelope: a content key per file, a chunk at a time.
final class ChunkedFileTests: XCTestCase {

    private var directory: URL!
    private let masterKey = SymmetricKey(size: .bits256)

    override func setUpWithError() throws {
        directory = try Fixture.makeTemporaryDirectory()
    }

    override func tearDownWithError() throws {
        if let directory = directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func write(_ payload: Data, id: UUID, chunkSize: Int = 1024 * 1024) throws -> URL {
        let url = directory.appendingPathComponent(id.uuidString + ".bin")
        let writer = try ChunkedFileWriter(url: url, itemID: id, masterKey: masterKey)
        var offset = 0
        while offset < payload.count {
            let end = min(offset + chunkSize, payload.count)
            try writer.append(payload.subdata(in: offset..<end))
            offset = end
        }
        try writer.finish()
        return url
    }

    private func readAll(_ url: URL, id: UUID) throws -> Data {
        let reader = try ChunkedFileReader(url: url, itemID: id, masterKey: masterKey)
        defer { reader.close() }
        var output = Data()
        while let chunk = try reader.nextChunk() {
            output.append(chunk)
        }
        return output
    }

    func testAFileLargerThanTwoChunksComesBackExactly() throws {
        let id = UUID()
        let payload = Fixture.sampleBytes(2 * 1024 * 1024 + 12_345)
        let url = try write(payload, id: id)

        XCTAssertEqual(try readAll(url, id: id), payload)
        XCTAssertEqual(try VaultFileFormat.version(ofFileAt: url), VaultFileFormat.chunkedVersion)
    }

    func testTheFileOnDiskDoesNotContainTheFirstChunk() throws {
        let id = UUID()
        let payload = Fixture.sampleBytes(3 * 1024 * 1024)
        let url = try write(payload, id: id)
        let onDisk = try Data(contentsOf: url)
        XCTAssertNil(onDisk.range(of: payload.prefix(1024)),
                     "the first kilobyte of the file is readable on disk")
    }

    func testEveryChunkGetsItsOwnNonce() throws {
        let prefix = Data(repeating: 9, count: VaultFileFormat.noncePrefixLength)
        let first = try VaultFileFormat.nonce(prefix: prefix, counter: 0)
        let second = try VaultFileFormat.nonce(prefix: prefix, counter: 1)
        let firstBytes = first.withUnsafeBytes { Data($0) }
        let secondBytes = second.withUnsafeBytes { Data($0) }
        XCTAssertNotEqual(firstBytes, secondBytes)
    }

    func testIdenticalChunksEncryptToDifferentBytes() throws {
        let id = UUID()
        let chunk = Data(repeating: 0x41, count: 4096)
        let url = try write(chunk + chunk, id: id, chunkSize: 4096)
        let onDisk = try Data(contentsOf: url)

        // Walked exactly as the format is documented: version, nonce prefix,
        // the two byte wrapped key length, the wrapped key, then each chunk as
        // a four byte length followed by ciphertext and tag. The old version of
        // this test ignored the length fields, so it compared two windows that
        // were both shifted off the real chunk boundaries.
        var offset = 1 + VaultFileFormat.noncePrefixLength
        XCTAssertEqual(onDisk[0], VaultFileFormat.chunkedVersion)
        let wrappedLength = Int(onDisk[offset]) << 8 | Int(onDisk[offset + 1])
        offset += 2
        XCTAssertGreaterThan(wrappedLength, 0)
        offset += wrappedLength

        func readChunk(_ cursor: inout Int) -> Data {
            let length = Int(onDisk[cursor]) << 24 | Int(onDisk[cursor + 1]) << 16
                | Int(onDisk[cursor + 2]) << 8 | Int(onDisk[cursor + 3])
            cursor += 4
            let body = onDisk.subdata(in: cursor..<(cursor + length))
            cursor += length
            return body
        }

        let firstChunk = readChunk(&offset)
        let secondChunk = readChunk(&offset)
        XCTAssertEqual(offset, onDisk.count, "the layout has to account for every byte in the file")
        XCTAssertEqual(firstChunk.count, 4096 + VaultFileFormat.tagLength)
        XCTAssertNotEqual(firstChunk, secondChunk)
    }

    func testAFileWrittenForOneItemWillNotOpenAsAnother() throws {
        let payload = Fixture.sampleBytes(2048)
        let url = try write(payload, id: UUID())
        assertThrows(try self.readAll(url, id: UUID())) { error in
            XCTAssertEqual(error as? VaultFileError, .keyUnwrapFailed)
        }
    }

    func testTheWrongMasterKeyCannotUnwrapTheContentKey() throws {
        let id = UUID()
        let url = try write(Fixture.sampleBytes(2048), id: id)
        assertThrows(try ChunkedFileReader(url: url, itemID: id, masterKey: SymmetricKey(size: .bits256))) { error in
            XCTAssertEqual(error as? VaultFileError, .keyUnwrapFailed)
        }
    }

    func testTamperingWithAChunkLengthInTheMiddleIsACorruptChunk() throws {
        let id = UUID()
        // Three chunks, so the field being damaged belongs to the middle one
        // and the read has to fail on the layout, not on a bad tag at the end.
        let payload = Fixture.sampleBytes(3 * 1024 * 1024)
        let url = try write(payload, id: id)

        var onDisk = try Data(contentsOf: url)
        var offset = 1 + VaultFileFormat.noncePrefixLength
        let wrappedLength = Int(onDisk[offset]) << 8 | Int(onDisk[offset + 1])
        offset += 2 + wrappedLength
        let firstLength = Int(onDisk[offset]) << 24 | Int(onDisk[offset + 1]) << 16
            | Int(onDisk[offset + 2]) << 8 | Int(onDisk[offset + 3])
        let secondLengthOffset = offset + 4 + firstLength
        // A length far past the end of the file.
        onDisk[secondLengthOffset] = 0x7F
        onDisk[secondLengthOffset + 1] = 0xFF
        try onDisk.write(to: url)

        assertThrows(try readAll(url, id: id)) { error in
            XCTAssertEqual(error as? VaultFileError, .corruptChunk)
        }
    }

    func testAnEmptyPayloadWritesNoChunks() throws {
        let id = UUID()
        let url = try write(Data(), id: id)
        XCTAssertEqual(try readAll(url, id: id), Data())
    }
}

