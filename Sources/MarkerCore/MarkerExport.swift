import Foundation

public enum MarkerExport: String, CaseIterable, Identifiable {
    case markdown
    case csv
    case youtube

    public var id: Self { self }

    public var title: String {
        switch self {
        case .markdown: return "Markdown"
        case .csv: return "CSV"
        case .youtube: return "YouTube Chapters"
        }
    }

    public var fileExtension: String {
        switch self {
        case .markdown: return "md"
        case .csv: return "csv"
        case .youtube: return "txt"
        }
    }

    public func render(_ document: MarkerDocument) -> String {
        let markers = document.sortedMarkers
        switch self {
        case .markdown:
            let rows = markers.map {
                row([
                    $0.timecode,
                    $0.end.map { MediaClock.timecode(at: $0, rate: document.frameRate) } ?? "",
                    $0.frameNumber.map { String($0) } ?? "",
                    $0.category, $0.note, $0.done ? "Yes" : "No"
                ], escape: Self.markdownCell)
            }
            return (["| Start | End | Frame | Category | Note | Done |",
                     "| --- | --- | ---: | --- | --- | --- |"] + rows).joined(separator: "\n") + "\n"
        case .csv:
            var rows = ["id,start_seconds,end_seconds,frame_number,timecode,category,note,done,created,changed"]
            let dates = ISO8601DateFormatter()
            dates.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            rows += markers.map {
                let fields = [
                    $0.id.uuidString, String($0.start), $0.end.map { String($0) } ?? "",
                    $0.frameNumber.map { String($0) } ?? "", $0.timecode, $0.category,
                    $0.note, $0.done ? "true" : "false", dates.string(from: $0.created), dates.string(from: $0.changed)
                ]
                return fields.map { "\"" + $0.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }.joined(separator: ",")
            }
            return rows.joined(separator: "\r\n") + "\r\n"
        case .youtube:
            guard !markers.isEmpty else { return "" }
            var groups: [(time: String, titles: [String])] = []
            for marker in markers {
                let time = MediaClock.clock(marker.start)
                let note = marker.note.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                let title = note.isEmpty ? marker.category : note
                if let last = groups.indices.last, groups[last].time == time {
                    groups[last].titles.append(title)
                } else {
                    groups.append((time, [title]))
                }
            }
            if groups.first?.time != "0:00" { groups.insert(("0:00", ["Start"]), at: 0) }
            return groups.map { $0.time + " " + $0.titles.joined(separator: " / ") }.joined(separator: "\n") + "\n"
        }
    }

    private func row(_ fields: [String], escape: (String) -> String) -> String {
        "| " + fields.map(escape).joined(separator: " | ") + " |"
    }

    private static func markdownCell(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "|", with: "\\|")
            .replacingOccurrences(of: "\u{0060}", with: "&#96;")
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\n", with: "<br>")
    }
}
