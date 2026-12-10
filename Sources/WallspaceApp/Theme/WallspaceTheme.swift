import AppKit
import SwiftUI
import WallspaceCore

enum WallspaceTab: String, CaseIterable, Identifiable, Sendable {
    case home
    case explore
    case popular
    case playlists
    case custom

    var id: String { rawValue }

    var title: String {
        switch self {
        case .home: "Home"
        case .explore: "Explore"
        case .popular: "Popular"
        case .playlists: "Playlists"
        case .custom: "Custom"
        }
    }

    var systemImage: String {
        switch self {
        case .home: "house"
        case .explore: "square.grid.2x2"
        case .popular: "flame"
        case .playlists: "rectangle.stack"
        case .custom: "folder"
        }
    }
}

enum ApplyTarget: Equatable, Hashable, Sendable {
    case allDisplays
    case display(String)
    case lockScreen
}

struct AppToast: Identifiable, Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case info
        case success
        case warning
        case error
    }

    let id: UUID
    let kind: Kind
    let message: String

    init(id: UUID = UUID(), kind: Kind, message: String) {
        self.id = id
        self.kind = kind
        self.message = message
    }
}

enum AppLoadingState: Equatable, Sendable {
    case idle
    case loading(String)
    case ready
    case failed(String)
}

enum WallspaceTheme {
    // Verified WCAG AA obsidian screening-room palette.
    static let canvas = color(hex: 0x0B0C0F)
    static let surface = color(hex: 0x14161B)
    static let surfaceElevated = color(hex: 0x1E212A)
    static let subtleBorder = color(hex: 0x2A2E38)
    static let controlBorder = color(hex: 0x687084)

    static let textPrimary = color(hex: 0xF5F6F8)
    static let textSecondary = color(hex: 0xA7AEBC)
    static let textMuted = color(hex: 0x949CAE)

    static let accent = color(hex: 0x5B3DF5)
    static let accentHover = color(hex: 0x4E31E0)
    static let accentPressed = color(hex: 0x4528D6)
    static let accentReadable = color(hex: 0xA896FF)

    static let dangerText = color(hex: 0xFF7B86)
    static let dangerFill = color(hex: 0xC93545)
    static let successText = color(hex: 0x5CE0A0)
    static let warningText = color(hex: 0xF5C26B)

    static let heroScrimGradient = LinearGradient(
        colors: [
            Color(.sRGB, red: 11.0 / 255.0, green: 12.0 / 255.0, blue: 15.0 / 255.0, opacity: 0.94),
            Color(.sRGB, red: 11.0 / 255.0, green: 12.0 / 255.0, blue: 15.0 / 255.0, opacity: 0.62),
            Color(.sRGB, red: 11.0 / 255.0, green: 12.0 / 255.0, blue: 15.0 / 255.0, opacity: 0.0)
        ],
        startPoint: .bottom,
        endPoint: .top
    )

    static let heroPadding: CGFloat = 24
    static let sectionSpacing: CGFloat = 28
    static let cardSpacing: CGFloat = 16

    static let heroRadius: CGFloat = 16
    static let cardRadius: CGFloat = 12
    static let controlRadius: CGFloat = 8
    static let badgeRadius: CGFloat = 6

    static func color(hex: UInt32, opacity: Double = 1.0) -> Color {
        let red = Double((hex >> 16) & 0xFF) / 255.0
        let green = Double((hex >> 8) & 0xFF) / 255.0
        let blue = Double(hex & 0xFF) / 255.0
        return Color(.sRGB, red: red, green: green, blue: blue, opacity: opacity)
    }

    static func formatDuration(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0 else {
            return "0:00"
        }
        if seconds < 1.0 {
            return String(format: "%.1fs", seconds)
        }
        let total = Int(seconds.rounded())
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%d:%02d", minutes, secs)
    }

    static func formatFileSize(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: max(0, bytes), countStyle: .file)
    }

    static func formatResolution(_ metadata: WallpaperMetadata) -> String {
        guard metadata.width > 0, metadata.height > 0 else {
            return "Unknown"
        }
        return "\(metadata.width)x\(metadata.height)"
    }
}

