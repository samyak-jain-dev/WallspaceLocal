import Foundation

public enum WallpaperMediaKind: String, CaseIterable, Sendable, Codable, Equatable {
    case video
    case image
}

public enum WallpaperSourceKind: String, CaseIterable, Sendable, Codable, Equatable {
    case starter
    case copiedImport
    case watchedFolder
}

public enum WallpaperAvailability: String, CaseIterable, Sendable, Codable, Equatable {
    case available
    case offlineMissing
}

public struct WallpaperMetadata: Sendable, Codable, Equatable {
    public var width: Int
    public var height: Int
    public var fps: Double?
    public var durationSeconds: Double?
    public var fileSizeBytes: Int64
    public var codec: String?

    public var is4K: Bool {
        width >= 3840 || height >= 2160
    }

    public init(
        width: Int,
        height: Int,
        fps: Double? = nil,
        durationSeconds: Double? = nil,
        fileSizeBytes: Int64 = 0,
        codec: String? = nil
    ) {
        self.width = width
        self.height = height
        self.fps = fps
        self.durationSeconds = durationSeconds
        self.fileSizeBytes = fileSizeBytes
        self.codec = codec
    }
}

public struct WallpaperItem: Sendable, Codable, Equatable, Identifiable {
    public var id: UUID
    public var title: String
    public var category: String
    public var tags: [String]
    public var isExclusive: Bool
    public var isLockscreenExclusive: Bool
    public var mediaKind: WallpaperMediaKind
    public var sourceKind: WallpaperSourceKind
    public var filePath: String
    public var metadata: WallpaperMetadata
    public var likesCount: Int
    public var applyCount: Int
    public var createdAt: Date
    public var isLiked: Bool
    public var availability: WallpaperAvailability

    public init(
        id: UUID = UUID(),
        title: String,
        category: String,
        tags: [String] = [],
        isExclusive: Bool = false,
        isLockscreenExclusive: Bool = false,
        mediaKind: WallpaperMediaKind,
        sourceKind: WallpaperSourceKind,
        filePath: String,
        metadata: WallpaperMetadata,
        likesCount: Int = 0,
        applyCount: Int = 0,
        createdAt: Date = Date(),
        isLiked: Bool = false,
        availability: WallpaperAvailability = .available
    ) {
        self.id = id
        self.title = title
        self.category = category
        self.tags = tags
        self.isExclusive = isExclusive
        self.isLockscreenExclusive = isLockscreenExclusive
        self.mediaKind = mediaKind
        self.sourceKind = sourceKind
        self.filePath = filePath
        self.metadata = metadata
        self.likesCount = likesCount
        self.applyCount = applyCount
        self.createdAt = createdAt
        self.isLiked = isLiked
        self.availability = availability
    }
}

public enum PlaybackSpeed: String, CaseIterable, Sendable, Codable, Equatable {
    case quarter
    case half
    case threeQuarters
    case normal
    case onePointTwoFive
    case onePointFive
    case double

    public var rate: Float {
        switch self {
        case .quarter: 0.25
        case .half: 0.5
        case .threeQuarters: 0.75
        case .normal: 1.0
        case .onePointTwoFive: 1.25
        case .onePointFive: 1.5
        case .double: 2.0
        }
    }

    public var label: String {
        switch self {
        case .quarter: "0.25x"
        case .half: "0.5x"
        case .threeQuarters: "0.75x"
        case .normal: "1.0x"
        case .onePointTwoFive: "1.25x"
        case .onePointFive: "1.5x"
        case .double: "2.0x"
        }
    }
}

public enum SortOption: String, CaseIterable, Sendable, Codable, Equatable {
    case mostApplied
    case mostLiked
    case recentlyAdded
    case nameAscending
}
