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

    static func time(_ date: Date) -> String {
        let hour = calendar.component(.hour, from: date)
        let minute = calendar.component(.minute, from: date)
        let suffix = hour < 12 ? "ص" : "م"
        let displayHour = hour % 12 == 0 ? 12 : hour % 12
        return "\(displayHour):\(String(format: "%02d", minute)) \(suffix)"
    }

    static func bytes(_ count: Int) -> String {
        // One formatter for the life of the process, guarded because a
        // formatter is not thread-safe and sizes are read off the main thread
        // while the index loads. Building one per cell was pure waste.
        byteFormatterLock.lock()
        let text = byteFormatter.string(fromByteCount: Int64(count))
        byteFormatterLock.unlock()
        // ByteCountFormatter has no locale of its own, so it follows the device:
        // on an Arabic phone the sizes came out in Arabic-Indic digits beside
        // Latin ones everywhere else.
        return Format.latinDigits(text)
    }

    private static let byteFormatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowedUnits = [.useMB, .useGB, .useKB]
        return formatter
    }()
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

    /// "4032×3024"
    static func dimensions(width: Int, height: Int) -> String? {
        guard width > 0, height > 0 else { return nil }
        return "\(width)×\(height)"
    }
}

extension Date {
    var startOfMonth: Date {
        let calendar = Calendar.current
        let parts = calendar.dateComponents([.year, .month], from: self)
        return calendar.date(from: parts) ?? self
    }
}
