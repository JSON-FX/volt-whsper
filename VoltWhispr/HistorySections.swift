import Foundation

/// Pure, testable grouping of dictation records into day-based sections for
/// `DashboardView`. No actor isolation — safe to call from any context.
enum HistorySections {
    struct Section: Identifiable {
        let id: String
        let title: String
        let records: [DictationRecord]
    }

    /// Groups newest-first records into day sections titled "Today"/"Yesterday"/a
    /// medium date ("July 8, 2026"), sections and rows both newest-first.
    static func make(from records: [DictationRecord], now: Date = Date(), calendar: Calendar = .current) -> [Section] {
        guard !records.isEmpty else { return [] }

        let today = calendar.startOfDay(for: now)
        let yesterday = calendar.date(byAdding: .day, value: -1, to: today)

        var recordsByDay: [Date: [DictationRecord]] = [:]
        for record in records {
            let day = calendar.startOfDay(for: record.date)
            recordsByDay[day, default: []].append(record)
        }

        return recordsByDay.keys.sorted(by: >).map { day in
            let dayRecords = (recordsByDay[day] ?? []).sorted { $0.date > $1.date }
            return Section(
                id: dayKey(day, calendar: calendar),
                title: title(for: day, today: today, yesterday: yesterday, calendar: calendar),
                records: dayRecords
            )
        }
    }

    private static func title(for day: Date, today: Date, yesterday: Date?, calendar: Calendar) -> String {
        if day == today { return "Today" }
        if let yesterday, day == yesterday { return "Yesterday" }
        let formatter = DateFormatter()
        formatter.dateStyle = .long
        formatter.timeStyle = .none
        formatter.locale = Locale(identifier: "en_US")
        formatter.timeZone = calendar.timeZone
        return formatter.string(from: day)
    }

    /// Stable per-day identifier for `ForEach`, e.g. "2026-07-08".
    private static func dayKey(_ day: Date, calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: day)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
}
