import AppKit
import MarkerCore
import SwiftUI
import UniformTypeIdentifiers

enum PlayerStyle {
    static let background = Color(red: 0.075, green: 0.080, blue: 0.090)
    static let panel = Color(red: 0.10, green: 0.105, blue: 0.12)
    static let raised = Color(red: 0.14, green: 0.146, blue: 0.165)
    static let line = Color.white.opacity(0.095)
    static let secondary = Color(white: 0.68)
    static let accent = Color(red: 1, green: 0.60, blue: 0.43)

    static func categoryColor(_ hex: String) -> Color {
        let value = UInt32(hex.dropFirst(), radix: 16) ?? 0xbfc7d2
        return Color(red: Double((value >> 16) & 255) / 255, green: Double((value >> 8) & 255) / 255,
                     blue: Double(value & 255) / 255)
    }

    static func colorCode(_ color: Color) -> String {
        guard let components = NSColor(color).usingColorSpace(.sRGB) else { return "#BFC7D2" }
        let values = [components.redComponent, components.greenComponent, components.blueComponent]
            .map { Int((min(1, max(0, $0)) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", values[0], values[1], values[2])
    }
}

struct IconButton: View {
    let icon: String
    let title: String
    var highlighted = false
    var side: CGFloat = 30
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .medium))
                .frame(width: side, height: side)
                .background(highlighted ? PlayerStyle.accent.opacity(0.14) : Color.clear,
                            in: RoundedRectangle(cornerRadius: 6))
                .foregroundStyle(highlighted ? PlayerStyle.accent : Color.white.opacity(0.82))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel(Text(title))
    }
}

struct PlayerScreen: View {
    @ObservedObject var model: PlayerModel
    @State private var importTarget = false

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().overlay(PlayerStyle.line)
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    PlaybackStage(model: model)
                    if model.showPlaylist {
                        Divider()
                        PlaylistView(model: model)
                    }
                    if model.unsaved != nil { recoveryBar }
                }
                if model.showSidebar {
                    Divider()
                    MarkerSidebar(model: model)
                        .frame(width: 328)
                }
            }
            .frame(maxHeight: .infinity)
        }
        .frame(minWidth: 880, minHeight: 545)
        .background(PlayerStyle.background)
        .tint(PlayerStyle.accent)
        .background {
            WindowReader { model.window = $0 }
        }
        .overlay {
            if importTarget {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(PlayerStyle.accent, style: StrokeStyle(lineWidth: 2, dash: [8, 5]))
                    .padding(8)
                    .allowsHitTesting(false)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $importTarget, perform: acceptDrop)
        .sheet(isPresented: $model.showGoTo) { GoToSheet(model: model) }
        .sheet(isPresented: $model.showCategories) { CategorySheet(model: model) }
        .sheet(isPresented: $model.showShortcuts) { ShortcutsSheet() }
        .sheet(item: $model.editingMarker) { marker in MarkerEditor(model: model, marker: marker) }
        .alert("MarkerPlayer", isPresented: Binding(
            get: { model.problem != nil }, set: { if !$0 { model.problem = nil } }
        )) {
            Button("OK", role: .cancel) { model.problem = nil }
        } message: {
            Text(model.problem?.text ?? "")
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: "play.square.fill")
                .font(.system(size: 19, weight: .medium))
                .foregroundStyle(PlayerStyle.accent)
                .accessibilityHidden(true)
            Text("MarkerPlayer")
                .font(.system(size: 14, weight: .semibold))
                .fixedSize()
            if let video = model.video {
                Rectangle().fill(PlayerStyle.line).frame(width: 1, height: 17)
                Text(video.lastPathComponent)
                    .font(.system(size: 12))
                    .foregroundStyle(PlayerStyle.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(video.path)
            }
            Spacer()
            IconButton(icon: "folder", title: "Open Video (⌘O)") { model.openFilesPanel() }
            IconButton(icon: "list.bullet", title: "Toggle Playlist", highlighted: model.showPlaylist) { model.showPlaylist.toggle() }
            IconButton(icon: "sidebar.right", title: "Toggle Review Sidebar", highlighted: model.showSidebar) { model.showSidebar.toggle() }
        }
        .padding(.leading, 83)
        .padding(.trailing, 14)
        .frame(height: 49)
        .background(PlayerStyle.panel)
    }

    private var recoveryBar: some View {
        HStack {
            Label("Unsaved marker changes", systemImage: "exclamationmark.circle")
                .foregroundStyle(PlayerStyle.accent)
            Spacer()
            Button("Retry Save") { model.retrySaving() }
            Button("Save Recovery Copy…") { model.saveRecoveryCopy() }
        }
        .font(.callout)
        .padding(10)
        .background(PlayerStyle.panel)
    }

    private func acceptDrop(_ providers: [NSItemProvider]) -> Bool {
        guard !providers.isEmpty else { return false }
        Task { @MainActor in
            var urls: [URL] = []
            for provider in providers {
                if let url = await fileURL(from: provider) { urls.append(url) }
            }
            if !urls.isEmpty { model.openItems(urls) }
        }
        return true
    }

    private func fileURL(from provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                if let url = item as? URL {
                    continuation.resume(returning: url)
                } else if let data = item as? Data {
                    continuation.resume(returning: URL(dataRepresentation: data, relativeTo: nil))
                } else if let string = item as? String {
                    continuation.resume(returning: URL(string: string))
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }
}

