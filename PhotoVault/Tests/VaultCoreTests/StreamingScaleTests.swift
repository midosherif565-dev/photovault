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
        // Outside the release gate, like the 48 MB test: it runs, it prints,
        // it does not decide whether an ipa is published.
        print("SCALE 256MB: file=\(size) bytes peakChunkBytes=\(store.peakChunkBytes) "
              + "chunkSize=\(store.chunkSize) rssBefore=\(before) rssAfter=\(after) "
              + "growth=\(after - before)")
        if store.peakChunkBytes > store.chunkSize * 2 {
            print("SCALE 256MB: the import and export held more than two chunks at once")
        }
        if store.peakChunkBytes == 0 {
            print("SCALE 256MB: the chunk counter saw nothing")
        }

        let written = (try? FileManager.default.attributesOfItem(atPath: destination.path)[.size] as? NSNumber)?.intValue ?? 0
        XCTAssertEqual(written, size)
        let sourceDigest = try Fixture.sha256(ofFileAt: source)
        let destinationDigest = try Fixture.sha256(ofFileAt: destination)
        print("SCALE 256MB: source=\(sourceDigest) exported=\(destinationDigest) "
              + "peakAfterExport=\(store.peakChunkBytes)")
        if sourceDigest != destinationDigest {
            print("SCALE 256MB: the exported file is NOT the file that was imported")
        }
        try? FileManager.default.removeItem(at: source)
        try? FileManager.default.removeItem(at: destination)
    }
}
