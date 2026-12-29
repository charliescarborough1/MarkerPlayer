import Foundation
import MarkerCore

struct CheckFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
    if !condition() { throw CheckFailure(message: message) }
}

func checkClock() throws {
    try expect(MediaClock.frame(at: 1.0 / 24, rate: 24) == 1, "24 fps boundary")
    try expect(MediaClock.frame(at: 1.999, rate: 24) == 47, "Time inside frame")
    try expect(MediaClock.frame(at: 2, rate: 24) == 48, "Exact two seconds")
    try expect(MediaClock.seconds(forFrame: 48, rate: 24) == 2, "Frames to seconds")
    try expect(MediaClock.frame(at: 13, rate: 0) == nil, "Missing frame rate")
    try expect(MediaClock.frame(at: .infinity, rate: 24) == nil, "Infinite timestamp")
    try expect(MediaClock.seconds(forFrame: -1, rate: 24) == nil, "Negative frame")
    try expect(MediaClock.timecode(at: 1.999, rate: 24) == "00:00:01:23", "Timecode just before boundary")
    try expect(MediaClock.timecode(at: 3600, rate: 24) == "01:00:00:00", "Hour rollover")
    try expect(MediaClock.clock(3600.125, milliseconds: true) == "1:00:00.125", "Hour clock")
    try expect(MediaClock.parse(" 1:02:03.125 ") == 3723.125, "Clock input")
    try expect(MediaClock.parse("01:02.50") == 62.5, "Minutes input")
    try expect(MediaClock.parse("1.875") == 1.875, "Seconds input")
    try expect(MediaClock.parse("1:60") == nil, "Out-of-range clock seconds")
    try expect(MediaClock.parse("00:00:00:24", rate: 24) == nil, "Out-of-range frame field")
    try expect(MediaClock.parse("NaN") == nil, "Invalid timestamp")
    let fractionalRate = 24_000.0 / 1001
    for frame in [0, 1, 23, 24, 1440, 100_000] {
        guard let seconds = MediaClock.seconds(forFrame: frame, rate: fractionalRate) else {
            throw CheckFailure(message: "Fractional-rate timestamp")
        }
        let tc = MediaClock.timecode(at: seconds, rate: fractionalRate)
        try expect(MediaClock.frame(at: seconds, rate: fractionalRate) == frame, "Fractional fps boundary for \(frame)")
        try expect(MediaClock.parse(tc, rate: fractionalRate) == seconds, "Non-drop timecode round trip for \(frame)")
    }
}

func example() -> MarkerDocument {
    let date = Date(timeIntervalSince1970: 1_735_689_600.125)
    var document = MarkerDocument(videoFileName: "Short Film.mp4", duration: 63.5, frameRate: 24)
    document.markers = [
        ReviewMarker(id: UUID(uuidString: "01000000-0000-0000-0000-000000000000")!,
                     start: 62.5, frameRate: 24, category: "Love it", done: true, now: date),
        ReviewMarker(id: UUID(uuidString: "02000000-0000-0000-0000-000000000000")!,
                     start: 1.25, end: 2.5, frameRate: 24, category: "Sound",
                     note: "A \"pop\", here | <soft>\nagain", now: date),
        ReviewMarker(id: UUID(uuidString: "03000000-0000-0000-0000-000000000000")!,
                     start: 1.75, frameRate: 24, category: "Cut", note: "Another note", now: date)
    ]
    return document
}

