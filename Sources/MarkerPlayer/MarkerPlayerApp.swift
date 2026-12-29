import AppKit
import MediaPlayer
import MarkerCore
import SwiftUI

@main
struct MarkerPlayerApp: App {
    @NSApplicationDelegateAdaptor(ApplicationDelegate.self) private var delegate

    var body: some Scene {
        Window("MarkerPlayer", id: "player") {
            PlayerScreen(model: delegate.model)
                .preferredColorScheme(.dark)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1160, height: 740)
        .commands { PlayerCommands(model: delegate.model) }

        Settings {
            Form {
                Toggle("Pause playback while writing a marker", isOn: Binding(
                    get: { delegate.model.pauseForNote },
                    set: { delegate.model.pauseForNote = $0 }
                ))
            }
            .formStyle(.grouped)
            .padding()
            .frame(width: 420, height: 125)
        }
    }
}

@MainActor
final class ApplicationDelegate: NSObject, NSApplicationDelegate {
    let model = PlayerModel()
    private var keys: Any?

    func applicationDidFinishLaunching(_ notification: Notification) {
        keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            MainActor.assumeIsolated {
                guard let self, self.handle(event) else { return event }
                return nil
            }
        }
        MPNowPlaying.connect(to: model)
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        model.openItems(urls)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard model.unsaved == nil, model.draft?.note.isEmpty != false else {
            let alert = NSAlert()
            alert.messageText = "A marker edit is unsaved"
            alert.informativeText = model.unsaved != nil
                ? "Retry saving or save a recovery copy before quitting MarkerPlayer."
                : "Save or cancel the note before quitting MarkerPlayer."
            alert.addButton(withTitle: "Keep MarkerPlayer Open")
            alert.runModal()
            return .terminateCancel
        }
        model.persistResume()
        return .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let keys { NSEvent.removeMonitor(keys) }
        MPNowPlaying.clear()
    }

    private func handle(_ event: NSEvent) -> Bool {
        guard let player = model.window, event.window === player, player.attachedSheet == nil,
              player.isKeyWindow, model.editingMarker == nil, !model.showCategories, !model.showGoTo,
              !model.showShortcuts, model.problem == nil else { return false }
        model.revealControls()
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let typing = model.enteringText || player.firstResponder is NSTextField
        if typing {
            if event.keyCode == 53, model.draft != nil {
                model.abandonDraft()
                return true
            }
            if flags == [.command, .control], event.charactersIgnoringModifiers?.lowercased() == "f" { return true }
            return false
        }
        if flags.contains(.control) && flags.contains(.option) { return false }
        if player.firstResponder is NSSlider, [123, 124].contains(event.keyCode) { return false }
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        if flags == [] {
            switch event.keyCode {
            case 49:
                // Keep Space available to activate a control in keyboard navigation.
                if player.firstResponder is NSButton || player.firstResponder is NSControl { return false }
                model.togglePlayback()
                return model.ready
            case 123: model.jump(-5); return model.ready
            case 124: model.jump(5); return model.ready
            case 53:
                if model.rangeIn != nil { model.cancelRange(); return true }
                return false
            default: break
            }
            switch key {
            case "m" where !event.isARepeat: model.mark(instant: false)
            case "i" where !event.isARepeat: model.setRangeIn()
            case "o" where !event.isARepeat: model.setRangeOut()
            case "[": model.adjacentMarker(-1)
            case "]": model.adjacentMarker(1)
            case ",": model.step(-1)
            case ".": model.step(1)
            case "v" where !event.isARepeat: model.toggleMute()
            default: return false
            }
        } else if flags == [.shift] {
            if key == "m", !event.isARepeat { model.mark(instant: true) }
            else if event.keyCode == 123 { model.jump(-30) }
            else if event.keyCode == 124 { model.jump(30) }
            else { return false }
        } else if flags == [.command] {
            switch key {
            case "o": model.openFilesPanel()
            case "j": model.showGoTo = model.ready
            case "z": model.undo()
            case "s": if model.ready { model.saveFrame() }
            default: return false
            }
        } else if flags == [.command, .shift] {
            switch key {
            case "o": model.openFolderPanel()
            case "z": model.redo()
            case "c": model.copyNotes()
            default: return false
            }
        } else if flags == [.command, .control], key == "f" {
            model.toggleFullScreen()
        } else if flags == [.option], event.keyCode == 123 || event.keyCode == 124 {
            model.adjacentVideo(event.keyCode == 123 ? -1 : 1)
        } else { return false }
        return true
    }
}

@MainActor
enum MPNowPlaying {
    static func connect(to model: PlayerModel) {
        let remote = MPRemoteCommandCenter.shared()
        remote.playCommand.addTarget { [weak model] _ in
            DispatchQueue.main.async {
                if let model, !model.enteringText { model.setPlaying(true) }
            }
            return .success
        }
        remote.pauseCommand.addTarget { [weak model] _ in
            DispatchQueue.main.async {
                if let model, !model.enteringText { model.setPlaying(false) }
            }
            return .success
        }
        remote.togglePlayPauseCommand.addTarget { [weak model] _ in
            DispatchQueue.main.async {
                if let model, !model.enteringText { model.togglePlayback() }
            }
            return .success
        }
        remote.nextTrackCommand.addTarget { [weak model] _ in
            DispatchQueue.main.async {
                if let model, !model.enteringText { model.adjacentVideo(1) }
            }
            return .success
        }
        remote.previousTrackCommand.addTarget { [weak model] _ in
            DispatchQueue.main.async {
                if let model, !model.enteringText { model.adjacentVideo(-1) }
            }
            return .success
        }
        remote.changePlaybackPositionCommand.addTarget { [weak model] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let seconds = event.positionTime
            DispatchQueue.main.async {
                if let model, !model.enteringText { model.seek(seconds) }
            }
            return .success
        }
        setEnabled(false)
    }

