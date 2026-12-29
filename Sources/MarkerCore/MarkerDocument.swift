import Foundation

public struct MarkerCategory: Codable, Equatable, Identifiable {
    public var id: String { name }
    public var name: String
    public var color: String

    public init(name: String, color: String) {
        self.name = name
        self.color = color
    }

    public static let defaults = [
        Self(name: "Picture", color: "#73C5EF"),
        Self(name: "Sound", color: "#B7A0F7"),
        Self(name: "Voice", color: "#F2B070"),
        Self(name: "Cut", color: "#F58687"),
        Self(name: "Love it", color: "#A5DAA5"),
        Self(name: "Other", color: "#BFC7D2")
    ]
}

public struct ReviewMarker: Codable, Equatable, Identifiable {
    public var id: UUID
    public var start: Double
    public var end: Double?
    public var frameNumber: Int?
    public var timecode: String
    public var category: String
    public var note: String
    public var done: Bool
    public var created: Date
    public var changed: Date

    public init(
        id: UUID = UUID(), start: Double, end: Double? = nil, frameRate: Double,
        category: String, note: String = "", done: Bool = false, now: Date = Date()
    ) {
        self.id = id
        self.start = start
        self.end = end
        self.frameNumber = MediaClock.frame(at: start, rate: frameRate)
        self.timecode = MediaClock.timecode(at: start, rate: frameRate)
        self.category = category
        self.note = note
        self.done = done
        self.created = now
        self.changed = now
    }

    public func refreshed(frameRate: Double) -> Self {
        var marker = self
        marker.frameNumber = MediaClock.frame(at: start, rate: frameRate)
        marker.timecode = MediaClock.timecode(at: start, rate: frameRate)
        return marker
    }
}

public struct MarkerDocument: Codable, Equatable {
    public static let currentVersion = 1
    public private(set) var formatVersion: Int
    public var videoFileName: String
    public var duration: Double
    public var frameRate: Double
    public var categories: [MarkerCategory]
    public var markers: [ReviewMarker]

    public init(videoFileName: String, duration: Double = 0, frameRate: Double = 0) {
        self.formatVersion = Self.currentVersion
        self.videoFileName = videoFileName
        self.duration = duration
        self.frameRate = frameRate
        self.categories = MarkerCategory.defaults
        self.markers = []
    }

    public var sortedMarkers: [ReviewMarker] {
        markers.sorted {
            if $0.start != $1.start { return $0.start < $1.start }
            if $0.created != $1.created { return $0.created < $1.created }
            return $0.id.uuidString < $1.id.uuidString
        }
    }

    public static func decode(_ data: Data) throws -> Self {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let value = try decoder.singleValueContainer().decode(String.self)
            let parser = ISO8601DateFormatter()
            parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = parser.date(from: value) { return date }
            parser.formatOptions = [.withInternetDateTime]
            if let date = parser.date(from: value) { return date }
            throw DocumentIssue.invalid
        }
        // Check the version before expecting any of this version's fields.
        struct Version: Decodable { let formatVersion: Int }
        let version = try decoder.decode(Version.self, from: data).formatVersion
        guard version == Self.currentVersion else { throw DocumentIssue.version(version) }
        let document = try decoder.decode(Self.self, from: data)
        try checkRecognizedFields(data)
        try document.validate()
        return document
    }

    public func encoded() throws -> Data {
        try validate()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(formatter.string(from: date))
        }
        var data = try encoder.encode(self)
        data.append(10)
        return data
    }

    private static func checkRecognizedFields(_ data: Data) throws {
        guard let record = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw DocumentIssue.invalid
        }
        let documentKeys: Set<String> = ["formatVersion", "videoFileName", "duration", "frameRate", "categories", "markers"]
        let categoryKeys: Set<String> = ["name", "color"]
        let markerKeys: Set<String> = ["id", "start", "end", "frameNumber", "timecode", "category", "note", "done", "created", "changed"]
        guard documentKeys.isSuperset(of: record.keys),
              (record["categories"] as? [[String: Any]])?.allSatisfy({ categoryKeys.isSuperset(of: $0.keys) }) == true,
              (record["markers"] as? [[String: Any]])?.allSatisfy({ markerKeys.isSuperset(of: $0.keys) }) == true else {
            throw DocumentIssue.unknownFields
        }
    }

    private func validate() throws {
        let names = Set(categories.map(\.name))
        guard formatVersion == Self.currentVersion, !videoFileName.isEmpty,
              duration.isFinite, duration >= 0, frameRate.isFinite, frameRate >= 0,
              !names.isEmpty, names.count == categories.count,
              categories.allSatisfy({
                  !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                  $0.color.count == 7 && $0.color.first == "#" &&
                  $0.color.dropFirst().allSatisfy { "0123456789ABCDEFabcdef".contains($0) }
              }), Set(markers.map(\.id)).count == markers.count else { throw DocumentIssue.invalid }
        for marker in markers {
            guard marker.start.isFinite, marker.start >= 0,
                  marker.end.map({ $0.isFinite && $0 >= marker.start }) ?? true,
                  marker.frameNumber.map({ $0 >= 0 }) ?? true,
                  names.contains(marker.category) else { throw DocumentIssue.invalid }
        }
    }
}

public enum DocumentIssue: LocalizedError {
    case invalid
    case unknownFields
    case version(Int)

    public var errorDescription: String? {
        switch self {
        case .invalid: return "The marker document contains invalid data."
        case .unknownFields: return "The marker document includes fields this version cannot preserve."
        case .version(let version): return "Marker document version \(version) is unsupported."
        }
    }
}
