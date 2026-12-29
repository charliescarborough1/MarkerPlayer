import Foundation

public enum MediaClock {
    public static func frame(at seconds: Double, rate: Double) -> Int? {
        guard seconds.isFinite, seconds >= 0, rate.isFinite, rate > 0 else { return nil }
        let frame = floor(seconds * rate + 0.000_01)
        guard frame < Double(Int.max) else { return nil }
        return Int(frame)
    }

    public static func seconds(forFrame frame: Int, rate: Double) -> Double? {
        guard frame >= 0, rate.isFinite, rate > 0 else { return nil }
        let seconds = Double(frame) / rate
        return seconds.isFinite ? seconds : nil
    }

    public static func timecode(at seconds: Double, rate: Double) -> String {
        guard let frame = frame(at: seconds, rate: rate), let base = timecodeBase(rate) else {
            return clock(seconds, milliseconds: true)
        }
        let total = frame / base
        return [total / 3600, total / 60 % 60, total % 60, frame % base]
            .map { $0 < 10 ? "0\($0)" : String($0) }
            .joined(separator: ":")
    }

    public static func clock(_ seconds: Double, milliseconds: Bool = false) -> String {
        let safe = seconds.isFinite ? min(max(0, seconds), Double(Int.max / 2048)) : 0
        let total = Int(safe)
        let minutes = total / 60 % 60
        let secondsPart = String(format: "%02d", total % 60)
        let base = total >= 3600
            ? "\(total / 3600):" + String(format: "%02d", minutes) + ":" + secondsPart
            : "\(minutes):" + secondsPart
        guard milliseconds else { return base }
        return base + String(format: ".%03d", min(999, Int((safe - Double(total)) * 1000 + 0.000_01)))
    }

    public static func parse(_ input: String, rate: Double = 0) -> Double? {
        let parts = input.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ":", omittingEmptySubsequences: false)
        if parts.count == 4 {
            guard let base = timecodeBase(rate),
                  let hours = Int(parts[0]), hours >= 0,
                  let minutes = Int(parts[1]), (0..<60).contains(minutes),
                  let seconds = Int(parts[2]), (0..<60).contains(seconds),
                  let frame = Int(parts[3]), (0..<base).contains(frame) else { return nil }
            return ((Double(hours) * 3600 + Double(minutes) * 60 + Double(seconds)) * Double(base) + Double(frame)) / rate
        }
        guard (1...3).contains(parts.count), let last = parts.last,
              let seconds = decimal(last), parts.count == 1 || seconds < 60 else { return nil }
        if parts.count == 1 { return seconds }
        guard let minutes = Int(parts[parts.count - 2]), minutes >= 0 else { return nil }
        if parts.count == 2 { return Double(minutes) * 60 + seconds }
        guard minutes < 60, let hours = Int(parts[0]), hours >= 0 else { return nil }
        return Double(hours) * 3600 + Double(minutes) * 60 + seconds
    }

    private static func decimal(_ part: Substring) -> Double? {
        guard !part.isEmpty, part.allSatisfy({ "0123456789.".contains($0) }),
              let value = Double(part), value.isFinite, value >= 0 else { return nil }
        return value
    }

    private static func timecodeBase(_ rate: Double) -> Int? {
        guard rate.isFinite, (0.5..<1000).contains(rate) else { return nil }
        return Int(rate.rounded())
    }
}
