import Foundation

public protocol MediaMetadataProbing: Sendable {
    func probe(url: URL) async throws -> WallpaperMetadata
}

public enum LocalLibraryError: Error, Sendable, Equatable {
    case unsupportedMediaType(URL)
    case itemNotFound(UUID)
    case emptyCategoryName
}

public actor LocalLibraryStore {
    private let paths: StoragePaths
    private let persistence: PersistenceStore
    private let metadataProbe: any MediaMetadataProbing
    private let logger: AppLogger?
    private var document: LibraryDocument?
    private var isMutatingDocument = false
    private var documentWaiters: [CheckedContinuation<Void, Never>] = []

    public init(
        paths: StoragePaths,
        persistence: PersistenceStore,
        metadataProbe: any MediaMetadataProbing,
        logger: AppLogger? = nil
    ) {
        self.paths = paths
        self.persistence = persistence
        self.metadataProbe = metadataProbe
        self.logger = logger
    }

    public func load() async -> LibraryDocument {
        await acquireDocumentLock()
        defer { releaseDocumentLock() }

        let loaded = await persistence.load(LibraryDocument.self, from: paths.libraryFileURL, default: .default)
        self.document = loaded
        return loaded
    }

    public func allItems() async -> [WallpaperItem] {
        await acquireDocumentLock()
        defer { releaseDocumentLock() }
        return await ensureLoadedLocked().items
    }

    public func customCategories() async -> [String] {
        await acquireDocumentLock()
        defer { releaseDocumentLock() }
        return await ensureLoadedLocked().customCategories
    }

    public func excludedWatchedPaths() async -> [String] {
        await acquireDocumentLock()
        defer { releaseDocumentLock() }
        return await ensureLoadedLocked().excludedWatchedPaths
    }

    public func importCopy(
        from sourceURL: URL,
        category: String? = nil,
        tags: [String] = []
    ) async throws -> WallpaperItem {
        guard let mediaKind = MediaFileSupport.mediaKind(for: sourceURL) else {
            throw LocalLibraryError.unsupportedMediaType(sourceURL)
        }

        let fileManager = FileManager.default
        let resolvedSourceURL = sourceURL.standardizedFileURL.resolvingSymlinksInPath()
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: resolvedSourceURL.path, isDirectory: &isDirectory),
              !isDirectory.boolValue,
              let attrs = try? fileManager.attributesOfItem(atPath: resolvedSourceURL.path),
              (attrs[.type] as? FileAttributeType) == .typeRegular else {
            throw LocalLibraryError.unsupportedMediaType(sourceURL)
        }

        try fileManager.createDirectory(at: paths.mediaDirectory, withIntermediateDirectories: true)

        let id = UUID()
        let ext = sourceURL.pathExtension.lowercased()
        let fileName = ext.isEmpty ? id.uuidString : "\(id.uuidString).\(ext)"
        let destinationURL = paths.mediaDirectory.appendingPathComponent(fileName, isDirectory: false)

        try fileManager.copyItem(at: resolvedSourceURL, to: destinationURL)

        let metadata: WallpaperMetadata
        do {
            metadata = try await metadataProbe.probe(url: destinationURL)
        } catch {
            try? fileManager.removeItem(at: destinationURL)
            throw error
        }

        let trimmedCategory = category?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedCategory = (trimmedCategory?.isEmpty == false) ? trimmedCategory! : "Custom"

        let item = WallpaperItem(
            id: id,
            title: MediaFileSupport.defaultTitle(for: sourceURL),
            category: resolvedCategory,
            tags: normalizeTags(tags),
            isExclusive: false,
            isLockscreenExclusive: false,
            mediaKind: mediaKind,
            sourceKind: .copiedImport,
            filePath: MediaFileSupport.canonicalPath(for: destinationURL),
            metadata: metadata,
            likesCount: 0,
            applyCount: 0,
            createdAt: Date(),
            isLiked: false,
            availability: .available
        )

        await acquireDocumentLock()
        defer { releaseDocumentLock() }

        var doc = await ensureLoadedLocked()
        doc.items.append(item)
        do {
            try await saveDocumentLocked(doc)
        } catch {
            try? fileManager.removeItem(at: destinationURL)
            throw error
        }
        return item
    }

    public func registerStarter(
        fileURL: URL,
        title: String,
        category: String,
        tags: [String],
        isExclusive: Bool,
        isLockscreenExclusive: Bool,
        refreshMetadata: Bool = false
    ) async throws -> WallpaperItem {
        guard let mediaKind = MediaFileSupport.mediaKind(for: fileURL) else {
            throw LocalLibraryError.unsupportedMediaType(fileURL)
        }

        let canonicalFilePath = MediaFileSupport.canonicalPath(for: fileURL)
        await acquireDocumentLock()
        let initialDoc = await ensureLoadedLocked()
        if !refreshMetadata,
           let existing = initialDoc.items.first(where: { $0.filePath == canonicalFilePath }),
           existing.availability == .available {
            releaseDocumentLock()
            return existing
        }
        releaseDocumentLock()

        let metadata = try await metadataProbe.probe(url: fileURL)

        await acquireDocumentLock()
        defer { releaseDocumentLock() }

        var doc = await ensureLoadedLocked()
        if let existingIndex = doc.items.firstIndex(where: { $0.filePath == canonicalFilePath }) {
            let needsAvailabilityRestore = doc.items[existingIndex].availability != .available
            let needsMetadataRefresh = refreshMetadata && doc.items[existingIndex].metadata != metadata
            if needsAvailabilityRestore || needsMetadataRefresh {
                doc.items[existingIndex].availability = .available
                doc.items[existingIndex].metadata = metadata
                try await saveDocumentLocked(doc)
            }
            return doc.items[existingIndex]
        }

        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedTitle = trimmedTitle.isEmpty ? MediaFileSupport.defaultTitle(for: fileURL) : trimmedTitle
        let trimmedCategory = category.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedCategory = trimmedCategory.isEmpty ? "Custom" : trimmedCategory

        let item = WallpaperItem(
            title: resolvedTitle,
            category: resolvedCategory,
            tags: normalizeTags(tags),
            isExclusive: isExclusive,
            isLockscreenExclusive: isLockscreenExclusive,
            mediaKind: mediaKind,
            sourceKind: .starter,
            filePath: canonicalFilePath,
            metadata: metadata,
            likesCount: 0,
            applyCount: 0,
            createdAt: Date(),
            isLiked: false,
            availability: .available
        )

        doc.items.append(item)
        try await saveDocumentLocked(doc)
        return item
    }

    public func scanWatchedFolders(_ roots: [URL]) async -> [WallpaperItem] {
        await acquireDocumentLock()
        let snapshot = await ensureLoadedLocked()
        releaseDocumentLock()
        let excludedPaths = Set(snapshot.excludedWatchedPaths.map {
            MediaFileSupport.canonicalPath(for: URL(fileURLWithPath: $0))
        })
        let existingByPath = Dictionary(
            snapshot.items.map { ($0.filePath, $0) },
            uniquingKeysWith: { first, _ in first }
        )

        let collection = collectWatchedCandidates(roots: roots)
        for missingRoot in collection.missingRoots {
            await logger?.log(.warning, category: "LocalLibraryStore", "Watched folder unavailable: \(missingRoot.path)")
        }

        var seenWatchedPaths = Set<String>()
        var newlyDiscoveredItems: [WallpaperItem] = []
        var updatedMetadataByPath: [String: WallpaperMetadata] = [:]

        for candidate in collection.candidates {
            if excludedPaths.contains(candidate.canonicalPath) {
                continue
            }

            if let existing = existingByPath[candidate.canonicalPath] {
                guard existing.sourceKind == .watchedFolder else {
                    continue
                }
                let needsProbe = existing.availability == .offlineMissing
                    || (existing.metadata.fileSizeBytes > 0 && existing.metadata.fileSizeBytes != candidate.diskSizeBytes)
                    || candidate.diskSizeBytes == 0

                if needsProbe {
                    do {
                        let probed = try await metadataProbe.probe(url: URL(fileURLWithPath: candidate.canonicalPath))
                        updatedMetadataByPath[candidate.canonicalPath] = probed
                        seenWatchedPaths.insert(candidate.canonicalPath)
                    } catch {
                        await logger?.log(
                            .error,
                            category: "LocalLibraryStore",
                            "Failed to probe watched media \(candidate.fileURL.lastPathComponent): \(error.localizedDescription)"
                        )
                    }
                } else {
                    seenWatchedPaths.insert(candidate.canonicalPath)
                }
                continue
            }

            do {
                let probed = try await metadataProbe.probe(url: URL(fileURLWithPath: candidate.canonicalPath))
                let item = WallpaperItem(
                    title: MediaFileSupport.defaultTitle(for: candidate.fileURL),
                    category: MediaFileSupport.inferredCategory(
                        for: candidate.fileURL,
                        watchedRoot: candidate.watchedRoot
                    ),
                    tags: [],
                    isExclusive: false,
                    isLockscreenExclusive: false,
                    mediaKind: candidate.mediaKind,
                    sourceKind: .watchedFolder,
                    filePath: candidate.canonicalPath,
                    metadata: probed,
                    likesCount: 0,
                    applyCount: 0,
                    createdAt: Date(),
                    isLiked: false,
                    availability: .available
                )
                newlyDiscoveredItems.append(item)
                seenWatchedPaths.insert(candidate.canonicalPath)
            } catch {
                await logger?.log(
                    .error,
                    category: "LocalLibraryStore",
                    "Failed to probe watched media \(candidate.fileURL.lastPathComponent): \(error.localizedDescription)"
                )
            }
        }

        await acquireDocumentLock()
        defer { releaseDocumentLock() }

        var doc = await ensureLoadedLocked()
        let currentExcluded = Set(doc.excludedWatchedPaths.map {
            MediaFileSupport.canonicalPath(for: URL(fileURLWithPath: $0))
        })
        var didMutate = false

        for index in doc.items.indices {
            guard doc.items[index].sourceKind == .watchedFolder else { continue }
            let path = doc.items[index].filePath

            if seenWatchedPaths.contains(path) && FileManager.default.fileExists(atPath: path) {
                if doc.items[index].availability != .available {
                    doc.items[index].availability = .available
                    didMutate = true
                }
                if let newMetadata = updatedMetadataByPath[path], doc.items[index].metadata != newMetadata {
                    doc.items[index].metadata = newMetadata
                    didMutate = true
                }
            } else if doc.items[index].availability != .offlineMissing {
                doc.items[index].availability = .offlineMissing
                didMutate = true
            }
        }

        var currentPaths = Set(doc.items.map(\.filePath))
        for newItem in newlyDiscoveredItems {
            guard !currentExcluded.contains(newItem.filePath),
                  !currentPaths.contains(newItem.filePath),
                  FileManager.default.fileExists(atPath: newItem.filePath) else {
                continue
            }
            doc.items.append(newItem)
            currentPaths.insert(newItem.filePath)
            didMutate = true
        }

        if didMutate {
            do {
                try await saveDocumentLocked(doc)
            } catch {
                await logger?.log(
                    .error,
                    category: "LocalLibraryStore",
                    "Failed to persist library after watched folder scan: \(error.localizedDescription)"
                )
                return self.document?.items ?? []
            }
        }

        return doc.items
    }

    public func updateMetadata(
        id: UUID,
        title: String? = nil,
        category: String? = nil,
        tags: [String]? = nil,
        isExclusive: Bool? = nil,
        isLockscreenExclusive: Bool? = nil
    ) async throws -> WallpaperItem {
        await acquireDocumentLock()
        defer { releaseDocumentLock() }

        var doc = await ensureLoadedLocked()
        guard let index = doc.items.firstIndex(where: { $0.id == id }) else {
            throw LocalLibraryError.itemNotFound(id)
        }

        var item = doc.items[index]
        if let title {
            let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                item.title = trimmed
            }
        }
        if let category {
            let trimmed = category.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                throw LocalLibraryError.emptyCategoryName
            }
            item.category = trimmed
        }
        if let tags {
            item.tags = normalizeTags(tags)
        }
        if let isExclusive {
            item.isExclusive = isExclusive
        }
        if let isLockscreenExclusive {
            item.isLockscreenExclusive = isLockscreenExclusive
        }

        doc.items[index] = item
        try await saveDocumentLocked(doc)
        return item
    }

    public func setLiked(id: UUID, isLiked: Bool) async throws -> WallpaperItem {
        await acquireDocumentLock()
        defer { releaseDocumentLock() }

        var doc = await ensureLoadedLocked()
        guard let index = doc.items.firstIndex(where: { $0.id == id }) else {
            throw LocalLibraryError.itemNotFound(id)
        }

        return try await applyLikedStateLocked(isLiked, at: index, in: &doc)
    }

    func toggleLiked(id: UUID) async throws -> WallpaperItem {
        await acquireDocumentLock()
        defer { releaseDocumentLock() }

        var doc = await ensureLoadedLocked()
        guard let index = doc.items.firstIndex(where: { $0.id == id }) else {
            throw LocalLibraryError.itemNotFound(id)
        }

        let nextState = !doc.items[index].isLiked
        return try await applyLikedStateLocked(nextState, at: index, in: &doc)
    }

    public func incrementApplyCount(id: UUID) async throws -> WallpaperItem {
        await acquireDocumentLock()
        defer { releaseDocumentLock() }

        var doc = await ensureLoadedLocked()
        guard let index = doc.items.firstIndex(where: { $0.id == id }) else {
            throw LocalLibraryError.itemNotFound(id)
        }

        doc.items[index].applyCount += 1
        try await saveDocumentLocked(doc)
        return doc.items[index]
    }

    public func addCustomCategory(_ name: String) async throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw LocalLibraryError.emptyCategoryName
        }

        await acquireDocumentLock()
        defer { releaseDocumentLock() }

        var doc = await ensureLoadedLocked()
        let alreadyExists = doc.customCategories.contains {
            $0.caseInsensitiveCompare(trimmed) == .orderedSame
        }
        guard !alreadyExists else { return }

        doc.customCategories.append(trimmed)
        try await saveDocumentLocked(doc)
    }

    public func deleteItem(id: UUID) async throws {
        await acquireDocumentLock()
        defer { releaseDocumentLock() }

        var doc = await ensureLoadedLocked()
        guard let index = doc.items.firstIndex(where: { $0.id == id }) else {
            throw LocalLibraryError.itemNotFound(id)
        }

        let item = doc.items.remove(at: index)
        var managedFileToDelete: URL?
        switch item.sourceKind {
        case .watchedFolder:
            let canonical = MediaFileSupport.canonicalPath(for: URL(fileURLWithPath: item.filePath))
            if !doc.excludedWatchedPaths.contains(canonical) {
                doc.excludedWatchedPaths.append(canonical)
            }
        case .copiedImport, .starter:
            // Only remove files strictly inside the app-managed Media directory.
            if isInsideManagedMediaDirectory(item.filePath) {
                let targetURL = URL(fileURLWithPath: MediaFileSupport.canonicalPath(for: URL(fileURLWithPath: item.filePath)))
                if FileManager.default.fileExists(atPath: targetURL.path) {
                    managedFileToDelete = targetURL
                }
            }
        }

        try await saveDocumentLocked(doc)
        if let managedFileToDelete, FileManager.default.fileExists(atPath: managedFileToDelete.path) {
            try FileManager.default.removeItem(at: managedFileToDelete)
        }
    }

    public func query(
        search: String? = nil,
        category: String? = nil,
        mediaKind: WallpaperMediaKind? = nil,
        onlyExclusive: Bool = false,
        onlyLockscreenExclusive: Bool = false,
        sort: SortOption = .recentlyAdded,
        includeOffline: Bool = false
    ) async -> [WallpaperItem] {
        await acquireDocumentLock()
        let items = await ensureLoadedLocked().items
        releaseDocumentLock()
        let trimmedSearch = search?.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedCategory = category?.trimmingCharacters(in: .whitespacesAndNewlines)

        let filtered = items.filter { item in
            if !includeOffline && item.availability != .available {
                return false
            }
            if let trimmedCategory, !trimmedCategory.isEmpty,
               item.category.caseInsensitiveCompare(trimmedCategory) != .orderedSame {
                return false
            }
            if let mediaKind, item.mediaKind != mediaKind {
                return false
            }
            if onlyExclusive && !item.isExclusive {
                return false
            }
            if onlyLockscreenExclusive && !item.isLockscreenExclusive {
                return false
            }
            if let trimmedSearch, !trimmedSearch.isEmpty {
                let matchesTitle = item.title.localizedCaseInsensitiveContains(trimmedSearch)
                let matchesCategory = item.category.localizedCaseInsensitiveContains(trimmedSearch)
                let matchesTags = item.tags.contains { $0.localizedCaseInsensitiveContains(trimmedSearch) }
                if !matchesTitle && !matchesCategory && !matchesTags {
                    return false
                }
            }
            return true
        }

        return filtered.sorted { lhs, rhs in
            switch sort {
            case .mostApplied:
                if lhs.applyCount != rhs.applyCount {
                    return lhs.applyCount > rhs.applyCount
                }
                return compareTieBreakers(lhs, rhs)
            case .mostLiked:
                if lhs.likesCount != rhs.likesCount {
                    return lhs.likesCount > rhs.likesCount
                }
                return compareTieBreakers(lhs, rhs)
            case .recentlyAdded:
                if lhs.createdAt != rhs.createdAt {
                    return lhs.createdAt > rhs.createdAt
                }
                return compareNameThenID(lhs, rhs)
            case .nameAscending:
                let comparison = lhs.title.localizedStandardCompare(rhs.title)
                if comparison != .orderedSame {
                    return comparison == .orderedAscending
                }
                if lhs.createdAt != rhs.createdAt {
                    return lhs.createdAt > rhs.createdAt
                }
                return lhs.id.uuidString < rhs.id.uuidString
            }
        }
    }

    private func acquireDocumentLock() async {
        if isMutatingDocument {
            await withCheckedContinuation { continuation in
                documentWaiters.append(continuation)
            }
        }
        isMutatingDocument = true
    }

    private func releaseDocumentLock() {
        if !documentWaiters.isEmpty {
            let next = documentWaiters.removeFirst()
            next.resume()
        } else {
            isMutatingDocument = false
        }
    }

    private func ensureLoadedLocked() async -> LibraryDocument {
        if let document {
            return document
        }
        let loaded = await persistence.load(LibraryDocument.self, from: paths.libraryFileURL, default: .default)
        self.document = loaded
        return loaded
    }

    private func saveDocumentLocked(_ updated: LibraryDocument) async throws {
        try await persistence.save(updated, to: paths.libraryFileURL)
        self.document = updated
    }

    private func applyLikedStateLocked(
        _ isLiked: Bool,
        at index: Int,
        in doc: inout LibraryDocument
    ) async throws -> WallpaperItem {
        let current = doc.items[index]
        if current.isLiked == isLiked {
            return current
        }

        doc.items[index].isLiked = isLiked
        if isLiked {
            doc.items[index].likesCount = max(0, current.likesCount) + 1
        } else {
            doc.items[index].likesCount = max(0, current.likesCount - 1)
        }

        try await saveDocumentLocked(doc)
        return doc.items[index]
    }

    private func isInsideManagedMediaDirectory(_ filePath: String) -> Bool {
        let canonicalMediaDir = MediaFileSupport.canonicalPath(for: paths.mediaDirectory)
        let canonicalItemPath = MediaFileSupport.canonicalPath(for: URL(fileURLWithPath: filePath))
        let prefix = canonicalMediaDir.hasSuffix("/") ? canonicalMediaDir : canonicalMediaDir + "/"
        return canonicalItemPath.hasPrefix(prefix)
    }

    private func normalizeTags(_ tags: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for tag in tags {
            let trimmed = tag.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty && seen.insert(trimmed).inserted {
                result.append(trimmed)
            }
        }
        return result
    }

    private func compareTieBreakers(_ lhs: WallpaperItem, _ rhs: WallpaperItem) -> Bool {
        if lhs.createdAt != rhs.createdAt {
            return lhs.createdAt > rhs.createdAt
        }
        return compareNameThenID(lhs, rhs)
    }

    private func compareNameThenID(_ lhs: WallpaperItem, _ rhs: WallpaperItem) -> Bool {
        let comparison = lhs.title.localizedStandardCompare(rhs.title)
        if comparison != .orderedSame {
            return comparison == .orderedAscending
        }
        return lhs.id.uuidString < rhs.id.uuidString
    }

    private nonisolated func collectWatchedCandidates(
        roots: [URL]
    ) -> (candidates: [WatchedCandidate], missingRoots: [URL]) {
        let fileManager = FileManager.default
        var candidates: [WatchedCandidate] = []
        var missingRoots: [URL] = []
        var visitedCanonicalPaths = Set<String>()

        for root in roots {
            let canonicalRootPath = MediaFileSupport.canonicalPath(for: root)
            var isRootDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: canonicalRootPath, isDirectory: &isRootDirectory),
                  isRootDirectory.boolValue else {
                missingRoots.append(root)
                continue
            }

            let canonicalRootURL = URL(fileURLWithPath: canonicalRootPath, isDirectory: true)
            guard let enumerator = fileManager.enumerator(
                at: canonicalRootURL,
                includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey],
                options: [.skipsHiddenFiles]
            ) else {
                continue
            }

            var rootCandidates: [WatchedCandidate] = []
            while let element = enumerator.nextObject() as? URL {
                guard let mediaKind = MediaFileSupport.mediaKind(for: element) else {
                    continue
                }

                let canonicalFilePath = MediaFileSupport.canonicalPath(for: element)
                var isItemDirectory: ObjCBool = false
                guard fileManager.fileExists(atPath: canonicalFilePath, isDirectory: &isItemDirectory),
                      !isItemDirectory.boolValue else {
                    continue
                }

                guard visitedCanonicalPaths.insert(canonicalFilePath).inserted else {
                    continue
                }

                let canonicalFileURL = URL(fileURLWithPath: canonicalFilePath, isDirectory: false)
                let diskSize = (try? canonicalFileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0

                rootCandidates.append(
                    WatchedCandidate(
                        fileURL: element,
                        canonicalPath: canonicalFilePath,
                        watchedRoot: canonicalRootURL,
                        mediaKind: mediaKind,
                        diskSizeBytes: diskSize
                    )
                )
            }

            rootCandidates.sort { $0.canonicalPath < $1.canonicalPath }
            candidates.append(contentsOf: rootCandidates)
        }

        return (candidates, missingRoots)
    }
}

private struct WatchedCandidate: Sendable {
    let fileURL: URL
    let canonicalPath: String
    let watchedRoot: URL
    let mediaKind: WallpaperMediaKind
    let diskSizeBytes: Int64
}
