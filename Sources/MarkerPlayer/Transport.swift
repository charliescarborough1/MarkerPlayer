import AppKit
import MarkerCore
import SwiftUI

struct TransportControls: View {
    @ObservedObject var model: PlayerModel

    var body: some View {
        VStack(spacing: 5) {
            PlaybackTimeline(model: model)
            HStack(spacing: 8) {
                IconButton(icon: "backward.end.fill", title: "Previous Video (⌥←)") { model.adjacentVideo(-1) }
                    .disabled(!model.canMovePlaylist(-1))
                IconButton(icon: "gobackward.5", title: "Back 5 Seconds (←)") { model.jump(-5) }
                    .disabled(!model.ready)
                Button { model.togglePlayback() } label: {
                    Image(systemName: model.playback.playing ? "pause.fill" : "play.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .frame(width: 35, height: 35)
                        .background(model.ready ? PlayerStyle.accent : PlayerStyle.raised, in: RoundedRectangle(cornerRadius: 9))
                        .foregroundStyle(model.ready ? .black : PlayerStyle.secondary)
                }
                .buttonStyle(.plain)
                .disabled(!model.ready)
                .accessibilityLabel(model.playback.playing ? "Pause" : "Play")
                .help("Play or Pause (Space)")
                IconButton(icon: "goforward.5", title: "Forward 5 Seconds (→)") { model.jump(5) }
                    .disabled(!model.ready)
                IconButton(icon: "forward.end.fill", title: "Next Video (⌥→)") { model.adjacentVideo(1) }
                    .disabled(!model.canMovePlaylist(1))
                Button { model.showGoTo = true } label: {
                    HStack(spacing: 4) {
                        Text(MediaClock.clock(model.playback.position)).foregroundStyle(.white)
                        Text("/").foregroundStyle(PlayerStyle.secondary)
                        Text(MediaClock.clock(model.duration)).foregroundStyle(PlayerStyle.secondary)
                    }
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .monospacedDigit()
                    .fixedSize()
                }
                .buttonStyle(.plain)
                .help("Go to Time (⌘J)")
                .accessibilityLabel("Go to time. \(MediaClock.clock(model.playback.position)) of \(MediaClock.clock(model.duration))")
                .disabled(!model.ready)
                if model.playback.buffering { ProgressView().controlSize(.mini).accessibilityLabel("Buffering") }
                Spacer(minLength: 2)
                speedMenu
                Menu {
                    PlaybackMenus.loop(model)
                    Divider()
                    Menu("Audio Track") { PlaybackMenus.audio(model) }
                    Menu("Subtitles") { PlaybackMenus.subtitles(model) }
                    Menu("Video Size") { PlaybackMenus.sizing(model) }
                    Divider()
                    Button("Save Current Frame…") { model.saveFrame() }
                    Button(model.pinned ? "Stop Keeping Window on Top" : "Keep Window on Top") { model.togglePinned() }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.system(size: 15))
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Playback Options")
                .accessibilityLabel("Playback options")
                .disabled(!model.ready)
                IconButton(icon: model.muted || model.volume == 0 ? "speaker.slash" : "speaker.wave.2",
                           title: model.muted ? "Unmute (V)" : "Mute (V)") { model.toggleMute() }
                Slider(value: Binding(get: { model.volume }, set: model.setVolume), in: 0...1)
                    .controlSize(.mini)
                    .frame(width: 52)
                    .accessibilityLabel("Volume")
                IconButton(icon: "pip.enter", title: "Picture in Picture") { model.engine.togglePictureInPicture() }
                    .disabled(!model.ready || !model.engine.pictureInPictureSupported)
                IconButton(icon: "arrow.up.left.and.arrow.down.right", title: "Full Screen (⌃⌘F)") { model.toggleFullScreen() }
            }
        }
        .padding(.top, 10)
        .padding(.bottom, 12)
        .padding(.horizontal, 14)
        .background {
            LinearGradient(colors: [.black.opacity(0.2), .black.opacity(0.96)],
                           startPoint: .top, endPoint: .bottom)
        }
    }

    private var speedMenu: some View {
        Menu { PlaybackMenus.speed(model) } label: {
            Text(model.speed.formatted(.number.precision(.fractionLength(0...2))) + "×")
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .fixedSize()
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Playback Speed")
        .accessibilityLabel("Playback speed")
        .disabled(!model.ready)
    }
}

@MainActor
enum PlaybackMenus {
    static let speeds: [Double] = [0.25, 0.5, 0.75, 1, 1.25, 1.5, 1.75, 2, 2.25, 2.5, 2.75, 3]

    @ViewBuilder
    static func speed(_ model: PlayerModel) -> some View {
        ForEach(speeds, id: \.self) { rate in
            check(rate.formatted(.number.precision(.fractionLength(0...2))) + "×", selected: model.speed == rate) {
                model.setSpeed(rate)
            }
        }
    }

    @ViewBuilder
    static func loop(_ model: PlayerModel) -> some View {
        ForEach(LoopMode.allCases) { mode in
            check(mode.rawValue, selected: model.loopMode == mode) { model.setLoop(mode) }
                .disabled(mode == .range && (model.loopA == nil || model.loopB == nil))
        }
        Divider()
        Button("Set A at Current Frame") { model.markLoopA() }
        Button("Set B at Current Frame") { model.markLoopB() }.disabled(model.loopA == nil)
    }

    @ViewBuilder
    static func sizing(_ model: PlayerModel) -> some View {
        ForEach(VideoSizing.allCases) { mode in
            check(mode.rawValue, selected: model.sizing == mode) { model.sizing = mode }
        }
    }

    @ViewBuilder
    static func audio(_ model: PlayerModel) -> some View {
        Button("Automatic") { model.selectAudio(nil, automatic: true) }
        ForEach(model.info?.audio ?? []) { option in
            check(option.name, selected: model.audioSelection == option.id) { model.selectAudio(option.id) }
        }
    }

    @ViewBuilder
    static func subtitles(_ model: PlayerModel) -> some View {
        check("Off", selected: model.subtitleSelection == nil && !model.externalSubtitlesSelected) { model.selectSubtitle(nil) }
        ForEach(model.info?.subtitles ?? []) { option in
            check(option.name, selected: model.subtitleSelection == option.id) { model.selectSubtitle(option.id) }
        }
        if let external = model.externalSubtitleName {
            check(external, selected: model.externalSubtitlesSelected) { model.selectExternalSubtitle() }
        }
        Divider()
        Button("Load External SRT…") { model.openSubtitles() }
        Menu("Subtitle Delay") {
            Button("Earlier by 0.25 s") { model.setSubtitleDelay(model.subtitleDelay - 0.25) }
            Button("Later by 0.25 s") { model.setSubtitleDelay(model.subtitleDelay + 0.25) }
            Button("Reset to 0 s") { model.setSubtitleDelay(0) }
            Text("Current delay " + model.subtitleDelay.formatted(.number.precision(.fractionLength(2))) + " s")
        }
    }

    private static func check(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            if selected { Label(title, systemImage: "checkmark") }
            else { Text(title) }
        }
    }
}

private struct PlaybackTimeline: View {
    @ObservedObject var model: PlayerModel
    @State private var isScrubbing = false
    @State private var proposed = 0.0
    @State private var hover: Double?
    @State private var hoverX: CGFloat = 0
    @State private var preview: CGImage?
    @State private var previewRequest: Task<Void, Never>?
    @State private var previewKey: Int?

