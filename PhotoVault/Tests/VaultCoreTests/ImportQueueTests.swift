import XCTest
@testable import VaultCore

final class ImportQueueTests: XCTestCase {

    private func queue() throws -> ImportQueue {
        let directory = try Fixture.makeTemporaryDirectory()
        return ImportQueue(fileURL: directory.appendingPathComponent("import-queue.json"))
    }

    func testTheQueueSurvivesAndResumesAtTheItemItStoppedAt() throws {
        let queue = try queue()
        let entries = (0..<4).map { index in
            ImportQueueEntry(sourcePath: "/tmp/file\(index).jpg",
                             kind: .photo,
                             originalFilename: "file\(index).jpg",
                             libraryIdentifier: "lib-\(index)")
        }
        try queue.enqueue(entries)
        XCTAssertEqual(queue.count, 4)

        // Two land, then the app is killed.
        try queue.complete(entries[0].id)
        try queue.complete(entries[1].id)

        let reopened = ImportQueue(fileURL: queue.fileURLForTests)
        XCTAssertEqual(reopened.remaining().map(\.id), [entries[2].id, entries[3].id])
        XCTAssertEqual(reopened.next?.id, entries[2].id, "it resumes at the first one that did not land")
    }

    func testEnqueuingTheSameEntryTwiceDoesNotDuplicate() throws {
        let queue = try queue()
        let entry = ImportQueueEntry(sourcePath: "/tmp/a.jpg", kind: .photo, originalFilename: "a.jpg")
        try queue.enqueue([entry])
        try queue.enqueue([entry])
        XCTAssertEqual(queue.count, 1)
    }

    func testAFinishedItemLeavesTheQueueAndTheRestKeepsItsOrder() throws {
        let queue = try queue()
        let first = ImportQueueEntry(sourcePath: "/tmp/a.jpg", kind: .photo, originalFilename: "a.jpg")
        let second = ImportQueueEntry(sourcePath: "/tmp/b.jpg", kind: .photo, originalFilename: "b.jpg")
        try queue.enqueue([first, second])
        try queue.complete(first.id)
        XCTAssertEqual(queue.remaining().map(\.id), [second.id])

        // Picking the same photo again is a new job with a new id, so the queue
        // takes it; what stops a second copy in the vault is the importer's own
        // duplicate check on the library identifier, not the queue.
        try queue.enqueue([ImportQueueEntry(sourcePath: "/tmp/a.jpg",
                                            kind: .photo,
                                            originalFilename: "a.jpg")])
        XCTAssertEqual(queue.remaining().count, 2)
        XCTAssertEqual(queue.next?.id, second.id)
    }

    func testTheRehearsalActuallyRestoresAndSaysSo() throws {
        let result = try ArchiveRehearsal.run(iterations: 1_000)
        XCTAssertTrue(result.passed, "a rehearsal that does not pass is the whole point of running it")
        XCTAssertEqual(result.itemCount, 3)
        XCTAssertNil(result.failure)
        XCTAssertGreaterThan(result.archiveBytes, 0)
    }
}
