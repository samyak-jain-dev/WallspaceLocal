import SwiftUI
import WallspaceCore

private enum SchedulePickerSlot: String, Identifiable, Equatable {
    case day
    case night
    case light
    case dark

    var id: String { rawValue }

    var sheetTitle: String {
        switch self {
        case .day: "Choose Day Wallpaper"
        case .night: "Choose Night Wallpaper"
        case .light: "Choose Light Mode Wallpaper"
        case .dark: "Choose Dark Mode Wallpaper"
        }
    }

    var sheetSubtitle: String {
        switch self {
        case .day: "Applied during the daytime schedule window."
        case .night: "Applied during the nighttime schedule window."
        case .light: "Applied when macOS uses Light appearance."
        case .dark: "Applied when macOS uses Dark appearance."
        }
    }
}

struct AutomationSchedulesSection: View {
    let viewModel: AppViewModel

    // Use State<Value> storage directly because Swift 6.4 CLT omits libSwiftUIMacros.dylib.
    private var _draftDayStartMinutes: State<Int>
    private var _draftNightStartMinutes: State<Int>
    private var _activePickerSlot = State<SchedulePickerSlot?>(initialValue: nil)

    init(viewModel: AppViewModel) {
        self.viewModel = viewModel
        self._draftDayStartMinutes = State(initialValue: viewModel.dayNightConfig.dayStartMinutes)
        self._draftNightStartMinutes = State(initialValue: viewModel.dayNightConfig.nightStartMinutes)
    }

    private var draftDayStartMinutes: Int {
        get { _draftDayStartMinutes.wrappedValue }
        nonmutating set { _draftDayStartMinutes.wrappedValue = newValue }
    }

    private var draftNightStartMinutes: Int {
        get { _draftNightStartMinutes.wrappedValue }
        nonmutating set { _draftNightStartMinutes.wrappedValue = newValue }
    }

    private var activePickerSlot: SchedulePickerSlot? {
        get { _activePickerSlot.wrappedValue }
        nonmutating set { _activePickerSlot.wrappedValue = newValue }
    }

