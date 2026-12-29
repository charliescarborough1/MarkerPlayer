import AppKit
import AVFoundation
import AVKit
import CoreImage
import CoreVideo
import QuartzCore

@MainActor
final class AVPlayback: NSObject, PlaybackEngine, AVPictureInPictureControllerDelegate {
    var onUpdate: ((PlaybackUpdate) -> Void)?
    var onEnd: (() -> Void)?
    var onError: ((String) -> Void)?
    var restoreWindow: (() -> Void)?
    var displayedFrame: PresentedFrame? {
        if let visible = frameLayer.presentation()?.contents as AnyObject?,
           let frame = recentFrames.last(where: { ($0.image as AnyObject) === visible }) {
            return frame
        }
        return recentFrames.last
    }

    private var recentFrames: [PresentedFrame] = []
    private let player = AVPlayer()
    private let playerLayer = AVPlayerLayer()
    private let frameLayer = CALayer()
    private let matteLayer = CALayer()
    private let context = CIContext(options: [.cacheIntermediates: false])
    private var pip: AVPictureInPictureController?
    private var output: AVPlayerItemVideoOutput?
    private var asset: AVURLAsset?
    private var orientation = CGAffineTransform.identity
    private var videoSize = CGSize.zero
    private weak var surface: NSView?
    private var sizing: VideoSizing = .fit
    private var tick: Timer?
    private var endObserver: NSObjectProtocol?
    private var failureObserver: NSObjectProtocol?
    private var statusObserver: NSKeyValueObservation?
    private var boundaryObserver: Any?
    private var audioGroup: AVMediaSelectionGroup?
    private var subtitleGroup: AVMediaSelectionGroup?
    private var generation = UUID()
    private var seekGeneration = UUID()
    private var seeking = false
    private var playing = false
    private var reportedFailure = false
    private var lastUpdate = PlaybackUpdate()
    private let legible = LegibleCollector()

