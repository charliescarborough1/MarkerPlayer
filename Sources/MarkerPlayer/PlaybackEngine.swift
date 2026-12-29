import AppKit
import CoreMedia

struct TrackChoice: Identifiable {
    let id: Int
    let name: String
}

struct MediaInfo {
    let duration: Double
    let frameRate: Double
    let audio: [TrackChoice]
    let subtitles: [TrackChoice]
}

struct PlaybackUpdate {
    var position: Double = 0
    var playing = false
    var buffering = false
}

struct PresentedFrame {
    let time: CMTime
    let image: CGImage
    var seconds: Double { time.seconds }
}

enum VideoSizing: String, CaseIterable, Identifiable {
    case fit = "Fit"
    case fill = "Fill"
    case actual = "Actual Size"

    var id: Self { self }
}

@MainActor
protocol PlaybackEngine: AnyObject {
    var onUpdate: ((PlaybackUpdate) -> Void)? { get set }
    var onEnd: (() -> Void)? { get set }
    var onError: ((String) -> Void)? { get set }
    var restoreWindow: (() -> Void)? { get set }
    var displayedFrame: PresentedFrame? { get }
    var selectedAudio: Int? { get }
    var selectedSubtitle: Int? { get }
    var pictureInPictureSupported: Bool { get }
    var pictureInPictureActive: Bool { get }

    func open(_ url: URL, at position: Double) async throws -> MediaInfo
    func close()
    func attach(to view: NSView)
    func layout(in bounds: CGRect, scale: CGFloat, sizing: VideoSizing)
    func play(rate: Float)
    func pause()
    func seek(to seconds: Double)
    func step(_ count: Int)
    func setVolume(_ volume: Float, muted: Bool)
    func selectAudio(_ id: Int?, automatic: Bool)
    func selectSubtitle(_ id: Int?)
    func subtitle(at seconds: Double) -> String
    func setLoopEnd(_ seconds: Double?, action: (() -> Void)?)
    func togglePictureInPicture()
    func thumbnail(at seconds: Double, size: CGSize) async -> CGImage?
}
