import XCTest
@testable import VaultCore

final class IncrementalIndexTests: XCTestCase {

    private struct Item: Equatable {
        var id: UUID
        var name: String
    }

    private struct Entry: Equatable {
        var item: Item
        var text: String
    }

    private func merge(existing: [Entry], items: [Item], made: inout Int) -> [Entry] {
        IncrementalIndex.merge(existing: existing,
                               items: items,
                               key: { $0.id },
                               entryKey: { $0.item.id },
                               entryItem: { $0.item },
                               make: { item in
                                   made += 1
                                   return Entry(item: item, text: "built:" + item.name)
                               })
    }

    func testNothingChangedSoNothingIsPrepared() {
        let a = Item(id: UUID(), name: "a")
        let b = Item(id: UUID(), name: "b")
        let existing = [Entry(item: a, text: "built:a"), Entry(item: b, text: "built:b")]
        var made = 0
        let merged = merge(existing: existing, items: [a, b], made: &made)
        XCTAssertEqual(made, 0)
        XCTAssertEqual(merged.map(\.text), ["built:a", "built:b"])
    }

    func testAnImportPreparesOnlyTheNewItem() {
        let a = Item(id: UUID(), name: "a")
        let fresh = Item(id: UUID(), name: "new")
        let existing = [Entry(item: a, text: "built:a")]
        var made = 0
        let merged = merge(existing: existing, items: [fresh, a], made: &made)
        XCTAssertEqual(made, 1, "one new item, one prepare")
        XCTAssertEqual(merged.map(\.text), ["built:new", "built:a"])
    }

    func testARenamedItemIsPreparedAgain() {
        let a = Item(id: UUID(), name: "a")
        let renamed = Item(id: a.id, name: "renamed")
        let existing = [Entry(item: a, text: "built:a")]
        var made = 0
        let merged = merge(existing: existing, items: [renamed], made: &made)
        XCTAssertEqual(made, 1)
        XCTAssertEqual(merged.first?.text, "built:renamed")
    }

    func testADeletedItemLeavesTheIndex() {
        let a = Item(id: UUID(), name: "a")
        let b = Item(id: UUID(), name: "b")
        let existing = [Entry(item: a, text: "built:a"), Entry(item: b, text: "built:b")]
        var made = 0
        let merged = merge(existing: existing, items: [b], made: &made)
        XCTAssertEqual(made, 0)
        XCTAssertEqual(merged.map(\.text), ["built:b"])
    }
}
