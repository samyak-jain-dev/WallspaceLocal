import SwiftUI

struct ToastBannerView: View {
    let toast: AppToast
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbolName)
                .font(.body.weight(.semibold))
                .foregroundStyle(accentColor)
                .accessibilityHidden(true)

            Text(statusPrefix)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(accentColor)

            Text(toast.message)
                .font(.subheadline)
                .foregroundStyle(WallspaceTheme.textPrimary)
                .lineLimit(3)

            Spacer(minLength: 8)

            Button {
                onDismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(WallspaceTheme.textSecondary)
                    .padding(6)
                    .background(WallspaceTheme.surface)
                    .clipShape(RoundedRectangle(cornerRadius: WallspaceTheme.badgeRadius, style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss notification")
            .help("Dismiss")
            .pointingHandCursor()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: 560)
        .background(WallspaceTheme.surfaceElevated)
        .clipShape(RoundedRectangle(cornerRadius: WallspaceTheme.cardRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: WallspaceTheme.cardRadius, style: .continuous)
                .strokeBorder(WallspaceTheme.controlBorder, lineWidth: 1)
        }
        .shadow(color: Color.black.opacity(0.45), radius: 14, x: 0, y: 6)
        .onExitCommand(perform: onDismiss)
        .accessibilityElement(children: .contain)
    }

    private var symbolName: String {
        switch toast.kind {
        case .info: "info.circle.fill"
        case .success: "checkmark.circle.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .error: "xmark.octagon.fill"
        }
    }

    private var statusPrefix: String {
        switch toast.kind {
        case .info: "Notice:"
        case .success: "Done:"
        case .warning: "Warning:"
        case .error: "Error:"
        }
    }

    private var accentColor: Color {
        switch toast.kind {
        case .info: WallspaceTheme.accentReadable
        case .success: WallspaceTheme.successText
        case .warning: WallspaceTheme.warningText
        case .error: WallspaceTheme.dangerText
        }
    }
}
