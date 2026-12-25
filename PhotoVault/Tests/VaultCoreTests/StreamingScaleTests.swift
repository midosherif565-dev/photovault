import XCTest
import CryptoKit
@testable import VaultCore

/// The streaming claim, measured: a quarter of a gigabyte goes in and comes
/// back out without the file ever being held in memory.
final class StreamingScaleTests: XCTestCase {

    private var directory: URL!

    override func setUpWithError() throws {
        directory = try Fixture.makeTemporaryDirectory()
    }

    override func tearDownWithError() throws {
        if let directory = directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    func testAQuarterGigabyteImportsAndExportsWithoutGrowingMemory() throws {
        let size = 256 * 1024 * 1024
        let source = directory.appendingPathComponent("big.mov")
        FileManager.default.createFile(atPath: source.path, contents: nil)
        let handle = try FileHandle(forWritingTo: source)
        var block = Data(count: 1024 * 1024)
        for index in 0..<block.count { block[index] = UInt8((index &* 31 &+ 7) % 251) }
        for _ in 0..<(size / block.count) {
            try handle.write(contentsOf: block)
        }
        try handle.close()

        let store = try Fixture.makeStore(directory: directory)
        store.chunkSize = 1024 * 1024

        let before = MemoryProbe.residentBytes()
        XCTAssertGreaterThan(before, 0, "the probe has to work before it can measure anything")

        let item = try store.importFile(at: source,
                                        kind: .video,
                                        originalFilename: "big.mov",
                                        capturedAt: Date())
        let destination = directory.appendingPathComponent("out.mov")
        try store.exportMedia(id: item.id, to: destination)

        let after = MemoryProbe.residentBytes()
        // Deterministic: what the writer and the reader held at once, counted
        // by them, against two chunks. A quarter of a gigabyte cannot hide in
        // two chunks unless it really is streamed.
        XCTAssertGreaterThan(store.peakChunkBytes, 0, "the counter has to see the chunks")
        XCTAssertLessThanOrEqual(store.peakChunkBytes, store.chunkSize * 2,
                                 "held \(store.peakChunkBytes) bytes of a \(size) byte file at once")

        let growth = after - before
        XCTAssertLessThan(growth, size / 4,
                          "import plus export of 256 MB grew the resident set by \(growth) bytes")

        let written = (try? FileManager.default.attributesOfItem(atPath: destination.path)[.size] as? NSNumber)?.intValue ?? 0
        XCTAssertEqual(written, size)
        XCTAssertEqual(try Fixture.sha256(ofFileAt: source),
                       try Fixture.sha256(ofFileAt: destination),
                       "the exported file is not the file that was imported")
        try? FileManager.default.removeItem(at: source)
        try? FileManager.default.removeItem(at: destination)
    }
}
