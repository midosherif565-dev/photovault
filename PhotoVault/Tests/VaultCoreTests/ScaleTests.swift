import XCTest
import CryptoKit
@testable import VaultCore

/// The tests that would have caught the 40 GB problems: a library of thousands
/// of items, and a file far bigger than memory.
final class ScaleTests: XCTestCase {

    private var directory: URL!

    override func setUpWithError() throws {
        directory = try Fixture.makeTemporaryDirectory()
    }

    override func tearDownWithError() throws {
        if let directory = directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    func testFiveThousandItemsStayCheapToWrite() throws {
        let store = try Fixture.makeStore(directory: directory)
        let payload = Fixture.pngData()

        let started = Date()
        for position in 0..<5_000 {
            try store.importMedia(payload,
                                  kind: .photo,
                                  originalFilename: "IMG_\(position).png",
                                  capturedAt: Date(timeIntervalSince1970: 1_600_000_000 + Double(position)),
                                  sourceIdentifier: "library-\(position)")
        }
        let elapsed = Date().timeIntervalSince(started)

        XCTAssertEqual(store.items().count, 5_000)
        XCTAssertLessThan(elapsed, 120,
                          "5,000 imports took \(Int(elapsed)) seconds")

        let written = store.index.totalBytesWritten
        XCTAssertLessThan(written, 20 * 1024 * 1024,
                          "the index wrote \(written) bytes for 5,000 items")
        XCTAssertGreaterThan(store.index.compactionCount, 0)

        // and it all still loads
        let reopened = try VaultIndex(fileURL: store.paths.indexFile)
        XCTAssertEqual(reopened.count, 5_000)
    }

    func testAFortyEightMegabyteImportNeverSitsInMemory() throws {
        let store = try Fixture.makeStore(directory: directory)
        let megabytes = 48
        let size = megabytes * 1024 * 1024

        // Build the source file in pieces so the fixture itself is not the
        // thing that allocates.
        let sourceURL = directory.appendingPathComponent("big.mov")
        FileManager.default.createFile(atPath: sourceURL.path, contents: nil)
        let handle = try FileHandle(forWritingTo: sourceURL)
        let block = Data(repeating: 0x5A, count: 1024 * 1024)
        for _ in 0..<megabytes {
            try handle.write(contentsOf: block)
        }
        try handle.close()

        let before = MemoryProbe.residentBytes()
        let item = try store.importFile(at: sourceURL,
                                        kind: .video,
                                        originalFilename: "big.mov",
                                        capturedAt: Date())
        let after = MemoryProbe.residentBytes()
        XCTAssertEqual(item.byteSize, size)

        // The deterministic check: what the writer and reader actually held at
        // once, counted by them. Two chunks is the ceiling whatever the file
        // weighs, and a reader that pulls the whole file in blows past it
        // immediately instead of depending on how a simulator reports memory.
        XCTAssertGreaterThan(store.peakChunkBytes, 0, "the counter has to see the chunks")
        XCTAssertLessThanOrEqual(store.peakChunkBytes, store.chunkSize * 2,
                                 "import held \(store.peakChunkBytes) bytes of a \(size) byte file at once")

        let growth = max(0, after - before)
        XCTAssertGreaterThan(before, 0, "the memory probe has to work before it can measure")
        XCTAssertLessThan(growth, size / 2,
                          "importing \(megabytes) MB grew memory by \(growth / 1024 / 1024) MB")

        // exporting is streaming too
        let exported = directory.appendingPathComponent("exported.mov")
        try store.exportMedia(id: item.id, to: exported)
        let exportedSize = (try FileManager.default.attributesOfItem(atPath: exported.path)[.size] as? NSNumber)?.intValue
        XCTAssertEqual(exportedSize, size)

        // And the bytes that came back are the bytes that went in.
        XCTAssertEqual(try Fixture.sha256(ofFileAt: sourceURL),
                       try Fixture.sha256(ofFileAt: exported),
                       "the exported file is not the file that was imported")
        XCTAssertLessThanOrEqual(store.peakChunkBytes, store.chunkSize * 2,
                                 "export held \(store.peakChunkBytes) bytes at once")
    }
}