    override init() {
        super.init()
        playerLayer.player = player
        playerLayer.videoGravity = .resizeAspect
        frameLayer.contentsGravity = .resize
        frameLayer.backgroundColor = NSColor.black.cgColor
        frameLayer.isHidden = true
        matteLayer.backgroundColor = NSColor.black.cgColor
        matteLayer.isHidden = true
        pip = AVPictureInPictureController(playerLayer: playerLayer)
        pip?.delegate = self
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateFrame() }
        }
        RunLoop.main.add(timer, forMode: .common)
        tick = timer
    }

    deinit {
        tick?.invalidate()
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        if let failureObserver { NotificationCenter.default.removeObserver(failureObserver) }
        if let boundaryObserver { player.removeTimeObserver(boundaryObserver) }
    }

    var pictureInPictureSupported: Bool { AVPictureInPictureController.isPictureInPictureSupported() && pip != nil }
    var pictureInPictureActive: Bool { pip?.isPictureInPictureActive == true }

    var selectedAudio: Int? { selected(in: audioGroup) }
    var selectedSubtitle: Int? { selected(in: subtitleGroup) }

    private func selected(in group: AVMediaSelectionGroup?) -> Int? {
        guard let group, let option = player.currentItem?.currentMediaSelection.selectedMediaOption(in: group) else { return nil }
        return group.options.firstIndex(of: option)
    }

    func open(_ url: URL, at position: Double) async throws -> MediaInfo {
        close()
        let token = generation
        let media = AVURLAsset(url: url, options: [
            AVURLAssetPreferPreciseDurationAndTimingKey: true,
            AVURLAssetReferenceRestrictionsKey: NSNumber(value: AVAssetReferenceRestrictions.forbidAll.rawValue)
        ])
        guard try await media.load(.isPlayable), let video = try await media.loadTracks(withMediaType: .video).first else {
            throw PlaybackIssue.unsupported
        }
        let length = try await media.load(.duration).seconds
        let size = try await video.load(.naturalSize)
        let transform = try await video.load(.preferredTransform)
        let fps = Double((try? await video.load(.nominalFrameRate)) ?? 0)
        let audio = try? await media.loadMediaSelectionGroup(for: .audible)
        let subtitles = try? await media.loadMediaSelectionGroup(for: .legible)
        try Task.checkCancellation()
        guard generation == token else { throw CancellationError() }
        guard length.isFinite, length > 0 else { throw PlaybackIssue.unsupported }

        let item = AVPlayerItem(asset: media)
        item.audioTimePitchAlgorithm = .spectral
        let videoOutput = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ])
        item.add(videoOutput)
        let textOutput = AVPlayerItemLegibleOutput()
        textOutput.advanceIntervalForDelegateInvocation = 5
        textOutput.setDelegate(legible, queue: .main)
        item.add(textOutput)
        legible.reset(for: textOutput)
        self.output = videoOutput
        self.orientation = transform
        self.videoSize = CGRect(origin: .zero, size: size).applying(transform).standardized.size
        self.asset = media
        assetFrameRate = fps.isFinite && fps > 0 ? fps : 0
        audioGroup = audio
        subtitleGroup = subtitles
        player.replaceCurrentItem(with: item)
        // Embedded captions start off until selected in the Subtitles menu.
        selectSubtitle(nil)
        observe(item, token: token)
        if position > 0 { seek(to: min(position, length)) }
        relayout()
        return MediaInfo(duration: length, frameRate: fps.isFinite && fps > 0 ? fps : 0,
                         audio: choices(audio), subtitles: choices(subtitles))
    }

    private func choices(_ group: AVMediaSelectionGroup?) -> [TrackChoice] {
        (group?.options ?? []).enumerated().map { TrackChoice(id: $0.offset, name: $0.element.displayName) }
    }

    func close() {
        generation = UUID()
        seekGeneration = UUID()
        seeking = false
        pause()
        if pictureInPictureActive { pip?.stopPictureInPicture() }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        if let failureObserver { NotificationCenter.default.removeObserver(failureObserver) }
        endObserver = nil
        failureObserver = nil
        statusObserver = nil
        setLoopEnd(nil, action: nil)
        asset = nil
        assetFrameRate = 0
        output = nil
        legible.reset(for: nil)
        player.replaceCurrentItem(with: nil)
        audioGroup = nil
        subtitleGroup = nil
        recentFrames.removeAll(keepingCapacity: true)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        frameLayer.contents = nil
        frameLayer.isHidden = true
        matteLayer.isHidden = true
        CATransaction.commit()
        reportedFailure = false
        lastUpdate = PlaybackUpdate()
    }

    private func observe(_ item: AVPlayerItem, token: UUID) {
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.generation == token else { return }
                self.playing = false
                self.onEnd?()
            }
        }
        failureObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime, object: item, queue: .main
        ) { [weak self] notification in
            let message = (notification.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? NSError)?.localizedDescription
            MainActor.assumeIsolated {
                guard let self, self.generation == token else { return }
                self.reportFailure(message)
            }
        }
        statusObserver = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
            guard item.status == .failed else { return }
            let message = item.error?.localizedDescription
            DispatchQueue.main.async {
                guard let self, self.generation == token else { return }
                self.reportFailure(message)
            }
        }
    }

    private func reportFailure(_ detail: String?) {
        guard !reportedFailure else { return }
        reportedFailure = true
        pause()
        onError?(detail.map { "AVFoundation couldn’t play this video.\n\($0)" }
                 ?? "AVFoundation couldn’t decode this video.")
    }

    func attach(to view: NSView) {
        surface = view
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.black.cgColor
        view.layer?.masksToBounds = true
        view.layer?.addSublayer(playerLayer)
        view.layer?.addSublayer(matteLayer)
        view.layer?.addSublayer(frameLayer)
        relayout()
    }

    func layout(in bounds: CGRect, scale: CGFloat, sizing: VideoSizing) {
        self.sizing = sizing
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playerLayer.frame = bounds
        matteLayer.frame = bounds
        defer { CATransaction.commit() }
        guard videoSize.width > 0, videoSize.height > 0 else { return }
        let fitX = bounds.width / videoSize.width
        let fitY = bounds.height / videoSize.height
        let factor: CGFloat
        switch sizing {
        case .fit: factor = min(fitX, fitY)
        case .fill: factor = max(fitX, fitY)
        case .actual: factor = 1 / max(1, scale)
        }
        let size = CGSize(width: videoSize.width * factor, height: videoSize.height * factor)
        frameLayer.frame = CGRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2,
                                  width: size.width, height: size.height)
        frameLayer.contentsScale = scale
    }

    private func relayout() {
        guard let surface else { return }
        layout(in: surface.bounds, scale: surface.window?.backingScaleFactor ?? 1, sizing: sizing)
    }

    func play(rate: Float) {
        guard player.currentItem != nil else { return }
        playing = true
        // AVPlayer preserves pitch using the item's spectral algorithm.
        player.rate = rate
    }

    func pause() {
        playing = false
        player.pause()
    }

    func seek(to seconds: Double) {
        guard let item = player.currentItem, seconds.isFinite else { return }
        let token = UUID()
        seekGeneration = token
        seeking = true
        legible.clear()
        let time = CMTime(seconds: max(0, seconds), preferredTimescale: 600_000)
        item.cancelPendingSeeks()
        player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, self.seekGeneration == token else { return }
                self.seeking = false
                self.updateFrame()
            }
        }
    }

    func step(_ count: Int) {
        guard let item = player.currentItem, !seeking else { return }
        pause()
        if count < 0 ? item.canStepBackward : item.canStepForward {
            item.step(byCount: count)
        } else if assetFrameRate > 0 {
            let position = displayedFrame?.seconds ?? item.currentTime().seconds
            // Aim just inside the adjacent frame when native stepping is unavailable.
            seek(to: position + (Double(count) + 0.1) / assetFrameRate)
        }
    }

    private var assetFrameRate: Double = 0

    func setVolume(_ volume: Float, muted: Bool) {
        player.volume = volume
        player.isMuted = muted
    }

    func selectAudio(_ id: Int?, automatic: Bool) {
        guard let group = audioGroup, let item = player.currentItem else { return }
        if automatic {
            item.selectMediaOptionAutomatically(in: group)
        } else if let id, group.options.indices.contains(id) {
            item.select(group.options[id], in: group)
        }
    }

    func selectSubtitle(_ id: Int?) {
        guard let group = subtitleGroup, let item = player.currentItem else { return }
        legible.clear()
        if let id, group.options.indices.contains(id) {
            item.select(group.options[id], in: group)
        } else {
            item.select(nil, in: group)
        }
    }

    func subtitle(at seconds: Double) -> String { legible.text(at: seconds) }

    func setLoopEnd(_ seconds: Double?, action: (() -> Void)?) {
        if let boundaryObserver { player.removeTimeObserver(boundaryObserver) }
        boundaryObserver = nil
        if let seconds, let action {
            let time = CMTime(seconds: seconds, preferredTimescale: 600_000)
            boundaryObserver = player.addBoundaryTimeObserver(forTimes: [NSValue(time: time)], queue: .main, using: action)
        }
    }

    func togglePictureInPicture() {
        guard let pip, pictureInPictureSupported else {
            onError?("Picture in Picture is unavailable on this Mac.")
            return
        }
        if pip.isPictureInPictureActive {
            pip.stopPictureInPicture()
        } else if pip.isPictureInPicturePossible {
            pip.startPictureInPicture()
        } else {
            onError?("Picture in Picture isn’t ready for this video yet.")
        }
    }

    func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        failedToStartPictureInPictureWithError error: Error
    ) {
        onError?("Picture in Picture couldn’t start.\n\(error.localizedDescription)")
    }

    func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void
    ) {
        restoreWindow?()
        completionHandler(true)
    }

    func thumbnail(at seconds: Double, size: CGSize) async -> CGImage? {
        guard let asset, seconds.isFinite else { return nil }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = size
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let duration = player.currentItem?.duration.seconds ?? seconds
        let upper = duration.isFinite ? max(0, duration - 0.001) : seconds
        let time = CMTime(seconds: max(0, min(seconds, upper)), preferredTimescale: 600_000)
        return (try? await generator.image(at: time))?.image
    }

    private func updateFrame() {
        guard let item = player.currentItem, let output, !seeking else { return }
        if let surface, surface.window != nil {
            let hostTime = output.itemTime(forHostTime: CACurrentMediaTime())
            let request = playing && hostTime.isNumeric ? hostTime : item.currentTime()
            if request.isNumeric, output.hasNewPixelBuffer(forItemTime: request) {
                var time = CMTime.invalid
                if let buffer = output.copyPixelBuffer(forItemTime: request, itemTimeForDisplay: &time),
                   time.isNumeric, time.seconds.isFinite {
                    let oriented = CIImage(cvPixelBuffer: buffer).transformed(by: orientation)
                    if let image = context.createCGImage(oriented, from: oriented.extent) {
                        CATransaction.begin()
                        CATransaction.setDisableActions(true)
                        frameLayer.contents = image
                        frameLayer.isHidden = false
                        matteLayer.isHidden = false
                        CATransaction.commit()
                        recentFrames.append(PresentedFrame(time: time, image: image))
                        if recentFrames.count > 3 { recentFrames.removeFirst() }
                    }
                }
            }
        }

        let position = item.currentTime().seconds
        let update = PlaybackUpdate(position: position.isFinite ? position : 0,
                                    playing: playing,
                                    buffering: playing && player.timeControlStatus == .waitingToPlayAtSpecifiedRate)
        if abs(update.position - lastUpdate.position) > 0.03 ||
            update.playing != lastUpdate.playing || update.buffering != lastUpdate.buffering {
            lastUpdate = update
            onUpdate?(update)
        }
    }
}