private struct WindowReader: NSViewRepresentable {
    let found: (NSWindow?) -> Void

    func makeNSView(context: Context) -> ReaderView {
        let view = ReaderView()
        view.found = found
        return view
    }

    func updateNSView(_ nsView: ReaderView, context: Context) { nsView.found = found }

    final class ReaderView: NSView {
        var found: ((NSWindow?) -> Void)?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let window = self.window
            DispatchQueue.main.async { [weak self, weak window] in self?.found?(window) }
        }
    }
}

private struct VideoSurface: NSViewRepresentable {
    let engine: any PlaybackEngine
    var sizing: VideoSizing

    func makeNSView(context: Context) -> Surface {
        let view = Surface()
        view.engine = engine
        engine.attach(to: view)
        return view
    }

    func updateNSView(_ view: Surface, context: Context) {
        view.sizing = sizing
        view.updateLayout()
    }

    final class Surface: NSView {
        weak var engine: (any PlaybackEngine)?
        var sizing: VideoSizing = .fit

        override func layout() {
            super.layout()
            updateLayout()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            updateLayout()
        }

        override func viewDidChangeBackingProperties() {
            super.viewDidChangeBackingProperties()
            updateLayout()
        }

        func updateLayout() {
            engine?.layout(in: bounds, scale: window?.backingScaleFactor ?? 1, sizing: sizing)
        }
    }
}

private struct PlaybackStage: View {
    @ObservedObject var model: PlayerModel
    @State private var controlsVisible = true
    @State private var hoveringControls = false
    @State private var hideTask: Task<Void, Never>?
    @FocusState private var noteFocused: Bool

