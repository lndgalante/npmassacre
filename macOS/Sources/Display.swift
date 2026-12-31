import Foundation

struct DiskSpace: Equatable {
    let available: UInt64
    let capacity: UInt64

    var fractionFree: Double {
        guard capacity > 0 else { return 0 }
        return min(Double(available) / Double(capacity), 1)
    }

    static func read(at root: String) -> Self? {
        let url = URL(fileURLWithPath: root, isDirectory: true)
        guard let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityKey, .volumeTotalCapacityKey]),
            let free = values.volumeAvailableCapacity, let total = values.volumeTotalCapacity,
            free >= 0, total > 0
        else { return nil }
        return Self(available: UInt64(free), capacity: UInt64(total))
    }
}

enum Display {
    // Match the decimal gigabytes used for storage in Finder.
    static func size(_ bytes: UInt64, compact: Bool = false) -> String {
        let space = compact ? "" : " "
        if bytes == 0 { return "0\(space)GB" }
        if bytes < 1_000 { return "\(bytes)\(space)B" }
        // Promote a value that would round up to 1000 of the smaller unit.
        let (divisor, unit, precision): (Double, String, Int) =
            switch bytes {
            case ..<999_500: (1e3, "KB", 0)
            case ..<999_950_000: (1e6, "MB", 1)
            default: (1e9, "GB", 2)
            }
        let value = (Double(bytes) / divisor).formatted(
            .number.grouping(.never).precision(.fractionLength(precision))
        )
        return "\(value)\(space)\(unit)"
    }

    static func disk(_ space: DiskSpace) -> String {
        let free = (Double(space.available) / 1e9).formatted(.number.precision(.fractionLength(1)))
        let capacity = (Double(space.capacity) / 1e9).formatted(.number.precision(.fractionLength(0)))
        return "\(free) GB free of \(capacity) GB"
    }

    /// Keep untrusted folder names from changing the layout or text direction.
    static func path(_ path: String) -> String {
        var result = ""
        for scalar in path.unicodeScalars {
            switch scalar {
            case "\\": result += "\\\\"
            case "\n": result += "\\n"
            case "\r": result += "\\r"
            case "\t": result += "\\t"
            case _
            where scalar.properties.isBidiControl || scalar.properties.generalCategory == .control
                || scalar == "\u{2028}" || scalar == "\u{2029}":
                result += "\\u{\(String(scalar.value, radix: 16))}"
            default: result.unicodeScalars.append(scalar)
            }
        }
        return result
    }

    static func count(_ count: Int, _ noun: String) -> String {
        "\(count) \(noun)\(count == 1 ? "" : "s")"
    }
}