private final class LegibleCollector: NSObject, AVPlayerItemLegibleOutputPushDelegate {
    private struct Event {
        let at: Double
        let text: String
    }

    private weak var current: AVPlayerItemLegibleOutput?
    private var events: [Event] = []

    func reset(for output: AVPlayerItemLegibleOutput?) {
        current = output
        clear()
    }

    func clear() { events.removeAll(keepingCapacity: true) }

    func text(at seconds: Double) -> String {
        events.last { $0.at <= seconds }?.text ?? ""
    }

    func legibleOutput(_ output: AVPlayerItemLegibleOutput, didOutputAttributedStrings strings: [NSAttributedString],
                       nativeSampleBuffers: [Any], forItemTime itemTime: CMTime) {
        let time = itemTime.seconds
        guard output === current, time.isFinite else { return }
        events.removeAll { $0.at == time || $0.at < time - 20 }
        events.append(Event(at: time, text: strings.map(\.string).joined(separator: "\n")))
        events.sort { $0.at < $1.at }
    }

    func outputSequenceWasFlushed(_ output: AVPlayerItemOutput) {
        if output === current { clear() }
    }
}

enum PlaybackIssue: LocalizedError {
    case unsupported
    var errorDescription: String? { "AVFoundation couldn’t open a playable video track in this file." }
}
