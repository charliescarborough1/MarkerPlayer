import AppKit
import Combine
import CryptoKit
import ImageIO
import MarkerCore
import SwiftUI
import UniformTypeIdentifiers

struct NoteDraft: Identifiable {
    let id = UUID()
    let start: Double
    let end: Double?
    let resume: Bool
    var note = ""
    var category: String
}

struct PlayerMessage: Identifiable {
    let id = UUID()
    var text: String
}

enum LoopMode: String, CaseIterable, Identifiable {
    case off = "Off"
    case file = "Loop File"
    case range = "Loop A–B"
    var id: Self { self }
}

@MainActor
final class PlayerModel: ObservableObject {
    @Published private(set) var video: URL?
    @Published private(set) var info: MediaInfo?
    @Published private(set) var loading = false
    @Published private(set) var playbackError: String?
    @Published private(set) var playback = PlaybackUpdate()
    @Published private(set) var subtitle = ""
    @Published private(set) var document: MarkerDocument? {
        didSet { markers = document?.sortedMarkers ?? [] }
    }
    @Published private(set) var markers: [ReviewMarker] = []
    @Published private(set) var savingBlocked = false
    @Published private(set) var sidecarURL: URL?
    @Published private(set) var rangeIn: Double?
    @Published private(set) var loopMode: LoopMode = .off
    @Published private(set) var loopA: Double?
    @Published private(set) var loopB: Double?
    @Published private(set) var playlist: [URL] = []
    @Published private(set) var recent: [URL] = []
    @Published private(set) var selectedMarker: UUID?
    @Published private(set) var audioSelection: Int?
    @Published private(set) var subtitleSelection: Int?
    @Published private(set) var externalSubtitleName: String?
    @Published private(set) var subtitleDelay: Double = 0
    @Published private(set) var speed: Double = 1
    @Published private(set) var volume: Double = 1
    @Published private(set) var muted = false
    @Published private(set) var pinned = false
    @Published private(set) var canUndo = false
    @Published private(set) var canRedo = false
    @Published var draft: NoteDraft?
    @Published var notice: PlayerMessage?
    @Published var problem: PlayerMessage?
    @Published var sizing: VideoSizing = .fit
    @Published private(set) var interaction = UUID()
    @Published var showSidebar = true
    @Published var showPlaylist = false
    @Published var showGoTo = false
    @Published var showCategories = false
    @Published var showShortcuts = false
    @Published var editingMarker: ReviewMarker?
    @Published var pauseForNote: Bool {
        didSet { defaults.set(pauseForNote, forKey: "pauseForNote") }
    }

    let engine: any PlaybackEngine
    weak var window: NSWindow? {
        didSet { window?.level = pinned ? .floating : .normal }
    }

    private let defaults: UserDefaults
    private var store: MarkerStore?
    private var externalSubtitles: SubtitleTrack?
    private var externalSelected = false
    private var openTask: Task<Void, Never>?
    private var maintenance: Timer?
    private var currentGeneration = UUID()
    private var undoStack: [MarkerDocument] = []
    private var redoStack: [MarkerDocument] = []
    private var lastCategory: String?
    private var resumePositions: [String: Double]
    private var looping = false
    private var lastResumeWrite = Date.distantPast
    // If both the sidecar write and recovery write fail, retain the attempted
    // revision for an explicit retry or export.
    @Published private(set) var unsaved: MarkerDocument?

    static let fileExtensions: Set<String> = [
        "mp4", "m4v", "mov", "qt", "mpg", "mpeg", "m2v", "m2ts", "mts", "ts",
        "mkv", "avi", "webm", "wmv", "flv", "ogv", "vob", "3gp", "3g2", "dv"
    ]

