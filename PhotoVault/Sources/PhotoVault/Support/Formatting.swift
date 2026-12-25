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

    /// "12 MB", "2.4 MB", "0".
    ///
    /// Written out by hand rather than with ByteCountFormatter: that class has
    /// no settable locale, so the unit came out in Arabic ("م.ب") beside Latin
    /// digits, and there was no way to ask it for anything else. The app prints
    /// Latin digits and Latin unit letters everywhere.
    static func bytes(_ count: Int) -> String {
        // Zero is zero, not "0 KB": an empty vault reading "zero kilobytes"
        // looks like a bug.
        guard count > 0 else { return "0" }
        let units = ["B", "KB", "MB", "GB", "TB"]
        var value = Double(count)
        var index = 0
        while value >= 1000, index < units.count - 1 {
            value /= 1000
            index += 1
        }
        // String(format:) with no locale prints Latin digits and a dot.
        if index == 0 { return "\(Int(value)) \(units[index])" }
        return String(format: value < 10 ? "%.1f %@" : "%.0f %@", value, units[index] as NSString)
    }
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

    /// Arabic-Indic digits to Latin ones, so a number typed on the Arabic
    /// keyboard and a number the app prints can be compared.
    /// m:ss for the video transport, and h:mm:ss only once the film is an hour
    /// or longer, the way the system player reads. Latin digits.
    static func clock(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let total = Int(seconds.rounded())
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let rest = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, rest)
        }
        return String(format: "%d:%02d", minutes, rest)
    }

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
