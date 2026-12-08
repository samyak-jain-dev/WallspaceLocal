import SwiftUI
import WallspaceEngine

struct ApplyTargetPicker: View {
    @Binding var selection: ApplyTarget
    let displays: [DisplayDescriptor]

    var body: some View {
        Menu {
            Button {
                selection = .allDisplays
            } label: {
                targetOptionLabel(
                    title: "All Displays",
                    systemImage: "display.2",
                    isSelected: selection == .allDisplays
                )
            }

            if !displays.isEmpty {
                Divider()
                ForEach(displays, id: \.displayID) { display in
                    let target = ApplyTarget.display(display.displayID)
                    let title = display.isMain ? "\(display.localizedName) (Main)" : display.localizedName
                    Button {
                        selection = target
                    } label: {
                        targetOptionLabel(
                            title: title,
                            systemImage: "display",
                            isSelected: selection == target
                        )
                    }
                }
            }

            Divider()

            Button {
                selection = .lockScreen
            } label: {
                targetOptionLabel(
                    title: "Lock Screen",
                    systemImage: "lock.display",
                    isSelected: selection == .lockScreen
                )
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: currentSymbolName)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(WallspaceTheme.accentReadable)
                    .accessibilityHidden(true)
                Text(currentTitle)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(WallspaceTheme.textPrimary)
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(WallspaceTheme.textSecondary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(WallspaceTheme.surfaceElevated)
            .clipShape(RoundedRectangle(cornerRadius: WallspaceTheme.controlRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: WallspaceTheme.controlRadius, style: .continuous)
                    .strokeBorder(WallspaceTheme.controlBorder, lineWidth: 1)
            }
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .accessibilityLabel("Apply target: \(currentTitle)")
        .pointingHandCursor()
    }

    private var currentTitle: String {
        switch selection {
        case .allDisplays:
            "All Displays"
        case .display(let id):
            displays.first(where: { $0.displayID == id })?.localizedName ?? "Display \(id)"
        case .lockScreen:
            "Lock Screen"
        }
    }

    private var currentSymbolName: String {
        switch selection {
        case .allDisplays:
            "display.2"
        case .display:
            "display"
        case .lockScreen:
            "lock.display"
        }
    }

    @ViewBuilder
    private func targetOptionLabel(title: String, systemImage: String, isSelected: Bool) -> some View {
        if isSelected {
            Label("\(title) (Selected)", systemImage: "checkmark")
        } else {
            Label(title, systemImage: systemImage)
        }
    }
}
