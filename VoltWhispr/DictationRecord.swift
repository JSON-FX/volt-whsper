import Foundation

/// One saved dictation output.
struct DictationRecord: Identifiable, Codable, Equatable {
    let id: UUID
    let text: String
    let date: Date
    init(id: UUID = UUID(), text: String, date: Date) { self.id = id; self.text = text; self.date = date }
    /// Approximate word count (whitespace-separated).
    var wordCount: Int { text.split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\t" }).count }
}
