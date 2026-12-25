import Foundation

/// Rebuilding an index from scratch after every import is a full pass over the
/// library for one new photo. This keeps the entries that are still valid and
/// prepares only the new or changed ones, in the order the caller wants.
public enum IncrementalIndex {

    /// - Parameters:
    ///   - existing: the entries already prepared.
    ///   - items: the new list, in display order.
    ///   - key: the identity of an item.
    ///   - entryKey: the identity an entry was prepared for.
    ///   - entryItem: the item an entry describes, so a changed item is rebuilt.
    ///   - make: prepares one entry.
    public static func merge<Item: Equatable, Entry>(
        existing: [Entry],
        items: [Item],
        key: (Item) -> UUID,
        entryKey: (Entry) -> UUID,
        entryItem: (Entry) -> Item,
        make: (Item) -> Entry
    ) -> [Entry] {
        var reusable: [UUID: Entry] = [:]
        reusable.reserveCapacity(existing.count)
        for entry in existing {
            reusable[entryKey(entry)] = entry
        }
        var out: [Entry] = []
        out.reserveCapacity(items.count)
        for item in items {
            if let kept = reusable[key(item)], entryItem(kept) == item {
                out.append(kept)
            } else {
                out.append(make(item))
            }
        }
        return out
    }
}