    init() {
        let preferences = UserDefaults.standard
        engine = AVPlayback()
        defaults = preferences
        resumePositions = (preferences.dictionary(forKey: "resumePositions") as? [String: Double]) ?? [:]
        _pauseForNote = Published(initialValue: preferences.object(forKey: "pauseForNote") as? Bool ?? true)
        recent = (preferences.stringArray(forKey: "recentFiles") ?? []).map { URL(fileURLWithPath: $0) }
        if let savedVolume = defaults.object(forKey: "volume") as? Double {
            volume = min(1, max(0, savedVolume))
        }
        muted = defaults.bool(forKey: "muted")
        engine.setVolume(Float(volume), muted: muted)
        engine.onUpdate = { [weak self] in self?.receive($0) }
        engine.onEnd = { [weak self] in self?.finished() }
        engine.onError = { [weak self] message in self?.showProblem(message) }
        engine.restoreWindow = { [weak self] in
            NSApp.activate(ignoringOtherApps: true)
            self?.window?.makeKeyAndOrderFront(nil)
        }
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.maintain() }
        }
        RunLoop.main.add(timer, forMode: .common)
        maintenance = timer
    }

    deinit { maintenance?.invalidate() }

    var ready: Bool { info != nil }
    var duration: Double { info?.duration ?? 0 }
    var rate: Double { info?.frameRate ?? 0 }
    var categories: [MarkerCategory] { document?.categories ?? MarkerCategory.defaults }
    var canEditNotes: Bool { document != nil && !savingBlocked && unsaved == nil }
    var canMark: Bool { ready && canEditNotes }
    var externalSubtitlesSelected: Bool { externalSelected }

    func openFilesPanel() {
        let panel = NSOpenPanel()
        panel.title = "Open Video"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        show(panel) { [weak self] in self?.openItems(panel.urls) }
    }

    func openFolderPanel() {
        let panel = NSOpenPanel()
        panel.title = "Open Folder as Playlist"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        show(panel) { [weak self] in self?.openItems(panel.urls) }
    }

    func openItems(_ items: [URL]) {
        var files: [URL] = []
        for item in items where item.isFileURL {
            var directory: ObjCBool = false
            let exists = FileManager.default.fileExists(atPath: item.path, isDirectory: &directory)
            if exists, directory.boolValue {
                do {
                    files += try FileManager.default.contentsOfDirectory(
                        at: item, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]
                    ).filter {
                        Self.fileExtensions.contains($0.pathExtension.lowercased()) &&
                        (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
                    }.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
                } catch {
                    showProblem("The folder couldn’t be opened.\n\(error.localizedDescription)")
                    return
                }
            } else {
                files.append(item.standardizedFileURL)
            }
        }
        var seen: Set<URL> = []
        files = files.filter { seen.insert($0).inserted }
        guard let first = files.first else {
            showProblem("The selection doesn’t contain any video files.")
            return
        }
        guard canLeaveVideo() else { return }
        playlist = files
        if files.count > 1 { showPlaylist = true }
        openVideo(first)
    }

    func openVideo(_ url: URL) {
        guard url.isFileURL, canLeaveVideo() else { return }
        persistResume()
        abandonDraft(resume: false)
        openTask?.cancel()
        let token = UUID()
        currentGeneration = token
        engine.close()
        MPNowPlaying.clear()

        video = url
        info = nil
        loading = true
        playbackError = nil
        playback = PlaybackUpdate()
        subtitle = ""
        document = nil
        savingBlocked = false
        store = nil
        sidecarURL = nil
        selectedMarker = nil
        rangeIn = nil
        loopMode = .off
        loopA = nil
        loopB = nil
        audioSelection = nil
        subtitleSelection = nil
        subtitleDelay = 0
        externalSubtitleName = nil
        externalSubtitles = nil
        externalSelected = false
        notice = nil
        clearHistory()
        window?.representedURL = url

        let resume = resumePositions[url.path] ?? 0
        openTask = Task { [weak self] in
            guard let self else { return }
            do {
                guard Self.fileExtensions.contains(url.pathExtension.lowercased()) else { throw PlaybackIssue.unsupported }
                let media = try await self.engine.open(url, at: resume)
                guard self.currentGeneration == token, !Task.isCancelled else { return }
                self.info = media
                self.playback.position = min(resume, media.duration)
                self.loading = false
                self.audioSelection = self.engine.selectedAudio
                self.subtitleSelection = self.engine.selectedSubtitle
                self.bindSidecar(to: url)
                self.addRecent(url)
                self.engine.play(rate: Float(self.speed))
                self.playback.playing = true
                self.updateNowPlaying()
            } catch is CancellationError {
                return
            } catch {
                guard self.currentGeneration == token, !Task.isCancelled else { return }
                self.loading = false
                self.playbackError = "This file couldn’t be played by AVFoundation. Try a local MP4 or MOV with H.264 video and AAC audio.\n\(error.localizedDescription)"
                self.bindSidecar(to: url)
            }
        }
    }

    private func addRecent(_ url: URL) {
        recent.removeAll { $0 == url }
        recent.insert(url, at: 0)
        recent = Array(recent.prefix(15))
        defaults.set(recent.map(\.path), forKey: "recentFiles")
        NSDocumentController.shared.noteNewRecentDocumentURL(url)
    }

    func clearRecent() {
        recent.removeAll()
        defaults.removeObject(forKey: "recentFiles")
        NSDocumentController.shared.clearRecentDocuments(nil)
    }

    private func canLeaveVideo() -> Bool {
        guard unsaved == nil else {
            showProblem("A marker change is still unsaved. Retry saving it or export a recovery copy before switching videos.")
            return false
        }
        guard draft == nil else {
            showProblem("Save or cancel the marker note before switching videos.")
            return false
        }
        return true
    }

    func adjacentVideo(_ offset: Int) {
        guard let video, let index = playlist.firstIndex(of: video),
              playlist.indices.contains(index + offset) else { return }
        openVideo(playlist[index + offset])
    }

    func canMovePlaylist(_ offset: Int) -> Bool {
        guard let video, let index = playlist.firstIndex(of: video) else { return false }
        return playlist.indices.contains(index + offset)
    }

    func reorder(_ source: IndexSet, to destination: Int) {
        playlist.move(fromOffsets: source, toOffset: destination)
    }

    func movePlaylistItem(_ url: URL, by offset: Int) {
        guard let index = playlist.firstIndex(of: url), playlist.indices.contains(index + offset) else { return }
        playlist.swapAt(index, index + offset)
    }

    private func receive(_ update: PlaybackUpdate) {
        playback = update
        let time = (engine.displayedFrame?.seconds ?? update.position) - subtitleDelay
        let caption = externalSelected ? externalSubtitles?.text(at: time) ?? "" : engine.subtitle(at: time)
        if subtitle != caption { subtitle = caption }
        if looping, let a = loopA, let b = loopB, update.position < b && update.position >= a - 0.2 {
            looping = false
        }
        if update.playing, loopMode == .range, let b = loopB, update.position >= b { loopBack() }
    }

    func togglePlayback() {
        guard ready else { return }
        if playback.playing {
            engine.pause()
            playback.playing = false
            persistResume()
        } else {
            if playback.position >= duration - 0.001 { seek(0) }
            engine.play(rate: Float(speed))
            playback.playing = true
        }
        updateNowPlaying()
    }

    func setPlaying(_ value: Bool) {
        if value != playback.playing { togglePlayback() }
    }

    func seek(_ seconds: Double, keepSelection: Bool = false) {
        guard ready, seconds.isFinite else { return }
        if !keepSelection { selectedMarker = nil }
        let target = min(max(0, seconds), duration)
        engine.seek(to: target)
        playback.position = target
        refreshCaption()
        updateNowPlaying()
    }

    func jump(_ seconds: Double) { seek(playback.position + seconds) }

    func step(_ count: Int) {
        guard ready else { return }
        selectedMarker = nil
        engine.step(count)
        playback.playing = false
        updateNowPlaying()
    }

    func setSpeed(_ newValue: Double) {
        speed = min(3, max(0.25, newValue))
        if playback.playing { engine.play(rate: Float(speed)) }
        updateNowPlaying()
    }

    func setVolume(_ newValue: Double) {
        volume = min(1, max(0, newValue))
        if muted && volume > 0 { muted = false }
        updateVolume()
    }

    func toggleMute() {
        muted.toggle()
        updateVolume()
    }

    private func updateVolume() {
        engine.setVolume(Float(volume), muted: muted)
        defaults.set(volume, forKey: "volume")
        defaults.set(muted, forKey: "muted")
    }

    func toggleFullScreen() { window?.toggleFullScreen(nil) }

    func togglePinned() {
        pinned.toggle()
        window?.level = pinned ? .floating : .normal
    }

    func markLoopA() {
        guard let seconds = currentFrameTime() else { return }
        loopA = seconds
        if let loopB, loopB <= seconds {
            self.loopB = nil
            if loopMode == .range { setLoop(.off) }
        }
        notice = PlayerMessage(text: "Loop A set at \(MediaClock.timecode(at: seconds, rate: rate)).")
    }

    func markLoopB() {
        guard let seconds = currentFrameTime() else { return }
        guard let loopA, seconds > loopA else {
            showProblem("Set point A first, then set B on a later frame.")
            return
        }
        loopB = seconds
        setLoop(.range)
    }

    func setLoop(_ mode: LoopMode) {
        if mode == .range && (loopA == nil || loopB == nil) {
            showProblem("Set points A and B before turning on the range loop.")
            return
        }
        loopMode = mode
        looping = false
        engine.setLoopEnd(mode == .range ? loopB : nil) { [weak self] in self?.loopBack() }
        if mode == .range, let loopA, let loopB,
           playback.position < loopA || playback.position >= loopB {
            seek(loopA)
        }
    }

    private func loopBack() {
        guard loopMode == .range, playback.playing, !looping, let loopA else { return }
        looping = true
        seek(loopA)
    }

    private func finished() {
        switch loopMode {
        case .range:
            if let loopA { seek(loopA); engine.play(rate: Float(speed)) }
        case .file:
            seek(0)
            engine.play(rate: Float(speed))
        case .off:
            playback.playing = false
            if let video { resumePositions.removeValue(forKey: video.path); saveResumePreferences() }
            if canMovePlaylist(1), unsaved == nil, draft == nil { adjacentVideo(1) }
        }
        updateNowPlaying()
    }

    private func maintain() {
        if let store { applyDisk(store.poll()) }
        if ready && Date().timeIntervalSince(lastResumeWrite) >= 3 {
            persistResume()
            if playback.playing { updateNowPlaying() }
        }
    }

    func persistResume() {
        guard let video, ready else { return }
        let position = playback.position
        if !playback.playing && position >= duration - 0.15 {
            resumePositions.removeValue(forKey: video.path)
        } else {
            resumePositions[video.path] = max(0, position)
        }
        saveResumePreferences()
    }

    private func saveResumePreferences() {
        defaults.set(resumePositions, forKey: "resumePositions")
        lastResumeWrite = Date()
    }

    private func updateNowPlaying() {
        guard let video, ready else { return }
        MPNowPlaying.update(title: video.deletingPathExtension().lastPathComponent, duration: duration,
                            position: playback.position, speed: playback.playing ? speed : 0)
    }

    func selectAudio(_ id: Int?, automatic: Bool = false) {
        engine.selectAudio(id, automatic: automatic)
        audioSelection = engine.selectedAudio
    }

    func selectSubtitle(_ id: Int?) {
        externalSelected = false
        subtitleSelection = id
        engine.selectSubtitle(id)
        refreshCaption()
    }

    func selectExternalSubtitle() {
        guard externalSubtitles != nil else { return }
        engine.selectSubtitle(nil)
        subtitleSelection = nil
        externalSelected = true
        refreshCaption()
    }

    func openSubtitles() {
        guard ready else { return }
        let panel = NSOpenPanel()
        panel.title = "Load External Subtitles"
        panel.allowedContentTypes = [UTType(filenameExtension: "srt") ?? .plainText]
        let token = currentGeneration
        show(panel) { [weak self] in
            guard let self, self.currentGeneration == token, let url = panel.url else { return }
            do {
                self.externalSubtitles = try SubtitleTrack(srt: Data(contentsOf: url))
                self.externalSubtitleName = url.lastPathComponent
                self.selectExternalSubtitle()
            } catch { self.showProblem(error.localizedDescription) }
        }
    }

    func setSubtitleDelay(_ value: Double) {
        subtitleDelay = min(5, max(-5, value))
        refreshCaption()
    }

    private func refreshCaption() {
        let seconds = (engine.displayedFrame?.seconds ?? playback.position) - subtitleDelay
        subtitle = externalSelected ? externalSubtitles?.text(at: seconds) ?? "" : engine.subtitle(at: seconds)
    }

    func saveFrame() {
        guard let frame = engine.displayedFrame else {
            showProblem("Wait for a video frame to appear before saving an image.")
            return
        }
        let panel = NSSavePanel()
        panel.title = "Save Current Frame"
        panel.allowedContentTypes = [.png]
        let stamp = MediaClock.timecode(at: frame.seconds, rate: rate).replacingOccurrences(of: ":", with: "-")
        panel.nameFieldStringValue = (video?.deletingPathExtension().lastPathComponent ?? "frame") + "-" + stamp + ".png"
        show(panel) { [weak self] in
            guard let self, let url = panel.url, self.isOutputAllowed(url) else { return }
            let bytes = NSMutableData()
            guard let output = CGImageDestinationCreateWithData(bytes, UTType.png.identifier as CFString, 1, nil) else {
                self.showProblem("The PNG encoder couldn’t start.")
                return
            }
            CGImageDestinationAddImage(output, frame.image, nil)
            guard CGImageDestinationFinalize(output) else {
                self.showProblem("The PNG image couldn’t be encoded.")
                return
            }
            do { try (bytes as Data).write(to: url, options: .atomic) }
            catch { self.showProblem(error.localizedDescription) }
        }
    }

    private func fallback(for video: URL) -> URL {
        let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let key = SHA256.hash(data: Data(video.standardizedFileURL.path.utf8))
            .map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent("MarkerPlayer/Sidecars", isDirectory: true)
            .appendingPathComponent(key, isDirectory: true)
            .appendingPathComponent(video.lastPathComponent + ".markers.json")
    }

    private func bindSidecar(to video: URL) {
        let store = MarkerStore(video: video, fallback: fallback(for: video))
        self.store = store
        let initial = store.open()
        sidecarURL = store.url
        applyDisk(initial)
    }

    private func normalized(_ document: MarkerDocument?) -> MarkerDocument? {
        guard let video else { return document }
        var result = document ?? MarkerDocument(videoFileName: video.lastPathComponent)
        result.videoFileName = video.lastPathComponent
        if ready {
            result.duration = duration
            result.frameRate = rate
            result.markers = result.markers.map { $0.refreshed(frameRate: rate) }
        }
        return result
    }

    private func applyDisk(_ update: MarkerStore.Update) {
        switch update {
        case .unchanged: return
        case .message(let text):
            notice = PlayerMessage(text: text)
        case .loaded(let data, let message):
            document = normalized(data)
            savingBlocked = false
            clearHistory()
            if let message { notice = PlayerMessage(text: message) }
        case .blocked(let reason):
            savingBlocked = true
            clearHistory()
            notice = PlayerMessage(text: reason)
        }
    }

    private func clearHistory() {
        undoStack.removeAll()
        redoStack.removeAll()
        canUndo = false
        canRedo = false
    }

    @discardableResult
    private func commit(_ value: MarkerDocument, recordingUndo: Bool = true) -> Bool {
        guard let store, let previous = document, let candidate = normalized(value), !savingBlocked else { return false }
        guard previous != candidate else { return true }
        do {
            let result = try store.save(candidate)
            sidecarURL = store.url
            switch result {
            case .saved(let message):
                document = candidate
                unsaved = nil
                if recordingUndo {
                    undoStack.append(previous)
                    redoStack.removeAll()
                }
                canUndo = !undoStack.isEmpty
                canRedo = !redoStack.isEmpty
                if let message { notice = PlayerMessage(text: message) }
                return true
            case .conflict(let external, let recovery):
                applyDisk(external)
                unsaved = nil
                let text = "The sidecar changed while you were editing. Your attempted edit was preserved here:\n\(recovery.path)"
                notice = PlayerMessage(text: text)
                showProblem(text)
            }
        } catch {
            sidecarURL = store.url
            unsaved = candidate
            showProblem("The marker change couldn’t be saved. Retry saving or export a recovery copy.\n\(error.localizedDescription)")
        }
        return false
    }

    func retrySaving() {
        if let unsaved { commit(unsaved) }
    }

    func saveRecoveryCopy() {
        guard let unsaved else { return }
        let panel = NSSavePanel()
        panel.title = "Save Marker Recovery Copy"
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = (video?.lastPathComponent ?? "Markers") + ".recovery.markers.json"
        show(panel) { [weak self] in
            guard let self, let url = panel.url, self.isOutputAllowed(url) else { return }
            do {
                try unsaved.encoded().write(to: url, options: .atomic)
                self.unsaved = nil
                self.notice = PlayerMessage(text: "Recovery markers saved to \(url.path).")
            } catch { self.showProblem(error.localizedDescription) }
        }
    }

    func undo() {
        guard !savingBlocked, unsaved == nil, let target = undoStack.last, let previous = document else { return }
        if commit(target, recordingUndo: false) {
            undoStack.removeLast()
            redoStack.append(previous)
        }
        canUndo = !undoStack.isEmpty
        canRedo = !redoStack.isEmpty
    }

    func redo() {
        guard !savingBlocked, unsaved == nil, let target = redoStack.last, let previous = document else { return }
        if commit(target, recordingUndo: false) {
            redoStack.removeLast()
            undoStack.append(previous)
        }
        canUndo = !undoStack.isEmpty
        canRedo = !redoStack.isEmpty
    }

    private func currentFrameTime() -> Double? {
        guard ready, let frame = engine.displayedFrame else {
            showProblem("Wait for a video frame to appear first.")
            return nil
        }
        return max(0, frame.seconds)
    }

    private var defaultCategory: String {
        if let lastCategory, categories.contains(where: { $0.name == lastCategory }) { return lastCategory }
        return categories.first(where: { $0.name == "Other" })?.name ?? categories[0].name
    }

    func mark(instant: Bool) {
        guard draft == nil, canMark, let start = currentFrameTime() else { return }
        if instant {
            addMarker(start: start, end: nil, note: "", category: defaultCategory)
        } else {
            beginNote(start: start, end: nil)
        }
    }

    func setRangeIn() {
        guard draft == nil, canMark, let start = currentFrameTime() else { return }
        rangeIn = start
    }

    func setRangeOut() {
        guard draft == nil, canMark, let end = currentFrameTime() else { return }
        guard let start = rangeIn, end > start else {
            showProblem("Press I on the first frame, then O on a later frame to finish the range.")
            return
        }
        beginNote(start: start, end: end)
    }

    func cancelRange() { rangeIn = nil }

    private func beginNote(start: Double, end: Double?) {
        let resume = pauseForNote && playback.playing
        if resume { setPlaying(false) }
        draft = NoteDraft(start: start, end: end, resume: resume, category: defaultCategory)
    }

    func saveDraft() {
        guard let draft else { return }
        guard canMark else {
            showProblem("The marker file is unavailable for saving. Your text is still in the note field.")
            return
        }
        let saved = addMarker(start: draft.start, end: draft.end, note: draft.note, category: draft.category)
        guard saved || unsaved != nil else { return }
        if draft.end != nil { rangeIn = nil }
        lastCategory = draft.category
        abandonDraft(resume: true)
    }

    func abandonDraft(resume: Bool = true) {
        let shouldResume = draft?.resume == true && resume
        draft = nil
        if shouldResume { setPlaying(true) }
    }

    @discardableResult
    private func addMarker(start: Double, end: Double?, note: String, category: String) -> Bool {
        guard var updated = document else { return false }
        let chosen = updated.categories.contains(where: { $0.name == category }) ? category : defaultCategory
        let marker = ReviewMarker(start: start, end: end, frameRate: rate, category: chosen, note: note)
        updated.markers.append(marker)
        guard commit(updated) else { return false }
        selectedMarker = marker.id
        return true
    }

    func jumpToMarker(_ marker: ReviewMarker) {
        selectedMarker = marker.id
        seek(marker.start + 0.000_001, keepSelection: true)
    }

    func adjacentMarker(_ direction: Int) {
        let all = markers
        let time = engine.displayedFrame?.seconds ?? playback.position
        if let selectedMarker, let index = all.firstIndex(where: { $0.id == selectedMarker }),
           abs(time - all[index].start) < 0.12 {
            let next = index + direction
            if all.indices.contains(next) { jumpToMarker(all[next]) }
            return
        }
        let target = direction > 0
            ? all.first { $0.start > time + 0.000_1 }
            : all.last { $0.start < time - 0.000_1 }
        if let target { jumpToMarker(target) }
    }

    @discardableResult
    func changeMarker(_ marker: ReviewMarker) -> Bool {
        guard canEditNotes, var updated = document,
              let index = updated.markers.firstIndex(where: { $0.id == marker.id }) else { return false }
        let previous = updated.markers[index]
        guard previous != marker else { return true }
        var edit = marker.refreshed(frameRate: updated.frameRate)
        if !categories.contains(where: { $0.name == edit.category }) { edit.category = defaultCategory }
        edit.changed = Date()
        updated.markers[index] = edit
        return commit(updated)
    }

    func toggleDone(_ id: UUID) {
        guard var marker = document?.markers.first(where: { $0.id == id }) else { return }
        marker.done.toggle()
        changeMarker(marker)
    }

    func deleteMarker(_ id: UUID) {
        guard unsaved == nil, var updated = document else { return }
        updated.markers.removeAll { $0.id == id }
        if commit(updated), selectedMarker == id { selectedMarker = nil }
    }

    @discardableResult
    func updateCategories(_ categories: [MarkerCategory], renames: [String: String]) -> Bool {
        guard canEditNotes, var updated = document, let first = categories.first else { return false }
        updated.categories = categories
        let names = Set(categories.map(\.name))
        let fallback = names.contains("Other") ? "Other" : first.name
        for index in updated.markers.indices {
            let old = updated.markers[index].category
            let new = renames[old] ?? (names.contains(old) ? old : fallback)
            if old != new {
                updated.markers[index].category = new
                updated.markers[index].changed = Date()
            }
        }
        return commit(updated)
    }

    func importMarkers() {
        guard document != nil, canMark else { return }
        let panel = NSOpenPanel()
        panel.title = "Copy Markers from Another Version"
        panel.message = "Choose the older video or its marker JSON file."
        let token = currentGeneration
        show(panel) { [weak self] in
            guard let self, self.currentGeneration == token, let url = panel.url, var updated = self.document else { return }
            do {
                let source: MarkerDocument
                if url.pathExtension.lowercased() == "json" {
                    source = try MarkerDocument.decode(Data(contentsOf: url))
                } else {
                    let old = MarkerStore(video: url, fallback: self.fallback(for: url))
                    switch old.open() {
                    case .loaded(let data?, _): source = data
                    case .blocked(let reason): self.showProblem(reason); return
                    default: self.showProblem("That video doesn’t have a marker sidecar."); return
                    }
                }
                let existing = Set(updated.markers.map(\.id))
                let additions = source.markers.filter { !existing.contains($0.id) }
                guard !additions.isEmpty else {
                    self.notice = PlayerMessage(text: "No new markers were found in that version.")
                    return
                }
                let names = Set(updated.categories.map(\.name))
                let used = Set(additions.map(\.category))
                updated.categories += source.categories.filter { used.contains($0.name) && !names.contains($0.name) }
                updated.markers += additions.map { $0.refreshed(frameRate: updated.frameRate) }
                if self.commit(updated) {
                    let outOfBounds = additions.filter { ($0.end ?? $0.start) > self.duration }.count
                    self.notice = PlayerMessage(text: outOfBounds > 0
                        ? "Copied \(additions.count) markers. \(outOfBounds) extend beyond this cut."
                        : "Copied \(additions.count) markers from the other version.")
                }
            } catch { self.showProblem("The source marker file couldn’t be read.\n\(error.localizedDescription)") }
        }
    }

    func export(_ format: MarkerExport) {
        guard let document else { return }
        let panel = NSSavePanel()
        panel.title = "Export \(format.title)"
        panel.allowedContentTypes = [UTType(filenameExtension: format.fileExtension) ?? .plainText]
        panel.nameFieldStringValue = (video?.lastPathComponent ?? "Markers") + ".notes." + format.fileExtension
        show(panel) { [weak self] in
            guard let self, let url = panel.url, self.isOutputAllowed(url) else { return }
            do { try Data(format.render(document).utf8).write(to: url, options: .atomic) }
            catch { self.showProblem(error.localizedDescription) }
        }
    }

    func copyNotes() {
        guard let document else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(MarkerExport.markdown.render(document), forType: .string)
        notice = PlayerMessage(text: "Copied \(document.markers.count) markers as Markdown.")
    }

    func revealSidecar() {
        guard let sidecarURL else { return }
        if FileManager.default.fileExists(atPath: sidecarURL.path) {
            NSWorkspace.shared.activateFileViewerSelecting([sidecarURL])
        } else {
            notice = PlayerMessage(text: "A marker file is created when you save the first marker change.")
        }
    }

    private func isOutputAllowed(_ url: URL) -> Bool {
        let sourcePaths = playlist + recent + [video, store?.adjacentURL, store?.fallbackURL].compactMap { $0 }
        let resolved = url.resolvingSymlinksInPath().standardizedFileURL
        guard !sourcePaths.contains(where: { $0.resolvingSymlinksInPath().standardizedFileURL == resolved }) else {
            showProblem("Choose a separate file so the source video and marker sidecars stay intact.")
            return false
        }
        return true
    }

    var enteringText: Bool {
        draft != nil || editingMarker != nil || showGoTo || showCategories ||
        (window?.isKeyWindow == true && window?.firstResponder is NSTextView)
    }

    func revealControls() { interaction = UUID() }

    func showProblem(_ message: String) { problem = PlayerMessage(text: message) }

    private func show(_ panel: NSSavePanel, confirmed: @escaping () -> Void) {
        if let window {
            panel.beginSheetModal(for: window) { response in
                if response == .OK { confirmed() }
            }
        } else if panel.runModal() == .OK {
            confirmed()
        }
    }
}
