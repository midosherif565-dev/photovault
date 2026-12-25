import XCTest
#if canImport(UIKit)
import UIKit
@testable import PhotoVault
import VaultCore

/// The suite used to compile the app and never run a line of it: the test
/// bundle only ever linked VaultCore. This one touches the app for real, so a
/// crash on the very first screen fails the build instead of reaching the phone.
final class AppSmokeTests: XCTestCase {

    @MainActor
    func testTheAppModelStartsAndBootstraps() async throws {
        let model = AppModel()
        XCTAssertFalse(model.isReady)
        await model.bootstrap()
        // isReady means bootstrap reached the end without throwing. The failure
        // string is not asserted here: in a test host the Keychain may refuse
        // the passcode item (a simulator has no device passcode), which is a
        // property of the environment, not of the app.
        XCTAssertTrue(model.isReady, "bootstrap has to finish and say so")
        XCTAssertTrue(model.lockState == .locked || model.lockState == .needsPasscode,
                      "the app has to come up locked, never open")
        XCTAssertTrue(model.items.isEmpty)
    }

    @MainActor
    func testMonthSectionsSplitOnTheYearBoundary() {
        var components = DateComponents()
        components.year = 2025
        components.month = 12
        components.day = 31
        components.hour = 12
        let december = Calendar.current.date(from: components) ?? Date()

        components.year = 2026
        components.month = 1
        components.day = 1
        let january = Calendar.current.date(from: components) ?? Date()

        let items = [VaultItem(kind: .photo, capturedAt: december, importedAt: december,
                               originalFilename: "a", byteSize: 1, mediaFilename: "a.bin"),
                     VaultItem(kind: .photo, capturedAt: january, importedAt: january,
                               originalFilename: "b", byteSize: 1, mediaFilename: "b.bin")]

        let sections = AppModel.makeSections(items)
        XCTAssertEqual(sections.count, 2)
        XCTAssertEqual(sections.first?.items.first?.capturedAt, january,
                       "the newest month comes first")
        XCTAssertEqual(sections.last?.items.first?.capturedAt, december)
    }

    @MainActor
    func testClearingTheThumbnailCacheEmptiesIt() {
        let loader = ThumbnailLoader()
        loader.clear()
        XCTAssertNil(loader.cached(UUID()))
    }
}
#endif