    private var areDayNightTimesEqual: Bool {
        draftDayStartMinutes == draftNightStartMinutes
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            dayNightCard
            lightDarkCard
            arbitrationNoteCard
        }
        .onChange(of: viewModel.dayNightConfig) { oldValue, newValue in
            let startMinutesChanged = newValue.dayStartMinutes != oldValue.dayStartMinutes
                || newValue.nightStartMinutes != oldValue.nightStartMinutes
            if startMinutesChanged || !areDayNightTimesEqual {
                draftDayStartMinutes = newValue.dayStartMinutes
                draftNightStartMinutes = newValue.nightStartMinutes
            }
        }
        .sheet(
            item: Binding(
                get: { activePickerSlot },
                set: { activePickerSlot = $0 }
            )
        ) { slot in
            WallpaperPickerSheet(
                viewModel: viewModel,
                title: slot.sheetTitle,
                subtitle: slot.sheetSubtitle,
                mode: .single(
                    selectedID: currentWallpaperID(for: slot),
                    onSelect: { selected in
                        Task {
                            await applyPickedWallpaper(selected, to: slot)
                        }
                    }
                )
            )
        }
    }

    private var dayNightCard: some View {
        let config = viewModel.dayNightConfig

        return VStack(alignment: .leading, spacing: 16) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: 12) {
                    dayNightHeaderTitles
                    Spacer(minLength: 12)
                    dayNightHeaderControls(config: config)
                }

                VStack(alignment: .leading, spacing: 10) {
                    dayNightHeaderTitles
                    dayNightHeaderControls(config: config)
                }
            }

            Rectangle()
                .fill(WallspaceTheme.subtleBorder)
                .frame(height: 1)

            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 12) {
                    scheduleWallpaperSlotCard(
                        label: "Day Wallpaper",
                        wallpaperID: config.dayWallpaperID,
                        slot: .day
                    )
                    scheduleWallpaperSlotCard(
                        label: "Night Wallpaper",
                        wallpaperID: config.nightWallpaperID,
                        slot: .night
                    )
                }

                VStack(alignment: .leading, spacing: 12) {
                    scheduleWallpaperSlotCard(
                        label: "Day Wallpaper",
                        wallpaperID: config.dayWallpaperID,
                        slot: .day
                    )
                    scheduleWallpaperSlotCard(
                        label: "Night Wallpaper",
                        wallpaperID: config.nightWallpaperID,
                        slot: .night
                    )
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 16) {
                        timeSelectorControl(
                            label: "Day Starts",
                            minutes: draftDayStartMinutes,
                            onChange: { newMinutes in
                                handleDayStartChange(newMinutes)
                            }
                        )
                        timeSelectorControl(
                            label: "Night Starts",
                            minutes: draftNightStartMinutes,
                            onChange: { newMinutes in
                                handleNightStartChange(newMinutes)
                            }
                        )
                    }

                    VStack(alignment: .leading, spacing: 12) {
                        timeSelectorControl(
                            label: "Day Starts",
                            minutes: draftDayStartMinutes,
                            onChange: { newMinutes in
                                handleDayStartChange(newMinutes)
                            }
                        )
                        timeSelectorControl(
                            label: "Night Starts",
                            minutes: draftNightStartMinutes,
                            onChange: { newMinutes in
                                handleNightStartChange(newMinutes)
                            }
                        )
                    }
                }

                if areDayNightTimesEqual {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .accessibilityHidden(true)
                        Text("Day and Night start times must be different.")
                            .font(.caption)
                    }
                    .foregroundStyle(WallspaceTheme.warningText)
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("Targets")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(WallspaceTheme.textSecondary)

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 20) {
                        dayNightTargetToggles(config: config)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        dayNightTargetToggles(config: config)
                    }
                }

                ForEach(dayNightInlineNotes(config: config), id: \.message) { note in
                    inlineStatusNote(message: note.message, isWarning: note.isWarning)
                }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(WallspaceTheme.surface)
        .clipShape(RoundedRectangle(cornerRadius: WallspaceTheme.cardRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: WallspaceTheme.cardRadius, style: .continuous)
                .strokeBorder(WallspaceTheme.subtleBorder, lineWidth: 1)
        }
    }

    private var dayNightHeaderTitles: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text("Day/Night Schedule")
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(WallspaceTheme.textPrimary)

                statusBadge(
                    title: dayNightStatusTitle,
                    foreground: dayNightStatusColor
                )
            }

            Text("Switch wallpapers automatically at your chosen day and night start times.")
                .font(.subheadline)
                .foregroundStyle(WallspaceTheme.textSecondary)
        }
    }

    private func dayNightHeaderControls(config: DayNightConfig) -> some View {
        Toggle(
            "Enable Day/Night Schedule",
            isOn: Binding(
                get: { config.isEnabled },
                set: { enabled in
                    var updated = config
                    updated.isEnabled = enabled
                    if !areDayNightTimesEqual {
                        updated.dayStartMinutes = draftDayStartMinutes
                        updated.nightStartMinutes = draftNightStartMinutes
                    }
                    Task {
                        await viewModel.updateDayNightConfig(updated)
                    }
                }
            )
        )
        .toggleStyle(.switch)
        .tint(WallspaceTheme.accent)
        .font(.subheadline.weight(.medium))
        .foregroundStyle(WallspaceTheme.textPrimary)
        .disabled(areDayNightTimesEqual && !config.isEnabled)
        .pointingHandCursor()
    }

    @ViewBuilder
    private func dayNightTargetToggles(config: DayNightConfig) -> some View {
        Toggle(
            "Apply to Desktop",
            isOn: Binding(
                get: { config.applyToDesktop },
                set: { applyDesktop in
                    var updated = config
                    updated.applyToDesktop = applyDesktop
                    if !areDayNightTimesEqual {
                        updated.dayStartMinutes = draftDayStartMinutes
                        updated.nightStartMinutes = draftNightStartMinutes
                    }
                    Task {
                        await viewModel.updateDayNightConfig(updated)
                    }
                }
            )
        )
        .toggleStyle(.switch)
        .tint(WallspaceTheme.accent)
        .font(.subheadline)
        .foregroundStyle(WallspaceTheme.textPrimary)
        .pointingHandCursor()

        Toggle(
            "Apply to Lock Screen",
            isOn: Binding(
                get: { config.applyToLockScreen },
                set: { applyLockScreen in
                    var updated = config
                    updated.applyToLockScreen = applyLockScreen
                    if !areDayNightTimesEqual {
                        updated.dayStartMinutes = draftDayStartMinutes
                        updated.nightStartMinutes = draftNightStartMinutes
                    }
                    Task {
                        await viewModel.updateDayNightConfig(updated)
                    }
                }
            )
        )
        .toggleStyle(.switch)
        .tint(WallspaceTheme.accent)
        .font(.subheadline)
        .foregroundStyle(WallspaceTheme.textPrimary)
        .pointingHandCursor()
    }

    private var lightDarkCard: some View {
        let config = viewModel.lightDarkConfig

        return VStack(alignment: .leading, spacing: 16) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: 12) {
                    lightDarkHeaderTitles
                    Spacer(minLength: 12)
                    lightDarkHeaderControls(config: config)
                }

                VStack(alignment: .leading, spacing: 10) {
                    lightDarkHeaderTitles
                    lightDarkHeaderControls(config: config)
                }
            }

            Rectangle()
                .fill(WallspaceTheme.subtleBorder)
                .frame(height: 1)

            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 12) {
                    scheduleWallpaperSlotCard(
                        label: "Light Mode Wallpaper",
                        wallpaperID: config.lightWallpaperID,
                        slot: .light
                    )
                    scheduleWallpaperSlotCard(
                        label: "Dark Mode Wallpaper",
                        wallpaperID: config.darkWallpaperID,
                        slot: .dark
                    )
                }

                VStack(alignment: .leading, spacing: 12) {
                    scheduleWallpaperSlotCard(
                        label: "Light Mode Wallpaper",
                        wallpaperID: config.lightWallpaperID,
                        slot: .light
                    )
                    scheduleWallpaperSlotCard(
                        label: "Dark Mode Wallpaper",
                        wallpaperID: config.darkWallpaperID,
                        slot: .dark
                    )
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("Targets")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(WallspaceTheme.textSecondary)

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 20) {
                        lightDarkTargetToggles(config: config)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        lightDarkTargetToggles(config: config)
                    }
                }

                ForEach(lightDarkInlineNotes(config: config), id: \.message) { note in
                    inlineStatusNote(message: note.message, isWarning: note.isWarning)
                }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(WallspaceTheme.surface)
        .clipShape(RoundedRectangle(cornerRadius: WallspaceTheme.cardRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: WallspaceTheme.cardRadius, style: .continuous)
                .strokeBorder(WallspaceTheme.subtleBorder, lineWidth: 1)
        }
    }

    private var lightDarkHeaderTitles: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text("Light/Dark Mode Switcher")
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(WallspaceTheme.textPrimary)

                statusBadge(
                    title: viewModel.currentSystemAppearance == .dark ? "macOS: Dark" : "macOS: Light",
                    foreground: WallspaceTheme.textSecondary
                )

                statusBadge(
                    title: lightDarkStatusTitle,
                    foreground: lightDarkStatusColor
                )
            }

            Text("Match your wallpaper to macOS System Appearance changes automatically.")
                .font(.subheadline)
                .foregroundStyle(WallspaceTheme.textSecondary)
        }
    }

    private func lightDarkHeaderControls(config: LightDarkConfig) -> some View {
        Toggle(
            "Enable Light/Dark Switcher",
            isOn: Binding(
                get: { config.isEnabled },
                set: { enabled in
                    var updated = config
                    updated.isEnabled = enabled
                    Task {
                        await viewModel.updateLightDarkConfig(updated)
                    }
                }
            )
        )
        .toggleStyle(.switch)
        .tint(WallspaceTheme.accent)
        .font(.subheadline.weight(.medium))
        .foregroundStyle(WallspaceTheme.textPrimary)
        .pointingHandCursor()
    }

    @ViewBuilder
    private func lightDarkTargetToggles(config: LightDarkConfig) -> some View {
        Toggle(
            "Apply to Desktop",
            isOn: Binding(
                get: { config.applyToDesktop },
                set: { applyDesktop in
                    var updated = config
                    updated.applyToDesktop = applyDesktop
                    Task {
                        await viewModel.updateLightDarkConfig(updated)
                    }
                }
            )
        )
        .toggleStyle(.switch)
        .tint(WallspaceTheme.accent)
        .font(.subheadline)
        .foregroundStyle(WallspaceTheme.textPrimary)
        .pointingHandCursor()

        Toggle(
            "Apply to Lock Screen",
            isOn: Binding(
                get: { config.applyToLockScreen },
                set: { applyLockScreen in
                    var updated = config
                    updated.applyToLockScreen = applyLockScreen
                    Task {
                        await viewModel.updateLightDarkConfig(updated)
                    }
                }
            )
        )
        .toggleStyle(.switch)
        .tint(WallspaceTheme.accent)
        .font(.subheadline)
        .foregroundStyle(WallspaceTheme.textPrimary)
        .pointingHandCursor()
    }

    private var arbitrationNoteCard: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "info.circle")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(WallspaceTheme.accentReadable)
                .padding(.top, 1)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                Text("Schedule Arbitration and Multi-Display Behavior")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(WallspaceTheme.textPrimary)

                Text(
                    "Day/Night and Light/Dark are mutually exclusive per target, so you can run one on Desktop and the other on Lock Screen at the same time. Assigning a wallpaper to a single display pins that monitor while schedules continue updating other displays. Lock Screen updates sync a static frame alongside live desktop video."
                )
                .font(.caption)
                .foregroundStyle(WallspaceTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(WallspaceTheme.surfaceElevated)
        .clipShape(RoundedRectangle(cornerRadius: WallspaceTheme.controlRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: WallspaceTheme.controlRadius, style: .continuous)
                .strokeBorder(WallspaceTheme.controlBorder, lineWidth: 1)
        }
    }

    private func scheduleWallpaperSlotCard(
        label: String,
        wallpaperID: UUID?,
        slot: SchedulePickerSlot
    ) -> some View {
        let item = viewModel.item(for: wallpaperID)

        return VStack(alignment: .leading, spacing: 10) {
            Text(label)
                .font(.caption.weight(.semibold))
                .foregroundStyle(WallspaceTheme.textSecondary)

            HStack(spacing: 10) {
                CachedWallpaperThumbnailView(
                    item: item,
                    viewModel: viewModel,
                    maxDimension: 200,
                    emptyPlaceholderSymbol: "photo.badge.plus",
                    placeholderFont: .subheadline,
                    fixedSize: CGSize(width: 64, height: 36)
                )
                .frame(width: 64, height: 36)
                .clipShape(RoundedRectangle(cornerRadius: WallspaceTheme.badgeRadius, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: WallspaceTheme.badgeRadius, style: .continuous)
                        .strokeBorder(WallspaceTheme.subtleBorder, lineWidth: 1)
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text(slotWallpaperTitle(item: item, wallpaperID: wallpaperID))
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(slotTitleColor(item: item, wallpaperID: wallpaperID))
                        .lineLimit(1)

                    Text(slotWallpaperSubtitle(item: item, wallpaperID: wallpaperID))
                        .font(.caption)
                        .foregroundStyle(WallspaceTheme.textMuted)
                        .lineLimit(1)
                }
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            }

            HStack(spacing: 8) {
                Button {
                    activePickerSlot = slot
                } label: {
                    Text("Choose...")
                }
                .buttonStyle(SecondaryActionButtonStyle())
                .accessibilityLabel("Choose \(label)")

                if wallpaperID != nil {
                    Button {
                        Task {
                            await clearWallpaper(for: slot)
                        }
                    } label: {
                        Text("Clear")
                    }
                    .buttonStyle(SecondaryActionButtonStyle())
                    .accessibilityLabel("Clear \(label)")
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(WallspaceTheme.surfaceElevated)
        .clipShape(RoundedRectangle(cornerRadius: WallspaceTheme.controlRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: WallspaceTheme.controlRadius, style: .continuous)
                .strokeBorder(WallspaceTheme.subtleBorder, lineWidth: 1)
        }
    }

    private func timeSelectorControl(
        label: String,
        minutes: Int,
        onChange: @escaping (Int) -> Void
    ) -> some View {
        let clamped = min(max(0, minutes), 1439)
        let currentHour = clamped / 60
        let currentMinute = clamped % 60
        let availableMinutes = minuteOptions(including: currentMinute)

        return VStack(alignment: .leading, spacing: 6) {
            Text(label)
                .font(.caption.weight(.semibold))
                .foregroundStyle(WallspaceTheme.textSecondary)

            HStack(spacing: 6) {
                Menu {
                    ForEach(0..<24, id: \.self) { hour in
                        Button {
                            onChange(hour * 60 + currentMinute)
                        } label: {
                            let formatted = String(format: "%02d", hour)
                            if hour == currentHour {
                                Label("\(formatted) (Selected)", systemImage: "checkmark")
                            } else {
                                Text(formatted)
                            }
                        }
                    }
                } label: {
                    timeMenuPill(text: String(format: "%02d", currentHour))
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .accessibilityLabel("\(label) Hour: \(String(format: "%02d", currentHour))")
                .pointingHandCursor()

                Text(":")
                    .font(.subheadline.monospacedDigit().weight(.semibold))
                    .foregroundStyle(WallspaceTheme.textSecondary)
                    .accessibilityHidden(true)

                Menu {
                    ForEach(availableMinutes, id: \.self) { minute in
                        Button {
                            onChange(currentHour * 60 + minute)
                        } label: {
                            let formatted = String(format: "%02d", minute)
                            if minute == currentMinute {
                                Label("\(formatted) (Selected)", systemImage: "checkmark")
                            } else {
                                Text(formatted)
                            }
                        }
                    }
                } label: {
                    timeMenuPill(text: String(format: "%02d", currentMinute))
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .accessibilityLabel("\(label) Minute: \(String(format: "%02d", currentMinute))")
                .pointingHandCursor()

                Text(formattedTime24(minutes: clamped))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(WallspaceTheme.textMuted)
                    .padding(.leading, 4)
            }
        }
    }

    private func timeMenuPill(text: String) -> some View {
        HStack(spacing: 6) {
            Text(text)
                .font(.subheadline.monospacedDigit().weight(.medium))
                .foregroundStyle(WallspaceTheme.textPrimary)

            Image(systemName: "chevron.down")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(WallspaceTheme.textSecondary)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(WallspaceTheme.surfaceElevated)
        .clipShape(RoundedRectangle(cornerRadius: WallspaceTheme.controlRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: WallspaceTheme.controlRadius, style: .continuous)
                .strokeBorder(WallspaceTheme.controlBorder, lineWidth: 1)
        }
    }

    private func statusBadge(title: String, foreground: Color) -> some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(foreground)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(WallspaceTheme.surfaceElevated)
            .clipShape(RoundedRectangle(cornerRadius: WallspaceTheme.badgeRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: WallspaceTheme.badgeRadius, style: .continuous)
                    .strokeBorder(WallspaceTheme.subtleBorder, lineWidth: 1)
            }
            .fixedSize(horizontal: true, vertical: false)
    }

    private func inlineStatusNote(message: String, isWarning: Bool) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: isWarning ? "exclamationmark.triangle.fill" : "info.circle")
                .font(.caption)
                .padding(.top, 1)
                .accessibilityHidden(true)

            Text(message)
                .font(.caption)
                .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(isWarning ? WallspaceTheme.warningText : WallspaceTheme.textSecondary)
    }

    private var dayNightStatusTitle: String {
        guard viewModel.dayNightConfig.isEnabled else {
            return "Inactive"
        }
        switch viewModel.currentDayNightPhase {
        case .day: return "Active: Day"
        case .night: return "Active: Night"
        case nil: return "Enabled"
        }
    }

    private var dayNightStatusColor: Color {
        guard viewModel.dayNightConfig.isEnabled else {
            return WallspaceTheme.textMuted
        }
        return viewModel.currentDayNightPhase != nil
            ? WallspaceTheme.successText
            : WallspaceTheme.accentReadable
    }

    private var lightDarkStatusTitle: String {
        let config = viewModel.lightDarkConfig
        guard config.isEnabled else {
            return "Inactive"
        }
        return (config.applyToDesktop || config.applyToLockScreen) ? "Active" : "Enabled"
    }

    private var lightDarkStatusColor: Color {
        let config = viewModel.lightDarkConfig
        guard config.isEnabled else {
            return WallspaceTheme.textMuted
        }
        return (config.applyToDesktop || config.applyToLockScreen)
            ? WallspaceTheme.successText
            : WallspaceTheme.accentReadable
    }

    private func slotWallpaperTitle(item: WallpaperItem?, wallpaperID: UUID?) -> String {
        if let item {
            return item.availability == .available ? item.title : "\(item.title) (Offline)"
        }
        return wallpaperID == nil ? "None selected" : "Missing wallpaper"
    }

    private func slotTitleColor(item: WallpaperItem?, wallpaperID: UUID?) -> Color {
        if let item {
            return item.availability == .available ? WallspaceTheme.textPrimary : WallspaceTheme.warningText
        }
        return wallpaperID == nil ? WallspaceTheme.textMuted : WallspaceTheme.warningText
    }

    private func slotWallpaperSubtitle(item: WallpaperItem?, wallpaperID: UUID?) -> String {
        if let item {
            let kind = item.mediaKind == .video ? "Live" : "Static"
            return "\(kind) | \(WallspaceTheme.formatResolution(item.metadata))"
        }
        return wallpaperID == nil ? "Select a wallpaper for this slot" : "File no longer in local catalog"
    }

    private struct InlineNote {
        let message: String
        let isWarning: Bool
    }

    private func dayNightInlineNotes(config: DayNightConfig) -> [InlineNote] {
        let lightDark = viewModel.lightDarkConfig
        return inlineScheduleNotes(
            schedulerName: "Day/Night",
            otherSchedulerName: "Light/Dark Switcher",
            noun: "schedule",
            isEnabled: config.isEnabled,
            applyToDesktop: config.applyToDesktop,
            applyToLockScreen: config.applyToLockScreen,
            otherEnabled: lightDark.isEnabled,
            otherDesktop: lightDark.applyToDesktop,
            otherLockScreen: lightDark.applyToLockScreen
        )
    }

    private func lightDarkInlineNotes(config: LightDarkConfig) -> [InlineNote] {
        let dayNight = viewModel.dayNightConfig
        return inlineScheduleNotes(
            schedulerName: "Light/Dark",
            otherSchedulerName: "Day/Night Schedule",
            noun: "switcher",
            isEnabled: config.isEnabled,
            applyToDesktop: config.applyToDesktop,
            applyToLockScreen: config.applyToLockScreen,
            otherEnabled: dayNight.isEnabled,
            otherDesktop: dayNight.applyToDesktop,
            otherLockScreen: dayNight.applyToLockScreen
        )
    }

    private func inlineScheduleNotes(
        schedulerName: String,
        otherSchedulerName: String,
        noun: String,
        isEnabled: Bool,
        applyToDesktop: Bool,
        applyToLockScreen: Bool,
        otherEnabled: Bool,
        otherDesktop: Bool,
        otherLockScreen: Bool
    ) -> [InlineNote] {
        var notes: [InlineNote] = []
        let hasDesktopPlaylist = viewModel.activeCombinedPlaylistID != nil || viewModel.activeDesktopOnlyPlaylistID != nil
        let hasLockScreenPlaylist = viewModel.activeCombinedPlaylistID != nil || viewModel.activeLockScreenOnlyPlaylistID != nil

        if isEnabled && !applyToDesktop && !applyToLockScreen {
            notes.append(InlineNote(
                message: "Select Apply to Desktop or Apply to Lock Screen so this \(noun) takes effect.",
                isWarning: true
            ))
        }
        if !isEnabled && otherEnabled
            && ((applyToDesktop && otherDesktop) || (applyToLockScreen && otherLockScreen)) {
            notes.append(InlineNote(
                message: "Enabling \(schedulerName) on shared targets will turn off \(otherSchedulerName) for those targets.",
                isWarning: false
            ))
        }
        if isEnabled && applyToDesktop && hasDesktopPlaylist {
            notes.append(InlineNote(
                message: "\(schedulerName) controls Desktop. Active Desktop playlist rotation is paused.",
                isWarning: false
            ))
        }
        if isEnabled && applyToLockScreen && hasLockScreenPlaylist {
            notes.append(InlineNote(
                message: "\(schedulerName) controls Lock Screen. Active Lock Screen playlist rotation is paused.",
                isWarning: false
            ))
        }
        return notes
    }

    private func handleDayStartChange(_ newMinutes: Int) {
        draftDayStartMinutes = newMinutes
        guard newMinutes != draftNightStartMinutes else { return }
        var updated = viewModel.dayNightConfig
        updated.dayStartMinutes = newMinutes
        updated.nightStartMinutes = draftNightStartMinutes
        Task {
            await viewModel.updateDayNightConfig(updated)
        }
    }

    private func handleNightStartChange(_ newMinutes: Int) {
        draftNightStartMinutes = newMinutes
        guard newMinutes != draftDayStartMinutes else { return }
        var updated = viewModel.dayNightConfig
        updated.dayStartMinutes = draftDayStartMinutes
        updated.nightStartMinutes = newMinutes
        Task {
            await viewModel.updateDayNightConfig(updated)
        }
    }

    private func currentWallpaperID(for slot: SchedulePickerSlot) -> UUID? {
        switch slot {
        case .day: viewModel.dayNightConfig.dayWallpaperID
        case .night: viewModel.dayNightConfig.nightWallpaperID
        case .light: viewModel.lightDarkConfig.lightWallpaperID
        case .dark: viewModel.lightDarkConfig.darkWallpaperID
        }
    }

    private func applyPickedWallpaper(_ item: WallpaperItem, to slot: SchedulePickerSlot) async {
        switch slot {
        case .day:
            await viewModel.assignWallpaperToDayNight(item, phase: .day)
        case .night:
            await viewModel.assignWallpaperToDayNight(item, phase: .night)
        case .light:
            await viewModel.assignWallpaperToLightDark(item, mode: .light)
        case .dark:
            await viewModel.assignWallpaperToLightDark(item, mode: .dark)
        }
    }

    private func clearWallpaper(for slot: SchedulePickerSlot) async {
        switch slot {
        case .day:
            var updated = viewModel.dayNightConfig
            updated.dayWallpaperID = nil
            await viewModel.updateDayNightConfig(updated)
        case .night:
            var updated = viewModel.dayNightConfig
            updated.nightWallpaperID = nil
            await viewModel.updateDayNightConfig(updated)
        case .light:
            var updated = viewModel.lightDarkConfig
            updated.lightWallpaperID = nil
            await viewModel.updateLightDarkConfig(updated)
        case .dark:
            var updated = viewModel.lightDarkConfig
            updated.darkWallpaperID = nil
            await viewModel.updateLightDarkConfig(updated)
        }
    }

    private func minuteOptions(including currentMinute: Int) -> [Int] {
        var values: Set<Int> = [0, 15, 30, 45]
        if (0..<60).contains(currentMinute) {
            values.insert(currentMinute)
        }
        return values.sorted()
    }

    private func formattedTime24(minutes: Int) -> String {
        let hour = minutes / 60
        let minute = minutes % 60
        return String(format: "%02d:%02d", hour, minute)
    }
}
