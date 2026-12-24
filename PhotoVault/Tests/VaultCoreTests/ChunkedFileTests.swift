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
        let url = try write(chunk + chunk, id: id)
        let onDisk = try Data(contentsOf: url)
        let headerLength = onDisk.count - (2 * (4096 + VaultFileFormat.tagLength))
        let firstChunk = onDisk.subdata(in: headerLength..<(headerLength + 4096 + VaultFileFormat.tagLength))
        let secondChunk = onDisk.subdata(in: (headerLength + 4096 + VaultFileFormat.tagLength)..<onDisk.count)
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

    func testTamperingWithAChunkStopsTheRead() throws {
        let id = UUID()
        let payload = Fixture.sampleBytes(2 * 1024 * 1024)
        let url = try write(payload, id: id)

        var onDisk = try Data(contentsOf: url)
        let last = onDisk.index(before: onDisk.endIndex)
        onDisk[last] = onDisk[last] ^ 0xFF
        try onDisk.write(to: url)

        XCTAssertThrowsError(try readAll(url, id: id))
    }

    func testAnEmptyPayloadWritesNoChunks() throws {
        let id = UUID()
        let url = try write(Data(), id: id)
        XCTAssertEqual(try readAll(url, id: id), Data())
    }
}
