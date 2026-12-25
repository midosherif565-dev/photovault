import XCTest
@testable import VaultCore

/// The rules the system viewer leans on: what the decrypted copy is called, and
/// which page it opens on. Both fail quietly when they are wrong, so both are
/// pinned here.
final class PreviewExportTests: XCTestCase {

    private func item(_ name: String, kind: VaultMediaKind = .photo) -> VaultItem {
        VaultItem(kind: kind,
                  capturedAt: Date(timeIntervalSince1970: 1_700_000_000),
                  importedAt: Date(timeIntervalSince1970: 1_700_000_000),
                  originalFilename: name,
                  byteSize: 1,
                  mediaFilename: UUID().uuidString + ".bin")
    }

    // MARK: - Extension

    func testAPhotoKeepsItsOwnExtension() {
        XCTAssertEqual(PreviewExport.fileExtension(for: item("IMG_0001.HEIC")), "heic")
        XCTAssertEqual(PreviewExport.fileExtension(for: item("IMG_0002.jpeg")), "jpeg")
        XCTAssertEqual(PreviewExport.fileExtension(for: item("IMG_0003.PNG")), "png")
    }

    func testAVideoKeepsItsOwnExtension() {
        XCTAssertEqual(PreviewExport.fileExtension(for: item("clip.MP4", kind: .video)), "mp4")
        XCTAssertEqual(PreviewExport.fileExtension(for: item("clip.mov", kind: .video)), "mov")
    }

    func testANameWithNoExtensionFallsBackToTheType() {
        XCTAssertEqual(PreviewExport.fileExtension(for: item("IMG_0004")), "jpg")
        XCTAssertEqual(PreviewExport.fileExtension(for: item("clip", kind: .video)), "mov")
    }

    func testAnExtensionThatIsNotPlainLettersIsRefused() {
        // A name from outside the app can carry a path or a dot in the
        // extension. Neither may reach the file the viewer writes.
        XCTAssertEqual(PreviewExport.fileExtension(for: item("photo.jp/g")), "jpg")
        XCTAssertEqual(PreviewExport.fileExtension(for: item("photo.tar.gz", kind: .video)), "mov")
        XCTAssertEqual(PreviewExport.fileExtension(for: item("photo.")), "jpg")
    }

    func testAnAbsurdlyLongExtensionIsRefused() {
        XCTAssertEqual(PreviewExport.fileExtension(for: item("photo.thisisnotanextension")), "jpg")
    }

    // MARK: - Prefetch order

    func testThePageAfterTheSwipeIsWrittenFirst() {
        XCTAssertEqual(PreviewExport.prefetchOrder(direction: 1), [0, 1, -1, 2, -2, 3, -3])
        XCTAssertEqual(PreviewExport.prefetchOrder(direction: -1), [0, -1, 1, -2, 2, -3, 3])
    }

    func testNoDirectionCountsAsForward() {
        XCTAssertEqual(PreviewExport.prefetchOrder(direction: 0), [0, 1, -1, 2, -2, 3, -3])
    }

    // MARK: - Start page

    private var pages: [VaultItem] {
        [item("a.jpg"), item("b.jpg"), item("c.jpg")]
    }

    func testTheViewerOpensOnThePageThatWasTapped() {
        let all = pages
        XCTAssertEqual(PreviewExport.startIndex(of: all[1].id, in: all), 1)
        XCTAssertEqual(PreviewExport.startIndex(of: all[2].id, in: all), 2)
    }

    func testAPageThatIsGoneOpensOnThePlaceItUsedToHold() {
        let all = pages
        let missing = UUID()
        XCTAssertEqual(PreviewExport.startIndex(of: missing, in: all, preferred: 2), 2)
        XCTAssertEqual(PreviewExport.startIndex(of: nil, in: all, preferred: 1), 1)
    }

    func testThePlaceIsKeptInsideTheStrip() {
        let all = pages
        XCTAssertEqual(PreviewExport.startIndex(of: UUID(), in: all, preferred: 9), 2)
        XCTAssertEqual(PreviewExport.startIndex(of: UUID(), in: all, preferred: -4), 0)
    }

    func testAnEmptyStripStillAnswersWithAPageNumber() {
        XCTAssertEqual(PreviewExport.startIndex(of: UUID(), in: [], preferred: 3), 0)
    }
}
