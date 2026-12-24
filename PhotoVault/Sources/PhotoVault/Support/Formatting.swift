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
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowedUnits = [.useMB, .useGB, .useKB]
        return formatter.string(fromByteCount: Int64(count))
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
