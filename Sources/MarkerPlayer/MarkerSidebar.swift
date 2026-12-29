import AppKit
import MarkerCore
import SwiftUI

struct MarkerSidebar: View {
    @ObservedObject var model: PlayerModel
    @State private var search = ""
    @State private var category: String?
    @State private var hideDone = false
    @StateObject private var thumbnails = ThumbnailCache()

    private var results: [ReviewMarker] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return model.markers.filter { marker in
            (!hideDone || !marker.done) &&
            (category == nil || marker.category == category) &&
            (query.isEmpty || marker.note.localizedStandardContains(query) ||
             marker.category.localizedStandardContains(query) || marker.timecode.contains(query))
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            top
            if model.video != nil { filterBar }
            if model.video == nil {
                empty(icon: "bookmark", title: "No video open",
                      detail: "Open a video to start adding review notes.")
            } else if model.savingBlocked && model.document == nil {
                empty(icon: "exclamationmark.shield", title: "Marker file unavailable",
                      detail: "The existing file is protected. See the message beside the video.")
            } else if model.markers.isEmpty {
                empty(icon: "bookmark", title: "No markers yet",
                      detail: "Press M to leave a note on the current frame.")
            } else if results.isEmpty {
                empty(icon: "magnifyingglass", title: "No matching markers",
                      detail: "Change your search or filters.")
            } else {
                ScrollViewReader { scroll in
                    ScrollView {
                        LazyVStack(spacing: 5) {
                            ForEach(results) { marker in
                                markerRow(marker)
                                    .id(marker.id)
                            }
                        }
                        .padding(.horizontal, 10).padding(.vertical, 8)
                    }
                    .onChange(of: model.selectedMarker) { _, selection in
                        if let selection, results.contains(where: { $0.id == selection }) {
                            scroll.scrollTo(selection, anchor: .center)
                        }
                    }
                }
            }
        }
        .background(PlayerStyle.panel)
        .onChange(of: model.video) { _, _ in
            search = ""
            category = nil
            thumbnails.clear()
        }
        .onChange(of: model.categories) { _, new in
            if let category, !new.contains(where: { $0.name == category }) { self.category = nil }
        }
    }

    private var top: some View {
        HStack(spacing: 7) {
            Text("Review notes").font(.system(size: 15, weight: .semibold))
            if !model.markers.isEmpty {
                Text(model.markers.count.formatted())
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(PlayerStyle.secondary)
            }
            Spacer()
            IconButton(icon: "plus", title: "Add Marker with Note (M)", highlighted: model.canMark) { model.mark(instant: false) }
                .disabled(!model.canMark)
            Menu {
                Button("Copy All Notes") { model.copyNotes() }.disabled(model.document == nil)
                Menu("Export Markers") {
                    ForEach(MarkerExport.allCases) { format in
                        Button(format.title + "…") { model.export(format) }
                    }
                }.disabled(model.document == nil)
                Divider()
                Button("Copy Markers from Another Version…") { model.importMarkers() }.disabled(!model.canMark)
                Button("Edit Categories…") { model.showCategories = true }.disabled(!model.canEditNotes)
                Button("Show Sidecar in Finder") { model.revealSidecar() }.disabled(model.sidecarURL == nil)
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 13, weight: .medium))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("Review options")
        }
        .padding(.horizontal, 13)
        .frame(height: 48)
    }

    private var filterBar: some View {
        VStack(spacing: 9) {
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass").foregroundStyle(PlayerStyle.secondary)
                    .accessibilityHidden(true)
                TextField("Search notes", text: $search)
                    .textFieldStyle(.plain)
                    .accessibilityLabel("Search markers")
                if !search.isEmpty {
                    IconButton(icon: "xmark.circle.fill", title: "Clear Search", side: 18) { search = "" }
                }
            }
            .font(.system(size: 12))
            .padding(.horizontal, 8)
            .frame(height: 28)
            .background(PlayerStyle.raised, in: RoundedRectangle(cornerRadius: 6))
            HStack(spacing: 9) {
                Menu {
                    Button("All Categories") { category = nil }
                    Divider()
                    ForEach(model.categories) { choice in
                        Button(choice.name) { category = choice.name }
                    }
                } label: {
                    Label(category ?? "All categories", systemImage: "line.3.horizontal.decrease")
                        .lineLimit(1)
                }
                .menuStyle(.borderlessButton)
                .fixedSize(horizontal: true, vertical: false)
                .accessibilityLabel(Text("Category filter, " + (category ?? "all categories")))
                Spacer(minLength: 6)
                Toggle("Hide done", isOn: $hideDone)
                    .toggleStyle(.checkbox)
                    .fixedSize()
            }
            .font(.system(size: 11))
        }
        .padding(.horizontal, 13)
        .padding(.bottom, 11)
        .overlay(alignment: .bottom) { Rectangle().fill(PlayerStyle.line).frame(height: 1) }
    }

    private func empty(icon: String, title: String, detail: String) -> some View {
        VStack(spacing: 9) {
            Image(systemName: icon)
                .font(.system(size: 25, weight: .light))
                .foregroundStyle(PlayerStyle.secondary)
                .accessibilityHidden(true)
            Text(title).font(.system(size: 14, weight: .medium))
            Text(detail)
                .font(.system(size: 12))
                .foregroundStyle(PlayerStyle.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 25)
        .padding(.vertical, 40)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private func markerRow(_ marker: ReviewMarker) -> some View {
        let color = PlayerStyle.categoryColor(model.categories.first { $0.name == marker.category }?.color ?? "#BFC7D2")
        let selected = model.selectedMarker == marker.id
        return HStack(spacing: 8) {
            Button { model.jumpToMarker(marker) } label: {
                HStack(spacing: 8) {
                    MarkerThumbnail(video: model.video, time: marker.start, ready: model.ready, cache: thumbnails, engine: model.engine)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 5) {
                            Circle().fill(color).frame(width: 6, height: 6).accessibilityHidden(true)
                            Text(marker.category)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(color)
                                .lineLimit(1)
                        }
                        Text(marker.note.isEmpty ? "Add a note" : marker.note)
                            .font(.system(size: 12, weight: .medium))
                            .lineLimit(2)
                            .foregroundStyle(marker.note.isEmpty ? PlayerStyle.secondary : .white)
                        HStack(spacing: 4) {
                            Text(marker.timecode)
                            if let end = marker.end { Text("– " + MediaClock.timecode(at: end, rate: model.rate)) }
                            if model.ready, (marker.end ?? marker.start) > model.duration + 0.001 {
                                Image(systemName: "exclamationmark.circle")
                                    .help("This marker extends past the end of the video.")
                            }
                        }
                        .font(.system(size: 9, weight: .medium, design: .monospaced))
                        .foregroundStyle(PlayerStyle.secondary)
                        .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!model.ready)
            .help(marker.note.isEmpty ? "Jump to marker" : marker.note)
            .accessibilityLabel(Text("Jump to \(marker.timecode), \(marker.category), \(marker.note)"))
            VStack(spacing: 1) {
                Toggle("Done", isOn: Binding(get: { marker.done }, set: { _ in model.toggleDone(marker.id) }))
                    .toggleStyle(.checkbox)
                    .labelsHidden()
                    .controlSize(.small)
                    .accessibilityLabel(Text("Marker at \(marker.timecode) done"))
                    .help("Mark Done")
                Menu {
                    Button("Edit Marker…") { model.editingMarker = marker }
                    Button("Delete Marker", role: .destructive) { model.deleteMarker(marker.id) }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 10, weight: .medium))
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Edit or Delete Marker")
                .accessibilityLabel("Marker actions")
            }
            .disabled(!model.canEditNotes)
        }
        .padding(7)
        .background(selected ? PlayerStyle.accent.opacity(0.12) : PlayerStyle.raised.opacity(0.60),
                    in: RoundedRectangle(cornerRadius: 7))
        .overlay {
            RoundedRectangle(cornerRadius: 7)
                .strokeBorder(selected ? PlayerStyle.accent.opacity(0.37) : PlayerStyle.line)
                .allowsHitTesting(false)
        }
        .contextMenu {
            Button("Jump to Marker") { model.jumpToMarker(marker) }.disabled(!model.ready)
            Button("Edit Marker…") { model.editingMarker = marker }.disabled(!model.canEditNotes)
            Button(marker.done ? "Mark To Do" : "Mark Done") { model.toggleDone(marker.id) }.disabled(!model.canEditNotes)
            Button("Delete Marker", role: .destructive) { model.deleteMarker(marker.id) }.disabled(!model.canEditNotes)
        }
    }
}

