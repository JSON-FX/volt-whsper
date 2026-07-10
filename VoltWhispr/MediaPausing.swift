import Foundation

/// Pauses/resumes the system "Now Playing" media session around a dictation.
///
/// `Sendable` because a `@MainActor` `DictationController` holds it and `await`s
/// it. Implementations own their paused-state, so callers need no return value.
/// Every call is best-effort: it must never throw and never block dictation.
protocol MediaPausing: Sendable {
    /// Pause the Now Playing app **only if** something is actually playing, and
    /// remember what was paused so `resumeIfPaused()` can restore exactly it.
    func pauseIfPlaying() async
    /// Resume what `pauseIfPlaying()` paused — only if that same app is still
    /// the Now Playing app and is still paused. A no-op if nothing was paused.
    func resumeIfPaused() async
}
