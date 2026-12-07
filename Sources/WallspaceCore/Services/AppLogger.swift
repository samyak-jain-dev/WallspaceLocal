import Foundation

public actor AppLogger {
    public enum Level: String, Sendable {
        case debug
        case info
        case warning
        case error
    }

    private let logFileURL: URL
    private let maxBytes: Int
    private let dateFormatter: ISO8601DateFormatter

    public init(logFileURL: URL, maxBytes: Int = 5 * 1024 * 1024) {
        self.logFileURL = logFileURL
        self.maxBytes = max(0, maxBytes)

        let formatter = ISO8601DateFormatter()
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        self.dateFormatter = formatter
    }

    public func log(_ level: Level, category: String, _ message: String) {
        let timestamp = dateFormatter.string(from: Date())
        let line = "[\(timestamp)] [\(level.rawValue.uppercased())] [\(category)] \(message)\n"
        guard let lineData = line.data(using: .utf8) else { return }

        do {
            let fileManager = FileManager.default
            try fileManager.createDirectory(
                at: logFileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )

            var combined = (try? Data(contentsOf: logFileURL)) ?? Data()
            combined.append(lineData)

            if combined.count > maxBytes {
                combined = trimToTail(combined, maxBytes: maxBytes)
            }

            try combined.write(to: logFileURL, options: .atomic)
        } catch {
            // Logging failures must remain non-fatal to callers.
        }
    }

    public func readLogs() -> String {
        guard let data = try? Data(contentsOf: logFileURL) else {
            return ""
        }
        return String(decoding: data, as: UTF8.self)
    }

    public func clearLogs() throws {
        let fileManager = FileManager.default
        try fileManager.createDirectory(
            at: logFileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data().write(to: logFileURL, options: .atomic)
    }

    private func trimToTail(_ data: Data, maxBytes: Int) -> Data {
        guard maxBytes > 0 else { return Data() }
        guard data.count > maxBytes else { return data }

        let minStart = data.count - maxBytes
        let newlineByte: UInt8 = 0x0A

        if minStart > 0 {
            let searchLower = minStart - 1
            let searchUpper = data.count - 1
            if searchLower < searchUpper {
                for index in searchLower..<searchUpper where data[index] == newlineByte {
                    return Data(data[(index + 1)...])
                }
            }
        }

        // Single line exceeds maxBytes: advance to a valid UTF-8 leading byte.
        var utf8Start = minStart
        while utf8Start < data.count && (data[utf8Start] & 0xC0) == 0x80 {
            utf8Start += 1
        }
        return Data(data[utf8Start...])
    }
}