    var body: some View {
        ZStack {
            Color.black
            VideoSurface(engine: model.engine, sizing: model.sizing)
                .accessibilityHidden(true)
            if model.video == nil { emptyPlayer }
            if model.loading {
                VStack(spacing: 12) {
                    ProgressView().controlSize(.small)
                    Text("Opening video…").foregroundStyle(PlayerStyle.secondary)
                }
            }
            if let error = model.playbackError {
                VStack(spacing: 14) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 28))
                        .foregroundStyle(PlayerStyle.accent)
                    Text("Video couldn’t be opened").font(.title3.weight(.semibold))
                    Text(error).font(.callout).foregroundStyle(PlayerStyle.secondary).multilineTextAlignment(.center)
                    Button("Open Another Video…") { model.openFilesPanel() }
                }
                .padding(34)
                .frame(maxWidth: 465)
            }
            VStack {
                Spacer()
                if !model.subtitle.isEmpty {
                    Text(model.subtitle)
                        .font(.system(size: 20, weight: .medium))
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.white)
                        .padding(.vertical, 5).padding(.horizontal, 11)
                        .background(.black.opacity(0.78), in: RoundedRectangle(cornerRadius: 4))
                        .padding(.horizontal, 24)
                        .padding(.bottom, controlsVisible ? 100 : 26)
                        .allowsHitTesting(false)
                }
            }
            if let message = model.notice, model.draft == nil {
                VStack {
                    noticeBanner(message.text)
                    Spacer()
                }.padding(14)
            }
            VStack {
                Spacer()
                if let draft = model.draft { noteEntry(draft) }
                if let start = model.rangeIn, model.draft == nil { rangeIndicator(start) }
                TransportControls(model: model)
                    .opacity(controlsVisible ? 1 : 0)
                    .allowsHitTesting(controlsVisible)
                    .onHover { inside in
                        hoveringControls = inside
                        showControls()
                    }
            }
        }
        .onContinuousHover { phase in
            if case .active = phase { showControls() }
        }
        .onChange(of: model.playback.playing) { _, _ in showControls() }
        .onChange(of: model.interaction) { _, _ in showControls() }
        .onChange(of: model.draft?.id) { _, draft in
            noteFocused = draft != nil
            showControls()
        }
        .onDisappear { hideTask?.cancel() }
    }

    private var emptyPlayer: some View {
        VStack(spacing: 13) {
            Image(systemName: "film")
                .font(.system(size: 31, weight: .light))
                .foregroundStyle(PlayerStyle.accent)
                .frame(width: 76, height: 66)
                .background(PlayerStyle.accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 18))
                .overlay { RoundedRectangle(cornerRadius: 18).strokeBorder(PlayerStyle.accent.opacity(0.17)) }
                .accessibilityHidden(true)
            Text("Open a video").font(.system(size: 27, weight: .semibold))
            Text("Drop a video here to start reviewing.")
                .font(.system(size: 13))
                .foregroundStyle(PlayerStyle.secondary)
            HStack(spacing: 16) {
                Button("Open Video…") { model.openFilesPanel() }
                    .buttonStyle(.borderedProminent)
                    .tint(PlayerStyle.accent)
                    .foregroundStyle(.black)
                Button("Open Folder…") { model.openFolderPanel() }
                    .buttonStyle(.plain)
                    .foregroundStyle(PlayerStyle.secondary)
            }
            .padding(.top, 7)
        }
        .padding(.bottom, 46)
    }

    private func noticeBanner(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "info.circle").foregroundStyle(PlayerStyle.accent)
            Text(text)
                .font(.callout)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            IconButton(icon: "xmark", title: "Dismiss Message", side: 21) { model.notice = nil }
        }
        .padding(10)
        .background(PlayerStyle.raised, in: RoundedRectangle(cornerRadius: 8))
    }

    private func rangeIndicator(_ start: Double) -> some View {
        HStack(spacing: 7) {
            Image(systemName: "arrow.left.and.right")
            Text("Range starts at \(MediaClock.timecode(at: start, rate: model.rate)). Press O to set the end.")
            IconButton(icon: "xmark", title: "Cancel Marker Range", side: 22) { model.cancelRange() }
        }
        .font(.caption)
        .padding(.leading, 9)
        .padding(.trailing, 4)
        .background(PlayerStyle.raised, in: RoundedRectangle(cornerRadius: 6))
    }

    private func noteEntry(_ draft: NoteDraft) -> some View {
        HStack(spacing: 8) {
            Image(systemName: draft.end == nil ? "bookmark.fill" : "arrow.left.and.right")
                .foregroundStyle(PlayerStyle.accent)
            Text(MediaClock.timecode(at: draft.start, rate: model.rate))
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(PlayerStyle.secondary)
            TextField("Write a marker note", text: Binding(
                get: { model.draft?.note ?? "" }, set: { model.draft?.note = $0 }
            ))
            .textFieldStyle(.roundedBorder)
            .focused($noteFocused)
            .onSubmit { model.saveDraft() }
            .accessibilityLabel("Marker note")
            Picker("Category", selection: Binding(
                get: { model.draft?.category ?? draft.category }, set: { model.draft?.category = $0 }
            )) {
                ForEach(model.categories) { Text($0.name).tag($0.name) }
            }
            .labelsHidden()
            .accessibilityLabel("Marker category")
            .frame(maxWidth: 122)
            Button("Save") { model.saveDraft() }.buttonStyle(.borderedProminent)
            IconButton(icon: "xmark", title: "Cancel Marker (Esc)") { model.abandonDraft() }
        }
        .padding(9)
        .background(PlayerStyle.panel, in: RoundedRectangle(cornerRadius: 9))
        .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(PlayerStyle.line) }
        .padding(.horizontal, 16)
        .accessibilityElement(children: .contain)
    }

    private func showControls() {
        controlsVisible = true
        hideTask?.cancel()
        guard model.playback.playing, model.draft == nil, !hoveringControls,
              !NSWorkspace.shared.isVoiceOverEnabled else { return }
        hideTask = Task { @MainActor in
            do { try await Task.sleep(for: .seconds(2.6)) }
            catch { return }
            withAnimation(.easeOut(duration: 0.20)) { controlsVisible = false }
        }
    }
}
