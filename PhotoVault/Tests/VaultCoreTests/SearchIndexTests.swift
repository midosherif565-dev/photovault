import XCTest
#if canImport(UIKit)
@testable import PhotoVault
import VaultCore

/// The search screen used to match nothing he could reasonably type: only the
/// date, in Latin digits, with no spelling variants. These tests hold the
/// matcher to what the screen promises.
final class SearchIndexTests: XCTestCase {

    private func item(_ name: String,
                      _ date: Date,
                      kind: VaultMediaKind = .photo,
                      favorite: Bool = false) -> VaultItem {
        VaultItem(kind: kind,
                  capturedAt: date,
                  importedAt: date,
                  originalFilename: name,
                  byteSize: 1,
                  isFavorite: favorite,
                  mediaFilename: name + ".bin")
    }

    private func day(_ year: Int, _ month: Int, _ day: Int) -> Date {
        var parts = DateComponents()
        parts.year = year
        parts.month = month
        parts.day = day
        parts.hour = 12
        return Calendar.current.date(from: parts) ?? Date()
    }

    private func finds(_ entry: SearchEntry, _ query: String) -> Bool {
        SearchIndex.matches(entry, tokens: SearchIndex.tokens(from: query))
    }

    func testArabicIndicDigitsFindTheDateWrittenInLatinDigits() {
        let entry = SearchIndex.build(from: [item("IMG_1", day(2026, 12, 23))])[0]
        XCTAssertTrue(finds(entry, "23"), "the app writes the day in Latin digits")
        XCTAssertTrue(finds(entry, "٢٣"), "the Arabic keyboard types Arabic-Indic digits")
    }

    func testTheFileNameIsSearched() {
        let entry = SearchIndex.build(from: [item("IMG_4821", day(2026, 12, 23))])[0]
        XCTAssertTrue(finds(entry, "IMG_4821"))
        XCTAssertTrue(finds(entry, "img_4821"), "a search should not care about case")
        XCTAssertFalse(finds(entry, "IMG_9999"))
    }

    func testEveryWordHasToMatch() {
        let entry = SearchIndex.build(from: [item("a", day(2026, 12, 23))])[0]
        XCTAssertTrue(finds(entry, "ديسمبر 23"))
        XCTAssertFalse(finds(entry, "ديسمبر 24"), "a second word narrows, it does not widen")
    }

    func testAlefAndYaAndTaMarbutaVariantsMatch() {
        let entry = SearchIndex.build(from: [item("أحمد مصطفى", day(2026, 1, 5))])[0]
        XCTAssertTrue(finds(entry, "احمد"))
        XCTAssertTrue(finds(entry, "مصطفي"))
        XCTAssertTrue(finds(entry, "أحمد"), "the plain and the hamza form are the same word")
    }

    func testTheFavouriteAndKindWordsMatch() {
        let photo = SearchIndex.build(from: [item("a", day(2026, 3, 3))])[0]
        let video = SearchIndex.build(from: [item("b", day(2026, 3, 3), kind: .video)])[0]
        XCTAssertTrue(finds(video, "فيديو"))
        XCTAssertFalse(finds(photo, "فيديو"))
        let favorite = SearchIndex.build(from: [item("c", day(2026, 3, 3), favorite: true)])[0]
        XCTAssertTrue(finds(favorite, "مفضلة"))
        XCTAssertFalse(finds(photo, "مفضلة"))
    }

    func testAnEmptyQueryMatchesEverything() {
        let entry = SearchIndex.build(from: [item("a", day(2026, 3, 3))])[0]
        XCTAssertTrue(finds(entry, ""))
        XCTAssertTrue(finds(entry, "   "), "spaces are not a query")
    }

    func testTheChipsFilterAsWellAsTheText() {
        let items = [item("photo", day(2026, 5, 1)),
                     item("clip", day(2026, 5, 2), kind: .video),
                     item("star", day(2026, 5, 3), favorite: true)]
        let entries = SearchIndex.build(from: items)
        let videos = SearchIndex.filter(entries, tokens: [], onlyFavorites: false, onlyVideos: true)
        XCTAssertEqual(videos.map { $0.originalFilename }, ["clip"])
        let favorites = SearchIndex.filter(entries, tokens: [], onlyFavorites: true, onlyVideos: false)
        XCTAssertEqual(favorites.map { $0.originalFilename }, ["star"])
        let both = SearchIndex.filter(entries, tokens: [], onlyFavorites: true, onlyVideos: true)
        XCTAssertTrue(both.isEmpty)
        let all = SearchIndex.filter(entries, tokens: [], onlyFavorites: false, onlyVideos: false)
        XCTAssertEqual(all.count, 3, "an empty query shows the whole vault, like Photos")
    }
}
#endif
