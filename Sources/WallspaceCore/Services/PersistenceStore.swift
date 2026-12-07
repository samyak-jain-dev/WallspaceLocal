import Foundation

public actor PersistenceStore {
    public let paths: StoragePaths
    private let logger: AppLogger?

    public init(paths: StoragePaths, logger: AppLogger? = nil) {
        self.paths = paths
        self.logger = logger
    }

    public func load<T: Codable & Sendable>(
        _ type: T.Type,
        from url: URL,
        default defaultValue: @autoclosure () -> T
    ) async -> T {
        guard FileManager.default.fileExists(atPath: url.path) else {
            return defaultValue()
        }

        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError {
            return defaultValue()
        } catch {
            await logger?.log(.error, category: "PersistenceStore", "Failed to read \(url.lastPathComponent): \(error.localizedDescription)")
            return defaultValue()
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        do {
            return try decoder.decode(T.self, from: data)
        } catch {
            let backupURL = makeCorruptBackupURL(for: url)
            do {
                try FileManager.default.copyItem(at: url, to: backupURL)
                await logger?.log(
                    .error,
                    category: "PersistenceStore",
                    "Failed to decode \(T.self) from \(url.lastPathComponent); backed up corrupt file to \(backupURL.lastPathComponent): \(error.localizedDescription)"
                )
            } catch let copyError {
                await logger?.log(
                    .error,
                    category: "PersistenceStore",
                    "Failed to decode \(T.self) from \(url.lastPathComponent) and failed to write backup: \(error.localizedDescription) (backup error: \(copyError.localizedDescription))"
                )
            }
            return defaultValue()
        }
    }

    public func save<T: Codable & Sendable>(_ value: T, to url: URL) async throws {
        let fileManager = FileManager.default
        let parentDirectory = url.deletingLastPathComponent()
        try fileManager.createDirectory(at: parentDirectory, withIntermediateDirectories: true)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(value)

        let tempURL = parentDirectory.appendingPathComponent(
            ".\(url.lastPathComponent).tmp.\(UUID().uuidString)",
            isDirectory: false
        )
        defer {
            if fileManager.fileExists(atPath: tempURL.path) {
                try? fileManager.removeItem(at: tempURL)
            }
        }

        try data.write(to: tempURL, options: [])

        if fileManager.fileExists(atPath: url.path) {
            _ = try fileManager.replaceItemAt(url, withItemAt: tempURL)
        } else {
            try fileManager.moveItem(at: tempURL, to: url)
        }
    }

    private func makeCorruptBackupURL(for url: URL) -> URL {
        let fileManager = FileManager.default
        let directory = url.deletingLastPathComponent()
        let timestampMs = Int64(Date().timeIntervalSince1970 * 1000)
        let baseName = "\(url.lastPathComponent).corrupt.\(timestampMs)"

        var candidate = directory.appendingPathComponent(baseName, isDirectory: false)
        var suffix = 1
        while fileManager.fileExists(atPath: candidate.path) {
            candidate = directory.appendingPathComponent("\(baseName)-\(suffix)", isDirectory: false)
            suffix += 1
        }
        return candidate
    }
}
