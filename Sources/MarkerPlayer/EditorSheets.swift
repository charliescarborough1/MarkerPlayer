import MarkerCore
import SwiftUI

struct GoToSheet: View {
    @ObservedObject var model: PlayerModel
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool
    @State private var time = ""
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            Text("Go to time").font(.title3.bold())
            TextField("Time", text: $time, prompt: Text("0:01:23.500"))
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .onSubmit(go)
            Text("Enter seconds, minutes and seconds, or HH:MM:SS:FF.")
                .font(.callout)
                .foregroundStyle(PlayerStyle.secondary)
            if let error { Text(error).font(.callout).foregroundStyle(PlayerStyle.accent) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Go") { go() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 405)
        .onAppear { focused = true }
    }

    private func go() {
        guard let seconds = MediaClock.parse(time, rate: model.rate), seconds <= model.duration else {
            error = "Enter a time from 0:00 to \(MediaClock.clock(model.duration, milliseconds: true))."
            return
        }
        model.seek(seconds)
        dismiss()
    }
}

struct MarkerEditor: View {
    @ObservedObject var model: PlayerModel
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool
    private let original: ReviewMarker
    @State private var marker: ReviewMarker
    @State private var start: String
    @State private var end: String
    @State private var error: String?

    init(model: PlayerModel, marker: ReviewMarker) {
        self.model = model
        original = marker
        _marker = State(initialValue: marker)
        _start = State(initialValue: Self.editorTime(marker.start))
        _end = State(initialValue: marker.end.map(Self.editorTime) ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Edit marker").font(.title3.bold())
            HStack {
                TextField("Start", text: $start)
                    .accessibilityLabel("Marker start time")
                TextField("End (optional)", text: $end)
                    .accessibilityLabel("Marker end time")
            }
            .textFieldStyle(.roundedBorder)
            Picker("Category", selection: $marker.category) {
                ForEach(model.categories) { Text($0.name).tag($0.name) }
            }
            Text("Note").font(.callout.weight(.medium))
            TextEditor(text: $marker.note)
                .font(.body)
                .focused($focused)
                .frame(minHeight: 92)
                .accessibilityLabel("Marker note")
                .padding(4)
                .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(PlayerStyle.line) }
            Toggle("Done", isOn: $marker.done)
            if let error { Text(error).font(.callout).foregroundStyle(PlayerStyle.accent) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") { save() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 430)
        .onAppear { focused = true }
    }

    private static func editorTime(_ seconds: Double) -> String {
        // Swift's shortest representation round-trips even for exact frame boundaries.
        let value = String(seconds)
        if !value.contains("e") { return value }
        return String(format: "%.12f", seconds)
    }

    private func save() {
        let rate = model.document?.frameRate ?? 0
        guard let first = MediaClock.parse(start, rate: rate) else {
            error = "Enter a valid start time."
            return
        }
        let last = MediaClock.parse(end, rate: rate)
        guard end.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                last.map({ $0 >= first }) == true else {
            error = "Enter an end time on or after the start."
            return
        }
        guard model.document?.markers.first(where: { $0.id == original.id }) == original else {
            error = "This marker changed on disk while the editor was open. Copy your text before closing this editor."
            return
        }
        marker.start = first
        marker.end = last
        if model.changeMarker(marker) {
            dismiss()
        } else {
            error = "The edit could not be applied. Your text is still in this editor."
        }
    }
}

struct CategorySheet: View {
    private struct Entry: Identifiable {
        let id = UUID()
        let formerName: String?
        var name: String
        var color: Color
    }

    @ObservedObject var model: PlayerModel
    @Environment(\.dismiss) private var dismiss
    @State private var entries: [Entry]
    @State private var error: String?
    private let original: [MarkerCategory]

