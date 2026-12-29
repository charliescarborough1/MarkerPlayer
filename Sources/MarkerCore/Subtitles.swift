import Foundation

public struct SubtitleTrack {
    private struct Cue {
        var start: Double
        var end: Double
        var text: String
    }

    private let cues: [Cue]
    private let latestEnd: [Double]

    public init(srt data: Data) throws {
        let prefix = Array(data.prefix(2))
        let unicode = prefix == [0xff, 0xfe] || prefix == [0xfe, 0xff]
        let decoded = unicode ? String(data: data, encoding: .utf16) :
            (String(data: data, encoding: .utf8) ?? String(data: data, encoding: .windowsCP1252))
        guard let content = decoded else {
            throw SubtitleIssue.invalid
        }
        let lines = content.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
        var parsed: [Cue] = []
        var block: [String] = []
        for line in lines + [""] {
            if !line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                block.append(line)
                continue
            }
            defer { block.removeAll(keepingCapacity: true) }
            guard let timing = block.firstIndex(where: { $0.contains("-->") }) else { continue }
            let interval = block[timing].components(separatedBy: "-->")
            guard interval.count == 2, let start = Self.timestamp(interval[0]),
                  let end = Self.timestamp(interval[1]), end > start else { continue }
            let text = block.dropFirst(timing + 1).joined(separator: "\n")
                .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            if !text.isEmpty { parsed.append(Cue(start: start, end: end, text: text)) }
        }
        guard !parsed.isEmpty else { throw SubtitleIssue.invalid }
        cues = parsed.sorted { $0.start < $1.start }
        var end = 0.0
        latestEnd = cues.map { cue in
            end = max(end, cue.end)
            return end
        }
    }

    private static func timestamp(_ field: String) -> Double? {
        guard let value = field.split(whereSeparator: \.isWhitespace).first else { return nil }
        return MediaClock.parse(value.replacingOccurrences(of: ",", with: "."))
    }

    public func text(at seconds: Double) -> String {
        // Find the earliest cue that could still be on screen, including overlaps.
        var lower = 0
        var upper = cues.count
        while lower < upper {
            let middle = (lower + upper) / 2
            if latestEnd[middle] <= seconds { lower = middle + 1 } else { upper = middle }
        }
        return cues[lower...].prefix { $0.start <= seconds }.filter { seconds < $0.end }
            .map(\.text).joined(separator: "\n")
    }
}

public enum SubtitleIssue: LocalizedError {
    case invalid
    public var errorDescription: String? { "The SRT file doesn’t contain readable subtitle cues." }
}
