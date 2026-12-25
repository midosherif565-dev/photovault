import Foundation
import VaultCore

/// One item plus the text it can be found by.
struct SearchEntry {
    let item: VaultItem
    let haystack: String
}

/// Prepares the vault for search, and matches against what it prepared.
///
/// Three things this replaces. The old screen built a date string for every
/// item inside `body`, so each keystroke did two `Calendar` lookups per photo on
/// the main thread. It only ever looked at the date, so a file name never
/// matched. And a number typed on the Arabic keyboard (٢٣) never matched the
/// Latin digits the app writes (23), so a date search could come back empty
/// even though the photo was there.
enum SearchIndex {

    // MARK: - Building

    /// The text one item answers to: its file name, its date in the words the
    /// screen shows, what kind it is, and whether it is a favourite.
    static func haystack(for item: VaultItem) -> String {
        var parts = [item.originalFilename]
        parts.append(Format.monthTitle(item.capturedAt))    // "ديسمبر 2026"
        parts.append(Format.dayTitle(item.capturedAt))      // "الثلاثاء 23 ديسمبر"
        parts.append(Format.relativeDay(item.capturedAt))   // "النهاردة" / "امبارح"
        parts.append(item.kind == .video ? "فيديو فيديوهات" : "صورة صور")
        if item.isFavorite { parts.append("مفضلة مفضل") }
        return normalize(parts.joined(separator: " "))
    }

    /// Runs once per change of the vault, off the main thread, instead of once
    /// per keystroke on it.
    static func build(from items: [VaultItem]) -> [SearchEntry] {
        items.map { SearchEntry(item: $0, haystack: haystack(for: $0)) }
    }

    /// After an import, only the new items are prepared: the rest of the index
    /// is still correct, and rebuilding it is a full pass for one photo.
    static func merge(existing: [SearchEntry], with items: [VaultItem]) -> [SearchEntry] {
        IncrementalIndex.merge(existing: existing,
                               items: items,
                               key: { $0.id },
                               entryKey: { $0.item.id },
                               entryItem: { $0.item },
                               make: { SearchEntry(item: $0, haystack: haystack(for: $0)) })
    }

    // MARK: - Matching

    /// Every word has to match, so "ديسمبر 23" narrows the list instead of
    /// widening it.
    static func matches(_ entry: SearchEntry, tokens: [String]) -> Bool {
        for token in tokens where !entry.haystack.contains(token) { return false }
        return true
    }

    static func tokens(from query: String) -> [String] {
        normalize(query).split(separator: " ").map(String.init)
    }

    static func filter(_ entries: [SearchEntry],
                       tokens: [String],
                       onlyFavorites: Bool,
                       onlyVideos: Bool) -> [VaultItem] {
        var out: [VaultItem] = []
        out.reserveCapacity(entries.count)
        for entry in entries {
            if onlyFavorites && !entry.item.isFavorite { continue }
            if onlyVideos && entry.item.kind != .video { continue }
            if !matches(entry, tokens: tokens) { continue }
            out.append(entry.item)
        }
        return out
    }

    // MARK: - Normalizing

    /// Folds the differences an Arabic keyboard can produce: Arabic-Indic
    /// digits to the Latin ones the app writes, أ/إ/آ to ا, ى to ي, ة to ه, and
    /// tatweel and harakat dropped. Both sides of a match go through here, so
    /// what he types and what the app wrote end up spelled the same way.
    static func normalize(_ text: String) -> String {
        var out = String.UnicodeScalarView()
        out.reserveCapacity(text.unicodeScalars.count)
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x0660...0x0669:
                out.append(UnicodeScalar(scalar.value - 0x0660 + 0x30) ?? scalar)
            case 0x06F0...0x06F9:
                out.append(UnicodeScalar(scalar.value - 0x06F0 + 0x30) ?? scalar)
            case 0x0640, 0x0670, 0x064B...0x065F, 0x06D6...0x06ED:
                break                                        // tatweel, harakat
            case 0x0622, 0x0623, 0x0625, 0x0671:
                out.append(UnicodeScalar(0x0627 as UInt32)!)           // ا
            case 0x0649, 0x0626:
                out.append(UnicodeScalar(0x064A as UInt32)!)           // ي
            case 0x0629:
                out.append(UnicodeScalar(0x0647 as UInt32)!)           // ه
            case 0x0624:
                out.append(UnicodeScalar(0x0648 as UInt32)!)           // و
            default:
                out.append(scalar)
            }
        }
        let words = String(out)
            .lowercased()
            .split(whereSeparator: { $0.isWhitespace })
            .map { word -> Substring in
                // "المفضلة" in the hint matched nothing because the index
                // holds "مفضلة". Both sides lose the article, so the match is
                // still exact.
                if word.count > 3, word.hasPrefix("ال") {
                    return word.dropFirst(2)
                }
                return word
            }
        return words.joined(separator: " ")
    }
}