func checkDocumentAndDisk(in directory: URL) throws {
    let video = directory.appendingPathComponent("Short Film.mp4")
    let fallback = directory.appendingPathComponent("support/Short Film.mp4.markers.json")
    let originalVideoBytes = Data([20, 30, 40])
    try originalVideoBytes.write(to: video)

    let initial = example()
    let encoded = try initial.encoded()
    let roundTripped = try MarkerDocument.decode(encoded)
    try expect(roundTripped == initial, "JSON round trip")
    let store = MarkerStore(video: video, fallback: fallback)
    guard case .loaded(nil, _) = store.open() else { throw CheckFailure(message: "Start with an empty sidecar") }
    let saved = try store.save(initial)
    guard case .saved = saved else { throw CheckFailure(message: "Save new sidecar") }
    try expect(store.url.lastPathComponent == "Short Film.mp4.markers.json", "Adjacent sidecar name")
    let reopened = MarkerStore(video: video, fallback: fallback)
    guard case .loaded(let onDisk?, _) = reopened.open() else { throw CheckFailure(message: "Read after reopen") }
    try expect(onDisk.sortedMarkers.first?.start == 1.25, "Reopen preserves exact seconds")
    try expect(onDisk.sortedMarkers.first?.frameNumber == 30, "Reopen preserves exact frame")
    try expect(onDisk.sortedMarkers.first?.timecode == "00:00:01:06", "Reopen preserves timecode")

    var newer = initial
    newer.markers[0].note = "newer on disk"
    _ = try reopened.save(newer)
    guard case .loaded(let external?, _) = store.poll() else { throw CheckFailure(message: "Poll external edit") }
    try expect(external == newer, "External replacement reloaded")

    var local = newer
    local.markers[1].note = "unsaved local edit"
    var other = newer
    other.markers[2].note = "written by another process"
    try other.encoded().write(to: store.url, options: .atomic)
    let collided = try store.save(local)
    guard case .conflict(.loaded(let winning?, _), let recovery) = collided else {
        throw CheckFailure(message: "Concurrent edit should produce a recovery copy")
    }
    let recovered = try MarkerDocument.decode(Data(contentsOf: recovery))
    try expect(winning == other, "Concurrent edit kept as primary")
    try expect(recovered == local, "Local edit preserved in recovery")

    let damaged = Data("{ broken".utf8)
    try damaged.write(to: store.url, options: .atomic)
    guard case .blocked = store.poll() else { throw CheckFailure(message: "Block damaged sidecar") }
    do {
        _ = try store.save(initial)
        throw CheckFailure(message: "Damaged sidecar should refuse replacement")
    } catch StoreIssue.protected(_) { }
    let protected = try Data(contentsOf: store.url)
    let videoBytes = try Data(contentsOf: video)
    try expect(protected == damaged, "Damaged bytes preserved")
    try expect(videoBytes == originalVideoBytes, "Video file remains unchanged")

    let unsupported = Data("{\"formatVersion\":42}".utf8)
    try unsupported.write(to: store.url, options: .atomic)
    guard case .blocked = store.poll() else { throw CheckFailure(message: "Protect unknown sidecar version") }
    guard var extended = try JSONSerialization.jsonObject(with: encoded) as? [String: Any] else {
        throw CheckFailure(message: "Expected JSON object")
    }
    extended["externalComment"] = "This must survive"
    let extendedBytes = try JSONSerialization.data(withJSONObject: extended)
    try extendedBytes.write(to: store.url, options: .atomic)
    guard case .blocked = store.poll() else { throw CheckFailure(message: "Protect unrecognized external data") }

    try initial.encoded().write(to: store.url, options: .atomic)
    guard case .loaded(let restored?, _) = store.poll() else { throw CheckFailure(message: "Reload repaired sidecar") }
    try expect(restored == initial, "Repaired data")
}

func checkFallback(in workspace: URL) throws {
    let locked = workspace.appendingPathComponent("readonly")
    try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: false)
    let video = locked.appendingPathComponent("Short Film.mp4")
    let support = workspace.appendingPathComponent("application-support/Short Film.mp4.markers.json")
    try Data([1, 2, 3]).write(to: video)
    try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked.path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }
    if FileManager.default.isWritableFile(atPath: locked.path) {
        print("SKIP read-only folder check (process has write privileges)")
        return
    }
    let store = MarkerStore(video: video, fallback: support)
    _ = store.open()
    guard case .saved(let message?) = try store.save(example()), message.contains("Application Support") else {
        throw CheckFailure(message: "Read-only folder use should be reported")
    }
    try expect(store.url == support, "Read-only folder falls back to support")
    let reopened = MarkerStore(video: video, fallback: support)
    guard case .loaded(let restored?, _) = reopened.open() else {
        throw CheckFailure(message: "Reload from support")
    }
    try expect(restored == example(), "Preserve fallback markers")
}

