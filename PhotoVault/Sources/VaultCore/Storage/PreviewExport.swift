import Foundation

/// The two decisions that go with writing a decrypted page out for the system
/// viewer.
///
/// QuickLook and the video player can only open a file on disk, so a page has to
/// exist in the clear before it can be shown. What to name that file, and which
/// page the viewer opens on, are the parts of that worth holding still: both are
/// wrong quietly, one as a broken preview and the other as the wrong picture.
public enum PreviewExport {

    /// What QuickLook can draw. A copy named with anything else is a black
    /// rectangle with no explanation.
    private static let photoTypes: Set<String> = [
        "jpg", "jpeg", "png", "heic", "heif", "gif", "webp", "tiff", "tif", "bmp", "dng", "avif"
    ]
    private static let videoTypes: Set<String> = [
        "mov", "mp4", "m4v", "qt", "3gp", "avi"
    ]

    /// The extension the decrypted copy carries.
    ///
    /// It has to be the item's own type: HEIC bytes named .jpg show up as a
    /// broken picture, and an mp4 named .mov loses its player. A name that is
    /// not one of the types QuickLook can show falls back to the usual one for
    /// the item's kind, so a filename that came from outside the app can never
    /// steer the write to something the viewer cannot open.
    public static func fileExtension(for item: VaultItem) -> String {
        let raw = (item.originalFilename as NSString).pathExtension.lowercased()
        let cleaned = raw.filter { $0.isLetter || $0.isNumber }
        let known = item.kind == .video ? videoTypes : photoTypes
        if known.contains(cleaned) { return cleaned }
        return item.kind == .video ? "mov" : "jpg"
    }

    /// The order pages are written out in when the page on screen changes: the
    /// page itself, then the way the finger is going, then the other way, then
    /// the three beyond those on each side. One queue works through it in this
    /// order, so the page that is about to be looked at is never behind one
    /// that is not.
    public static func prefetchOrder(direction: Int) -> [Int] {
        let step = direction < 0 ? -1 : 1
        return [0, step, -step, 2 * step, -2 * step, 3 * step, -3 * step]
    }

    /// Which page the viewer opens on.
    ///
    /// The page the user tapped, when it is still in the strip. When it is not
    /// (it was purged, or the list changed under the tap), the place it used to
    /// sit, clamped into the strip: QuickLook asks for a page by number and
    /// there is no page past the end.
    public static func startIndex(of id: UUID?, in pages: [VaultItem], preferred: Int = 0) -> Int {
        guard !pages.isEmpty else { return 0 }
        if let id, let found = pages.firstIndex(where: { $0.id == id }) { return found }
        return min(max(preferred, 0), pages.count - 1)
    }
}
