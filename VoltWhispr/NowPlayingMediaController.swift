import Foundation

/// Production `MediaPausing` — real implementation added in a later task.
actor NowPlayingMediaController: MediaPausing {
    func pauseIfPlaying() async {}
    func resumeIfPaused() async {}
}