    var body: some View {
        GeometryReader { geometry in
            let width = max(1, geometry.size.width - 14)
            VStack(spacing: 0) {
                markerStrip(width: width)
                    .padding(.horizontal, 7)
                Slider(value: Binding(
                    get: { isScrubbing ? proposed : min(model.playback.position, max(0.001, model.duration)) },
                    set: { value in
                        if isScrubbing {
                            proposed = value
                            updatePreview(value)
                        } else {
                            model.seek(value)
                        }
                    }
                ), in: 0...max(0.001, model.duration), onEditingChanged: { editing in
                    if editing {
                        proposed = model.playback.position
                        isScrubbing = true
                    } else if isScrubbing {
                        isScrubbing = false
                        model.seek(proposed)
                    }
                })
                .controlSize(.mini)
                .accessibilityLabel("Seek position")
                .accessibilityValue(MediaClock.clock(isScrubbing ? proposed : model.playback.position))
                .disabled(!model.ready)
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let point):
                    guard model.ready else { return }
                    hoverX = max(0, min(geometry.size.width, point.x))
                    updatePreview(Double(max(0, min(width, point.x - 7)) / width) * model.duration)
                case .ended:
                    previewRequest?.cancel()
                    previewKey = nil
                    hover = nil
                    preview = nil
                }
            }
            .overlay(alignment: .topLeading) {
                if let hover {
                    previewCard(seconds: hover)
                        .offset(x: max(0, min(geometry.size.width - 150, hoverX - 75)), y: -123)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
        }
        .frame(height: 28)
        .onChange(of: model.video) { _, _ in
            previewRequest?.cancel()
            previewKey = nil
            hover = nil
            preview = nil
            isScrubbing = false
        }
        .onDisappear { previewRequest?.cancel() }
    }