    static func update(title: String, duration: Double, position: Double, speed: Double) {
        setEnabled(true)
        let center = MPNowPlayingInfoCenter.default()
        center.nowPlayingInfo = [
            MPMediaItemPropertyTitle: title,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: position,
            MPNowPlayingInfoPropertyPlaybackRate: speed,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.video.rawValue
        ]
        center.playbackState = speed == 0 ? .paused : .playing
    }

    static func clear() {
        setEnabled(false)
        let center = MPNowPlayingInfoCenter.default()
        center.nowPlayingInfo = nil
        center.playbackState = .stopped
    }

    private static func setEnabled(_ enabled: Bool) {
        let remote = MPRemoteCommandCenter.shared()
        remote.playCommand.isEnabled = enabled
        remote.pauseCommand.isEnabled = enabled
        remote.togglePlayPauseCommand.isEnabled = enabled
        remote.nextTrackCommand.isEnabled = enabled
        remote.previousTrackCommand.isEnabled = enabled
        remote.changePlaybackPositionCommand.isEnabled = enabled
    }
}

struct PlayerCommands: Commands {
    @ObservedObject var model: PlayerModel

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("Open Video…") { model.openFilesPanel() }.help("Command-O")
            Button("Open Folder as Playlist…") { model.openFolderPanel() }.help("Shift-Command-O")
            Menu("Open Recent") {
                if model.recent.isEmpty { Text("No Recent Videos") }
                ForEach(model.recent, id: \.self) { url in
                    Button(url.lastPathComponent) { model.openItems([url]) }
                }
                Divider()
                Button("Clear Menu") { model.clearRecent() }.disabled(model.recent.isEmpty)
            }
            Divider()
            Button("Save Current Frame…") { model.saveFrame() }.disabled(!model.ready)
            Menu("Export Markers") {
                ForEach(MarkerExport.allCases) { format in
                    Button(format.title + "…") { model.export(format) }
                }
            }.disabled(model.document == nil)
            Button("Show Marker Sidecar in Finder") { model.revealSidecar() }.disabled(model.sidecarURL == nil)
        }
        CommandGroup(after: .undoRedo) {
            Button("Undo Marker Change") { model.undo() }.disabled(!model.canUndo)
            Button("Redo Marker Change") { model.redo() }.disabled(!model.canRedo)
        }
        CommandMenu("Playback") {
            Button(model.playback.playing ? "Pause" : "Play") { model.togglePlayback() }.disabled(!model.ready)
            Button("Go to Time…") { model.showGoTo = true }.disabled(!model.ready)
            Divider()
            Group {
                Button("Back 5 Seconds") { model.jump(-5) }
                Button("Forward 5 Seconds") { model.jump(5) }
                Button("Back 30 Seconds") { model.jump(-30) }
                Button("Forward 30 Seconds") { model.jump(30) }
                Button("Previous Frame") { model.step(-1) }
                Button("Next Frame") { model.step(1) }
            }.disabled(!model.ready)
            Divider()
            Menu("Speed") { PlaybackMenus.speed(model) }.disabled(!model.ready)
            Menu("Loop") { PlaybackMenus.loop(model) }.disabled(!model.ready)
            Menu("Audio Track") { PlaybackMenus.audio(model) }.disabled(!model.ready)
            Menu("Subtitles") { PlaybackMenus.subtitles(model) }.disabled(!model.ready)
            Button(model.muted ? "Unmute" : "Mute") { model.toggleMute() }
            Divider()
            Button("Previous Video") { model.adjacentVideo(-1) }.disabled(!model.canMovePlaylist(-1))
            Button("Next Video") { model.adjacentVideo(1) }.disabled(!model.canMovePlaylist(1))
        }
        CommandMenu("Markers") {
            Button("Add Marker with Note") { model.mark(instant: false) }.disabled(!model.canMark)
            Button("Drop Marker") { model.mark(instant: true) }.disabled(!model.canMark)
            Button("Mark Range Start") { model.setRangeIn() }.disabled(!model.canMark)
            Button("Mark Range End") { model.setRangeOut() }.disabled(!model.canMark || model.rangeIn == nil)
            Divider()
            Button("Previous Marker") { model.adjacentMarker(-1) }.disabled(model.markers.isEmpty)
            Button("Next Marker") { model.adjacentMarker(1) }.disabled(model.markers.isEmpty)
            Divider()
            Button("Edit Categories…") { model.showCategories = true }.disabled(!model.canEditNotes)
            Button("Copy Markers from Another Version…") { model.importMarkers() }.disabled(!model.canMark)
            Button("Copy All Notes") { model.copyNotes() }.disabled(model.document == nil)
        }
        CommandGroup(after: .toolbar) {
            Toggle("Review Sidebar", isOn: $model.showSidebar)
            Toggle("Playlist", isOn: $model.showPlaylist)
            Button("Picture in Picture") { model.engine.togglePictureInPicture() }
                .disabled(!model.ready || !model.engine.pictureInPictureSupported)
            Button(model.pinned ? "Stop Keeping Window on Top" : "Keep Window on Top") { model.togglePinned() }
            Menu("Video Size") { PlaybackMenus.sizing(model) }
        }
        CommandGroup(replacing: .help) {
            Button("Keyboard Shortcuts") { model.showShortcuts = true }
        }
    }
}