struct PrimaryActionButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        PrimaryActionButtonBody(configuration: configuration)
    }
}

private struct PrimaryActionButtonBody: View {
    let configuration: ButtonStyle.Configuration
    @Environment(\.isEnabled) private var isEnabled
    // Use State<Value> storage inside a View because Swift 6.4 CLT omits libSwiftUIMacros.dylib.
    private var _isHovered = State(initialValue: false)
    private var isHovered: Bool {
        get { _isHovered.wrappedValue }
        nonmutating set { _isHovered.wrappedValue = newValue }
    }

    var body: some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(isEnabled ? Color.white : WallspaceTheme.textMuted)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(backgroundColor)
            .clipShape(RoundedRectangle(cornerRadius: WallspaceTheme.controlRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: WallspaceTheme.controlRadius, style: .continuous)
                    .strokeBorder(
                        isEnabled ? Color.clear : WallspaceTheme.subtleBorder,
                        lineWidth: 1
                    )
            }
            .onHover { hovering in
                isHovered = hovering
            }
            .pointingHandCursor()
    }

    private var backgroundColor: Color {
        guard isEnabled else {
            return WallspaceTheme.surfaceElevated
        }
        if configuration.isPressed {
            return WallspaceTheme.accentPressed
        }
        if isHovered {
            return WallspaceTheme.accentHover
        }
        return WallspaceTheme.accent
    }
}

struct SecondaryActionButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        SecondaryActionButtonBody(configuration: configuration)
    }
}

private struct SecondaryActionButtonBody: View {
    let configuration: ButtonStyle.Configuration
    @Environment(\.isEnabled) private var isEnabled
    private var _isHovered = State(initialValue: false)
    private var isHovered: Bool {
        get { _isHovered.wrappedValue }
        nonmutating set { _isHovered.wrappedValue = newValue }
    }

    var body: some View {
        configuration.label
            .font(.subheadline.weight(.medium))
            .foregroundStyle(isEnabled ? WallspaceTheme.textPrimary : WallspaceTheme.textMuted)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(backgroundColor)
            .clipShape(RoundedRectangle(cornerRadius: WallspaceTheme.controlRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: WallspaceTheme.controlRadius, style: .continuous)
                    .strokeBorder(borderColor, lineWidth: 1)
            }
            .onHover { hovering in
                isHovered = hovering
            }
            .pointingHandCursor()
    }

    private var backgroundColor: Color {
        guard isEnabled else {
            return WallspaceTheme.surface
        }
        if configuration.isPressed {
            return WallspaceTheme.subtleBorder
        }
        if isHovered {
            return WallspaceTheme.color(hex: 0x262A35)
        }
        return WallspaceTheme.surfaceElevated
    }

    private var borderColor: Color {
        guard isEnabled else {
            return WallspaceTheme.subtleBorder
        }
        return isHovered ? WallspaceTheme.textSecondary : WallspaceTheme.controlBorder
    }
}

struct PointerCursorModifier: ViewModifier {
    func body(content: Content) -> some View {
        PointerCursorContainer {
            content
        }
    }
}

private struct PointerCursorContainer<Content: View>: View {
    @ViewBuilder let content: () -> Content
    @Environment(\.isEnabled) private var isEnabled
    private var _hasPushedCursor = State(initialValue: false)
    private var hasPushedCursor: Bool {
        get { _hasPushedCursor.wrappedValue }
        nonmutating set { _hasPushedCursor.wrappedValue = newValue }
    }

    var body: some View {
        content()
            .onHover { hovering in
                updateCursor(hovering: hovering && isEnabled)
            }
            .onChange(of: isEnabled) { _, newValue in
                if !newValue {
                    updateCursor(hovering: false)
                }
            }
            .onDisappear {
                updateCursor(hovering: false)
            }
    }

    private func updateCursor(hovering: Bool) {
        if hovering && !hasPushedCursor {
            NSCursor.pointingHand.push()
            hasPushedCursor = true
        } else if !hovering && hasPushedCursor {
            NSCursor.pop()
            hasPushedCursor = false
        }
    }
}

extension View {
    func pointingHandCursor() -> some View {
        modifier(PointerCursorModifier())
    }
}
