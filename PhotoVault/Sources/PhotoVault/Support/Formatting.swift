import Foundation

/// Dates and sizes in Arabic, written out here rather than through a locale so
/// the wording and the digits are the same on every phone. Digits stay Latin,
/// which is what iOS and Egyptian apps use for numbers.
enum Format {

    private static let months = [
        "يناير", "فبراير", "مارس", "أبريل", "مايو", "يونيو",
        "يوليو", "أغسطس", "سبتمبر", "أكتوبر", "نوفمبر", "ديسمبر"
    ]

    private static let weekdays = [
        "الأحد", "الاتنين", "الثلاثاء", "الأربعاء", "الخميس", "الجمعة", "السبت"
    ]

    private static var calendar: Calendar { Calendar.current }

    static func monthName(_ date: Date) -> String {
        let index = calendar.component(.month, from: date) - 1
        guard months.indices.contains(index) else { return "" }
        return months[index]
    }

    static func year(_ date: Date) -> String {
        String(calendar.component(.year, from: date))
    }

    /// "ديسمبر 2026"
    static func monthTitle(_ date: Date) -> String {
        "\(monthName(date)) \(year(date))"
    }

    /// "الثلاثاء 23 ديسمبر"
    static func dayTitle(_ date: Date) -> String {
        let weekday = calendar.component(.weekday, from: date) - 1
        let name = weekdays.indices.contains(weekday) ? weekdays[weekday] : ""
        let day = calendar.component(.day, from: date)
        return "\(name) \(day) \(monthName(date))"
    }

    /// "النهاردة" / "امبارح" / "الثلاثاء 23 ديسمبر"
    static func relativeDay(_ date: Date) -> String {
        if calendar.isDateInToday(date) { return "النهاردة" }
        if calendar.isDateInYesterday(date) { return "امبارح" }
        return dayTitle(date)
    }

    static func bytes(_ count: Int) -> String {
        // One formatter for the life of the process, guarded because a
        // formatter is not thread-safe and sizes are read off the main thread
        // while the index loads. Building one per cell was pure waste.
        // Zero is zero, not "صفر ك.ب": an empty vault reading "zero kilobytes"
        // looks like a bug.
        guard count > 0 else { return "0" }
        byteFormatterLock.lock()
        let text = byteFormatter.string(fromByteCount: Int64(count))
        byteFormatterLock.unlock()
        return Format.latinDigits(text)
    }

    private static let byteFormatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowedUnits = [.useMB, .useGB, .useKB]
        // The unit came out in Arabic ("م.ب") beside Latin digits, because the
        // formatter followed the device language. The app reads Latin numbers
        // with English unit letters everywhere.
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter
    }()
    /// The long Arabic date the grid's VoiceOver label reads. One formatter
    /// behind a lock: a DateFormatter built per cell was being allocated on
    /// every scroll pass, and at forty thousand cells that is a real cost on
    /// the main thread.
    private static let longDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ar_EG")
        formatter.dateStyle = .long
        formatter.timeStyle = .none
        return formatter
    }()
    private static let longDateLock = NSLock()

    static func longDate(_ date: Date) -> String {
        longDateLock.lock()
        defer { longDateLock.unlock() }
        return longDateFormatter.string(from: date)
    }

    private static let byteFormatterLock = NSLock()

    /// Arabic-Indic digits to Latin ones, so a number typed on the Arabic
    /// keyboard and a number the app prints can be compared.
    static func latinDigits(_ text: String) -> String {
        var out = ""
        out.reserveCapacity(text.count)
        for scalar in text.unicodeScalars {
            let value = scalar.value
            if (0x0660...0x0669).contains(value) || (0x06F0...0x06F9).contains(value) {
                let base: UInt32 = value >= 0x06F0 ? 0x06F0 : 0x0660
                if let digit = UnicodeScalar(value - base + 0x30) {
                    out.unicodeScalars.append(digit)
                }
            } else {
                out.unicodeScalars.append(scalar)
            }
        }
        return out
    }
}

extension Date {
    var startOfMonth: Date {
        let calendar = Calendar.current
        let parts = calendar.dateComponents([.year, .month], from: self)
        return calendar.date(from: parts) ?? self
    }
}