@MainActor
private final class ThumbnailCache: ObservableObject {
    private let cache = NSCache<NSString, NSImage>()
    private var pending: Task<Void, Never>?
    private var generation = UUID()

    init() {
        cache.countLimit = 175
        cache.totalCostLimit = 24 * 1024 * 1024
    }

    func clear() {
        generation = UUID()
        pending?.cancel()
        pending = nil
        cache.removeAllObjects()
    }

    func image(video: URL, time: Double, engine: any PlaybackEngine) async -> NSImage? {
        let key = "\(video.path)|\(time)" as NSString
        if let existing = cache.object(forKey: key) { return existing }
        let previous = pending
        let token = generation
        let work = Task { @MainActor in
            await previous?.value
            guard !Task.isCancelled, token == generation else { return nil as NSImage? }
            if let existing = cache.object(forKey: key) { return existing }
            guard let frame = await engine.thumbnail(at: time + 0.000_001, size: CGSize(width: 156, height: 94)),
                  !Task.isCancelled, token == generation else { return nil }
            let image = NSImage(cgImage: frame, size: NSSize(width: CGFloat(frame.width), height: CGFloat(frame.height)))
            cache.setObject(image, forKey: key, cost: frame.bytesPerRow * frame.height)
            return image
        }
        pending = Task { @MainActor in _ = await work.value }
        return await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
    }
}

private struct MarkerThumbnail: View {
    let video: URL?
    let time: Double
    let ready: Bool
    let cache: ThumbnailCache
    let engine: any PlaybackEngine
    @State private var thumbnail: NSImage?

    var body: some View {
        ZStack {
            Color.black.opacity(0.66)
            if let thumbnail {
                Image(nsImage: thumbnail).resizable().scaledToFit()
            } else {
                Image(systemName: "film").font(.system(size: 11)).foregroundStyle(PlayerStyle.secondary)
            }
        }
        .frame(width: 65, height: 43)
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .accessibilityHidden(true)
        .task(id: "\(video?.path ?? "")|\(time)|\(ready)") {
            thumbnail = nil
            if let video, ready {
                let image = await cache.image(video: video, time: time, engine: engine)
                if !Task.isCancelled { thumbnail = image }
            }
        }
    }
}