func checkExports() throws {
    let document = example()
    let markdown = MarkerExport.markdown.render(document)
    let expected = """
    | Start | End | Frame | Category | Note | Done |
    | --- | --- | ---: | --- | --- | --- |
    | 00:00:01:06 | 00:00:02:12 | 30 | Sound | A "pop", here \\| &lt;soft&gt;<br>again | No |
    | 00:00:01:18 |  | 42 | Cut | Another note | No |
    | 00:01:02:12 |  | 1500 | Love it |  | Yes |

    """
    try expect(markdown == expected, "Complete Markdown table with escaped pipe and line break")
    let csv = MarkerExport.csv.render(document)
    let csvHeader = "id,start_seconds,end_seconds,frame_number,timecode,category,note,done,created,changed\r\n"
    let csvRows = [
        "\"02000000-0000-0000-0000-000000000000\",\"1.25\",\"2.5\",\"30\",\"00:00:01:06\",\"Sound\",\"A \"\"pop\"\", here | <soft>\nagain\",\"false\",\"2025-01-01T00:00:00.125Z\",\"2025-01-01T00:00:00.125Z\"",
        "\"03000000-0000-0000-0000-000000000000\",\"1.75\",\"\",\"42\",\"00:00:01:18\",\"Cut\",\"Another note\",\"false\",\"2025-01-01T00:00:00.125Z\",\"2025-01-01T00:00:00.125Z\"",
        "\"01000000-0000-0000-0000-000000000000\",\"62.5\",\"\",\"1500\",\"00:01:02:12\",\"Love it\",\"\",\"true\",\"2025-01-01T00:00:00.125Z\",\"2025-01-01T00:00:00.125Z\""
    ]
    try expect(csv == csvHeader + csvRows.joined(separator: "\r\n") + "\r\n", "Complete CSV with quoted embedded comma, quote and newline")
    let chapters = MarkerExport.youtube.render(document)
    try expect(chapters == "0:00 Start\n0:01 A \"pop\", here | <soft> again / Another note\n1:02 Love it\n",
               "Complete YouTube chapters with merged seconds and fallback title")
    let empty = MarkerDocument(videoFileName: "Blank.mov")
    try expect(MarkerExport.youtube.render(empty).isEmpty, "Empty chapter output")
}

func checkSubtitles() throws {
    let data = Data("1\r\n00:00:01,000 --> 00:00:02,500\r\n<i>hello</i>\r\n\r\n2\r\n00:00:02,000 --> 00:00:03,000\r\nworld\r\n".utf8)
    let track = try SubtitleTrack(srt: data)
    try expect(track.text(at: -1).isEmpty, "Before SRT cues")
    try expect(track.text(at: 1) == "hello", "Inclusive SRT start")
    try expect(track.text(at: 2.25) == "hello\nworld", "Overlapping SRT cues")
    try expect(track.text(at: 2.5) == "world", "Exclusive SRT end")
    try expect(track.text(at: 3).isEmpty, "After SRT cues")
    do {
        _ = try SubtitleTrack(srt: Data("invalid".utf8))
        throw CheckFailure(message: "Invalid SRT ought to fail")
    } catch SubtitleIssue.invalid { }
}

func runChecks() throws {
    let folder = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        .appendingPathComponent(".build/CoreChecks-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    try checkClock()
    print("PASS time and frame conversion")
    try checkDocumentAndDisk(in: folder)
    print("PASS saving, reopening, damaged sidecars and external changes")
    try checkFallback(in: folder)
    print("PASS fallback handling")
    try checkExports()
    print("PASS Markdown, CSV and YouTube exports")
    try checkSubtitles()
    print("PASS external SRT parser")
}

do {
    try runChecks()
} catch {
    FileHandle.standardError.write(Data("FAIL \(error.localizedDescription)\n".utf8))
    exit(1)
}
