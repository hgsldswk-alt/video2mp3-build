import AVFoundation
import SwiftUI

@MainActor
final class Playback: ObservableObject {
    let player = AVPlayer()
    @Published var position = 0.0
    @Published var duration = 0.0
    @Published var playing = false
    @Published var mode = ""
    private var observer: Any?
    private var endObserver: NSObjectProtocol?

    init() {
        observer = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.07, preferredTimescale: 600),
                                                   queue: .main) { [weak self] time in
            Task { @MainActor in
                guard let self, time.seconds.isFinite else { return }
                self.position = min(self.duration, max(0, time.seconds))
                self.playing = self.player.rate != 0
            }
        }
        endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime,
                                                               object: nil, queue: .main) { [weak self] notice in
            Task { @MainActor in
                guard let self, (notice.object as? AVPlayerItem) === self.player.currentItem else { return }
                self.playing = false
            }
        }
    }

    deinit {
        if let observer { player.removeTimeObserver(observer) }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
    }

    func playFile(_ url: URL, seconds: Double, mode: String) {
        load(AVPlayerItem(url: url), seconds: seconds, mode: mode)
    }

    func original(_ source: SourceVideo, track info: AudioTrackInfo, range: AudioRange, mode: String) async throws {
        let asset = MediaFiles.localAsset(source.file)
        guard let track = (try await asset.loadTracks(withMediaType: .audio)).first(where: { $0.trackID == info.id }) else { throw MediaProblem.noAudio }
        let item = AVMutableComposition()
        guard let audio = item.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw MediaProblem.read
        }
        let start = CMTimeAdd(info.start, CMTime(seconds: range.start, preferredTimescale: 600_000))
        let time = CMTimeRange(start: start, duration: CMTime(seconds: range.duration, preferredTimescale: 600_000))
        try audio.insertTimeRange(time, of: track, at: .zero)
        try Task.checkCancellation()
        load(AVPlayerItem(asset: item), seconds: range.duration, mode: mode)
    }

    private func load(_ item: AVPlayerItem, seconds: Double, mode: String) {
        let previous = self.mode.isEmpty || position >= duration - 0.05 || duration <= 0 ? 0 : position / duration * seconds
        player.replaceCurrentItem(with: item)
        self.mode = mode
        duration = seconds
        seek(min(previous, max(0, seconds - 0.05)))
        start()
    }

    func toggle() {
        guard player.currentItem != nil else { return }
        if playing {
            player.pause()
            playing = false
        } else {
            if position >= duration - 0.05 { seek(0) }
            start()
        }
    }

    private func start() {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
        try? AVAudioSession.sharedInstance().setActive(true)
        player.play()
        playing = true
    }

    func seek(_ value: Double) {
        position = min(duration, max(0, value))
        player.seek(to: CMTime(seconds: position, preferredTimescale: 600),
                    toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func stop() {
        player.pause()
        player.replaceCurrentItem(with: nil)
        playing = false
        position = 0
        duration = 0
        mode = ""
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}