    init(model: PlayerModel) {
        self.model = model
        original = model.categories
        _entries = State(initialValue: model.categories.map {
            Entry(formerName: $0.name, name: $0.name, color: PlayerStyle.categoryColor($0.color))
        })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Marker categories").font(.title3.bold())
            ScrollView {
                VStack(spacing: 9) {
                    ForEach($entries) { $entry in
                        HStack {
                            ColorPicker("Category color", selection: $entry.color, supportsOpacity: false)
                                .labelsHidden()
                                .accessibilityLabel("Category color")
                            TextField("Category name", text: $entry.name)
                                .textFieldStyle(.roundedBorder)
                            IconButton(icon: "minus.circle", title: "Remove Category", side: 24) {
                                let id = entry.id
                                entries.removeAll { $0.id == id }
                            }.disabled(entries.count <= 1)
                        }
                    }
                }
                .padding(3)
            }
            .frame(height: 220)
            Button("Add Category") { entries.append(Entry(formerName: nil, name: "", color: PlayerStyle.accent)) }
            Text("Markers in removed categories move to Other or the first category.")
                .font(.callout).foregroundStyle(PlayerStyle.secondary)
            if let error { Text(error).font(.callout).foregroundStyle(PlayerStyle.accent) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") { save() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 460)
    }

    private func save() {
        let updated = entries.map {
            MarkerCategory(name: $0.name.trimmingCharacters(in: .whitespacesAndNewlines),
                           color: PlayerStyle.colorCode($0.color))
        }
        let names = updated.map { $0.name.lowercased() }
        guard !names.isEmpty, !names.contains(""), Set(names).count == names.count else {
            error = "Enter a different name for each category."
            return
        }
        guard model.categories == original else {
            error = "Categories changed on disk. Reopen this editor to work from the current list."
            return
        }
        let renames = Dictionary(uniqueKeysWithValues: zip(entries, updated).compactMap { entry, category in
            entry.formerName.map { ($0, category.name) }
        })
        if model.updateCategories(updated, renames: renames) {
            dismiss()
        } else {
            error = "The category changes could not be saved."
        }
    }
}

struct ShortcutsSheet: View {
    @Environment(\.dismiss) private var dismiss

    private let groups: [(String, [(String, String)])] = [
        ("Review", [
            ("M", "Add a marker and write a note"), ("⇧M", "Drop a marker without a note"),
            ("I / O", "Set marker range start / end"), ("Return / Esc", "Save / cancel a marker draft"),
            ("[ / ]", "Previous / next marker"), ("⌘Z / ⇧⌘Z", "Undo / redo a marker change"),
            ("⇧⌘C", "Copy all notes as Markdown")
        ]),
        ("Playback", [
            ("Space", "Play / pause"), ("← / →", "Jump back / forward 5 seconds"),
            ("⇧← / ⇧→", "Jump back / forward 30 seconds"), (", / .", "Previous / next frame"),
            ("⌘J", "Go to time"), ("V", "Mute / unmute"), ("⌃⌘F", "Enter / exit full screen"),
            ("⌘S", "Save the current frame as PNG"), ("⌥← / ⌥→", "Previous / next video")
        ]),
        ("Files", [
            ("⌘O", "Open video"), ("⇧⌘O", "Open folder as a playlist")
        ])
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            Text("Keyboard shortcuts").font(.title2.bold())
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(groups.indices, id: \.self) { index in
                        let group = groups[index]
                        VStack(alignment: .leading, spacing: 7) {
                            Text(group.0).font(.callout.bold()).foregroundStyle(PlayerStyle.accent)
                            ForEach(group.1.indices, id: \.self) { row in
                                HStack {
                                    Text(group.1[row].1)
                                    Spacer()
                                    Text(group.1[row].0)
                                        .font(.system(.callout, design: .monospaced))
                                        .foregroundStyle(PlayerStyle.secondary)
                                }
                                .accessibilityElement(children: .combine)
                            }
                        }
                    }
                }
                .font(.callout)
                .padding(.trailing, 8)
            }
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 480, height: 540)
    }
}
