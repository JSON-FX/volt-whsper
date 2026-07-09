import Foundation

/// A bounded snapshot of the frontmost app's on-screen text, used to inform
/// cleanup (match on-screen names/terms/spellings and fit the app's tone).
/// Never persisted — built per-dictation and discarded after cleanup.
struct AppContext: Sendable, Equatable {
    let appName: String
    let bundleID: String
    let focusedText: String
    let surroundingText: String

    /// Builds a bounded context from raw extracted text: trims each field and
    /// truncates to `budget` characters. Returns nil if both fields are empty
    /// after trimming (nothing useful to send to the model).
    static func make(appName: String, bundleID: String,
                     focused: String, surrounding: String, budget: Int = 2000) -> AppContext? {
        let f = String(focused.trimmingCharacters(in: .whitespacesAndNewlines).prefix(budget))
        let s = String(surrounding.trimmingCharacters(in: .whitespacesAndNewlines).prefix(budget))
        guard !f.isEmpty || !s.isEmpty else { return nil }
        return AppContext(appName: appName, bundleID: bundleID, focusedText: f, surroundingText: s)
    }
}
