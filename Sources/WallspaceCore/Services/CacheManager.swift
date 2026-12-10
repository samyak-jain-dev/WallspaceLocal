import Foundation

public struct CacheManager: Sendable {
    private let paths: StoragePaths

    public init(paths: StoragePaths) {
        self.paths = paths
    }

    public func cacheSizeBytes() -> Int64 {
        var total: Int64 = 0
        for directory in cacheDirectories {
            total += regularFileBytes(inside: directory)
        }
        return total
    }

    public func shouldAutoClear(
        intervalDays: Int,
        lastClearedAt: Date?,
        now: Date = Date()
    ) -> Bool {
        guard intervalDays > 0, let lastClearedAt else {
            return false
        }
        return now.timeIntervalSince(lastClearedAt) >= TimeInterval(intervalDays) * 86_400
    }

    public func clearCachesIfDue(
        intervalDays: Int,
        lastClearedAt: Date?,
        now: Date = Date()
    ) throws -> Bool {
        guard shouldAutoClear(intervalDays: intervalDays, lastClearedAt: lastClearedAt, now: now) else {
            return false
        }
        try clearCaches()
        return true
    }

    public func clearCaches() throws {
        let fileManager = FileManager.default
        for directory in cacheDirectories {
            guard let attrs = try? fileManager.attributesOfItem(atPath: directory.path),
                  let fileType = attrs[.type] as? FileAttributeType else {
                try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
                continue
            }

            if fileType != .typeDirectory {
                // Remove symlink or non-directory entry itself without touching any target.
                try fileManager.removeItem(at: directory)
                try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
                continue
            }

            let canonicalRoot = directory.standardizedFileURL.resolvingSymlinksInPath().path
            guard isSafeCacheRoot(canonicalRoot) else {
                continue
            }

            _ = try removeContents(inside: directory, canonicalRoot: canonicalRoot)
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        }
    }

    private var cacheDirectories: [URL] {
        [
            paths.thumbnailsDirectory,
            paths.staticFramesDirectory,
            paths.preparedLockScreenDirectory
        ]
    }

    private func isSafeCacheRoot(_ canonicalRoot: String) -> Bool {
        let protectedRoots = [
            paths.mediaDirectory,
            paths.startersDirectory,
            paths.appSupportDirectory
        ].map { $0.standardizedFileURL.resolvingSymlinksInPath().path }

        return !protectedRoots.contains { protected in
            canonicalRoot == protected
                || canonicalRoot.hasPrefix(directoryPrefix(for: protected))
                || protected.hasPrefix(directoryPrefix(for: canonicalRoot))
        }
    }

    private func regularFileBytes(inside rootDirectory: URL) -> Int64 {
        let fileManager = FileManager.default
        guard let rootAttrs = try? fileManager.attributesOfItem(atPath: rootDirectory.path),
              let rootType = rootAttrs[.type] as? FileAttributeType,
              rootType == .typeDirectory else {
            return 0
        }

        let canonicalRoot = rootDirectory.standardizedFileURL.resolvingSymlinksInPath().path
        guard isSafeCacheRoot(canonicalRoot) else {
            return 0
        }
        return sumRegularFiles(in: rootDirectory, canonicalRoot: canonicalRoot)
    }

    private func sumRegularFiles(in directory: URL, canonicalRoot: String) -> Int64 {
        let fileManager = FileManager.default
        guard let children = try? fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil,
            options: []
        ) else {
            return 0
        }

        let rootPrefix = directoryPrefix(for: canonicalRoot)
        var sum: Int64 = 0

        for child in children {
            guard let attrs = try? fileManager.attributesOfItem(atPath: child.path),
                  let fileType = attrs[.type] as? FileAttributeType else {
                continue
            }

            switch fileType {
            case .typeSymbolicLink:
                continue
            case .typeRegular:
                let canonicalChild = child.standardizedFileURL.resolvingSymlinksInPath().path
                guard canonicalChild.hasPrefix(rootPrefix) else { continue }
                sum += (attrs[.size] as? NSNumber)?.int64Value ?? 0
            case .typeDirectory:
                let canonicalSubdir = child.standardizedFileURL.resolvingSymlinksInPath().path
                guard canonicalSubdir.hasPrefix(rootPrefix) else { continue }
                sum += sumRegularFiles(in: child, canonicalRoot: canonicalRoot)
            default:
                continue
            }
        }

        return sum
    }

    @discardableResult
    func removeContents(
        inside directory: URL,
        canonicalRoot: String,
        canonicalPath: (URL) -> String = { $0.standardizedFileURL.resolvingSymlinksInPath().path }
    ) throws -> Bool {
        let fileManager = FileManager.default
        let children = try fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil,
            options: []
        )
        let rootPrefix = directoryPrefix(for: canonicalRoot)
        var removedAll = true

        for child in children {
            let attrs = try fileManager.attributesOfItem(atPath: child.path)
            let fileType = attrs[.type] as? FileAttributeType

            if fileType == .typeSymbolicLink {
                // Removing the symlink unlinks only the link entry and leaves its target intact.
                try fileManager.removeItem(at: child)
                continue
            }

            let canonicalChild = canonicalPath(child)
            guard canonicalChild.hasPrefix(rootPrefix) else {
                removedAll = false
                continue
            }

            if fileType == .typeDirectory {
                let subdirCleared = try removeContents(
                    inside: child,
                    canonicalRoot: canonicalRoot,
                    canonicalPath: canonicalPath
                )
                guard subdirCleared else {
                    removedAll = false
                    continue
                }
                let remaining = try fileManager.contentsOfDirectory(
                    at: child,
                    includingPropertiesForKeys: nil,
                    options: []
                )
                guard remaining.isEmpty else {
                    removedAll = false
                    continue
                }
            }
            try fileManager.removeItem(at: child)
        }

        return removedAll
    }

    private func directoryPrefix(for path: String) -> String {
        path.hasSuffix("/") ? path : path + "/"
    }
}