    private func markerStrip(width: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach(model.markers) { marker in
                let x = coordinate(marker.start, width: width)
                let end = coordinate(marker.end ?? marker.start, width: width)
                let color = PlayerStyle.categoryColor(model.categories.first { $0.name == marker.category }?.color ?? "#BFC7D2")
                if marker.end != nil, end > x {
                    Capsule().fill(color.opacity(0.45)).frame(width: end - x, height: 4)
                        .offset(x: x, y: 3)
                        .accessibilityHidden(true)
                }
                Button { model.jumpToMarker(marker) } label: {
                    Capsule()
                        .fill(color.opacity(marker.done ? 0.5 : 1))
                        .frame(width: marker.id == model.selectedMarker ? 5 : 3, height: 9)
                        .frame(width: 12, height: 12)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .offset(x: x - 6, y: -1)
                .help(marker.note.isEmpty ? marker.category : marker.note)
                .accessibilityLabel("\(marker.category), \(marker.timecode), \(marker.note)")
            }
            if let a = model.loopA {
                point("A", at: a, width: width)
            }
            if let b = model.loopB {
                point("B", at: b, width: width)
            }
        }
        .frame(width: width, height: 12, alignment: .topLeading)
    }

    private func point(_ label: String, at time: Double, width: CGFloat) -> some View {
        Text(label)
            .font(.system(size: 8, weight: .bold, design: .monospaced))
            .foregroundStyle(PlayerStyle.accent)
            .offset(x: coordinate(time, width: width) - 3, y: -2)
            .help("Loop \(label) at \(MediaClock.timecode(at: time, rate: model.rate))")
            .allowsHitTesting(false)
    }

    private func coordinate(_ time: Double, width: CGFloat) -> CGFloat {
        guard model.duration > 0 else { return 0 }
        return CGFloat(min(max(0, time / model.duration), 1)) * width
    }

    private func updatePreview(_ value: Double) {
        hover = value
        let index = Int(min(value * 4, Double(Int.max / 2)))
        guard index != previewKey else { return }
        previewKey = index
        preview = nil
        previewRequest?.cancel()
        previewRequest = Task { @MainActor in
            do { try await Task.sleep(for: .milliseconds(90)) }
            catch { return }
            let image = await model.engine.thumbnail(at: value, size: CGSize(width: 296, height: 166))
            guard !Task.isCancelled, previewKey == index else { return }
            preview = image
        }
    }

    private func previewCard(seconds: Double) -> some View {
        VStack(spacing: 4) {
            ZStack {
                Color.black
                if let preview {
                    Image(decorative: preview, scale: 1)
                        .resizable()
                        .scaledToFit()
                } else {
                    Image(systemName: "film").foregroundStyle(PlayerStyle.secondary)
                }
            }.frame(width: 140, height: 79).clipped()
            Text(MediaClock.timecode(at: seconds, rate: model.rate))
                .font(.system(size: 11, design: .monospaced))
                .monospacedDigit()
        }
        .padding(5)
        .background(PlayerStyle.raised, in: RoundedRectangle(cornerRadius: 7))
        .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(PlayerStyle.line) }
        .shadow(radius: 6)
    }
}

struct PlaylistView: View {
    @ObservedObject var model: PlayerModel

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("Playlist").font(.system(size: 13, weight: .semibold))
                Text(model.playlist.count.formatted())
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(PlayerStyle.secondary)
                Spacer()
                Button("Open Folder…") { model.openFolderPanel() }.buttonStyle(.plain)
                    .font(.caption).foregroundStyle(PlayerStyle.secondary)
                IconButton(icon: "xmark", title: "Close Playlist", side: 25) { model.showPlaylist = false }
            }
            .padding(.horizontal, 13)
            .frame(height: 33)
            if model.playlist.isEmpty {
                Text("Open a folder or select several videos.")
                    .font(.callout).foregroundStyle(PlayerStyle.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(model.playlist, id: \.self) { url in
                        HStack(spacing: 8) {
                            Button { model.openVideo(url) } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: model.video == url ? "play.fill" : "film")
                                        .foregroundStyle(model.video == url ? PlayerStyle.accent : PlayerStyle.secondary)
                                    Text(url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                                    Spacer(minLength: 0)
                                }.contentShape(Rectangle())
                            }.buttonStyle(.plain)
                            .help(url.path)
                            IconButton(icon: "chevron.up", title: "Move \(url.lastPathComponent) Up", side: 22) {
                                model.movePlaylistItem(url, by: -1)
                            }.disabled(model.playlist.first == url)
                            IconButton(icon: "chevron.down", title: "Move \(url.lastPathComponent) Down", side: 22) {
                                model.movePlaylistItem(url, by: 1)
                            }.disabled(model.playlist.last == url)
                        }
                        .font(.system(size: 11))
                        .listRowBackground(model.video == url ? PlayerStyle.accent.opacity(0.10) : Color.clear)
                    }.onMove(perform: model.reorder)
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
            }
        }
        .frame(height: 135)
        .background(PlayerStyle.panel)
    }
}
