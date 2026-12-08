import AppKit
import KeyboardShortcuts
import MacarokCore
import SwiftUI

/// Logical groups of keyboard controls displayed as distinct sections in Settings › Shortcuts.
enum ShortcutControlCategory: String, CaseIterable, Identifiable {
    case playback
    case navigation
    case library
    case visualizations
    case global

    var id: String { rawValue }

    var title: String {
        switch self {
        case .playback: L10n.tr("Playback & Audio")
        case .navigation: L10n.tr("Navigation & Panels")
        case .library: L10n.tr("Library & Playlist")
        case .visualizations: L10n.tr("Visualizations")
        case .global: L10n.tr("Global (System-Wide)")
        }
    }

    var shortTitle: String {
        switch self {
        case .playback: L10n.tr("Playback")
        case .navigation: L10n.tr("Navigation")
        case .library: L10n.tr("Library")
        case .visualizations: L10n.tr("Visuals")
        case .global: L10n.tr("Global")
        }
    }

    var symbol: String {
        switch self {
        case .playback: "play.circle"
        case .navigation: "sidebar.squares.leading"
        case .library: "music.note.list"
        case .visualizations: "sparkles.tv"
        case .global: "globe"
        }
    }
}

/// Complete registry of customizable in-app keyboard shortcuts.
/// Existing keys (`playPause`, `previousTrack`, `nextTrack`, `addToPlaylist`, `search`,
/// `showCurrentTrack`, `showAIAssistant`) preserve their exact persisted storage keys.
enum LocalShortcutAction: String, CaseIterable, Identifiable {
    // Playback & Audio
    case playPause
    case previousTrack
    case nextTrack
    case volumeUp
    case volumeDown
    case muteToggle
    case cycleRepeat
    case shuffleLibrary
    case stopAfterCurrent
    case toggleEqualizer

    // Navigation & Panels
    case commandPalette
    case toggleMiniPlayer
    case showHome
    case showPlaying
    case showAIAssistant
    case showVisualizations
    case toggleLibraryPanel
    case toggleAIChatPanel
    case togglePlaylistPanel

    // Library & Playlist
    case search
    case showCurrentTrack
    case addToPlaylist
    case refreshSource
    case clearPlaylist

    // Visualizations
    case visualizerPreviousPreset
    case visualizerNextPreset
    case visualizerRandomPreset
    case visualizerToggleFavorite
    case visualizerToggleAutoCycle
    case visualizerTogglePopout

    var id: String { rawValue }
    var key: String { rawValue }

    var title: String {
        switch self {
        case .playPause: L10n.tr("Play / Pause")
        case .previousTrack: L10n.tr("Previous Track")
        case .nextTrack: L10n.tr("Next Track")
        case .volumeUp: L10n.tr("Volume Up")
        case .volumeDown: L10n.tr("Volume Down")
        case .muteToggle: L10n.tr("Mute / Unmute")
        case .cycleRepeat: L10n.tr("Cycle Repeat Mode")
        case .shuffleLibrary: L10n.tr("Shuffle Selected Library")
        case .stopAfterCurrent: L10n.tr("Stop After Current Track")
        case .toggleEqualizer: L10n.tr("Open Equalizer")

        case .commandPalette: L10n.tr("Command Palette")
        case .toggleMiniPlayer: L10n.tr("Toggle Floating Mini-Player")
        case .showHome: L10n.tr("Show Home")
        case .showPlaying: L10n.tr("Show Playing")
        case .showAIAssistant: L10n.tr("Show AI Assistant")
        case .showVisualizations: L10n.tr("Show Visualizations")
        case .toggleLibraryPanel: L10n.tr("Toggle Library Panel")
        case .toggleAIChatPanel: L10n.tr("Toggle AI Conversations Panel")
        case .togglePlaylistPanel: L10n.tr("Toggle Active Playlist Panel")

        case .search: L10n.tr("Search Library")
        case .showCurrentTrack: L10n.tr("Show Current Track")
        case .addToPlaylist: L10n.tr("Add Selected Track to Playlist")
        case .refreshSource: L10n.tr("Refresh Source")
        case .clearPlaylist: L10n.tr("Clear Active Playlist")

        case .visualizerPreviousPreset: L10n.tr("Previous Preset")
        case .visualizerNextPreset: L10n.tr("Next Preset")
        case .visualizerRandomPreset: L10n.tr("Random Preset")
        case .visualizerToggleFavorite: L10n.tr("Favorite Current Preset")
        case .visualizerToggleAutoCycle: L10n.tr("Toggle Preset Auto-Cycle")
        case .visualizerTogglePopout: L10n.tr("Pop-Out / Fullscreen Window")
        }
    }

    var category: ShortcutControlCategory {
        switch self {
        case .playPause, .previousTrack, .nextTrack, .volumeUp, .volumeDown,
             .muteToggle, .cycleRepeat, .shuffleLibrary, .stopAfterCurrent, .toggleEqualizer:
            return .playback
        case .commandPalette, .toggleMiniPlayer, .showHome, .showPlaying, .showAIAssistant, .showVisualizations,
             .toggleLibraryPanel, .toggleAIChatPanel, .togglePlaylistPanel:
            return .navigation
        case .search, .showCurrentTrack, .addToPlaylist, .refreshSource, .clearPlaylist:
            return .library
        case .visualizerPreviousPreset, .visualizerNextPreset, .visualizerRandomPreset,
             .visualizerToggleFavorite, .visualizerToggleAutoCycle, .visualizerTogglePopout:
            return .visualizations
        }
    }

    var requiresAI: Bool {
        self == .showAIAssistant || self == .toggleAIChatPanel
    }

    var defaultShortcut: KeyboardShortcuts.Shortcut? {
        switch self {
        case .playPause: return .init(.space)
        case .previousTrack: return .init(.leftArrow, modifiers: .command)
        case .nextTrack: return .init(.rightArrow, modifiers: .command)
        case .volumeUp: return .init(.upArrow, modifiers: .command)
        case .volumeDown: return .init(.downArrow, modifiers: .command)
        case .muteToggle: return .init(.m, modifiers: [.command, .option])
        case .cycleRepeat: return .init(.r, modifiers: [.command, .option])
        case .shuffleLibrary: return nil
        case .stopAfterCurrent: return nil
        case .toggleEqualizer: return .init(.e, modifiers: .command)

        case .commandPalette: return .init(.k, modifiers: .command)
        case .toggleMiniPlayer: return .init(.m, modifiers: [.command, .shift])
        case .showHome: return .init(.h, modifiers: [.command, .option])
        case .showPlaying: return .init(.p, modifiers: [.command, .option])
        case .showAIAssistant: return .init(.a, modifiers: [.command, .shift])
        case .showVisualizations: return .init(.v, modifiers: [.command, .shift])
        case .toggleLibraryPanel: return .init(.one, modifiers: [.command, .option])
        case .toggleAIChatPanel: return .init(.two, modifiers: [.command, .option])
        case .togglePlaylistPanel: return .init(.three, modifiers: [.command, .option])

        case .search: return .init(.f, modifiers: .command)
        case .showCurrentTrack: return .init(.l, modifiers: .command)
        case .addToPlaylist: return .init(.return, modifiers: .command)
        case .refreshSource: return .init(.r, modifiers: .command)
        case .clearPlaylist: return nil

        case .visualizerPreviousPreset: return .init(.leftBracket, modifiers: .command)
        case .visualizerNextPreset: return .init(.rightBracket, modifiers: .command)
        case .visualizerRandomPreset: return .init(.r, modifiers: [.command, .shift])
        case .visualizerToggleFavorite: return .init(.d, modifiers: [.command, .shift])
        case .visualizerToggleAutoCycle: return nil
        case .visualizerTogglePopout: return .init(.f, modifiers: [.command, .shift])
        }
    }

    static func actions(in category: ShortcutControlCategory, aiEnabled: Bool) -> [LocalShortcutAction] {
        allCases.filter { $0.category == category && (!$0.requiresAI || aiEnabled) }
    }
}

/// Global (system-wide) shortcuts organized by sub-group.
struct GlobalShortcutDescriptor: Identifiable {
    let id: String
    let title: String
    let group: String
    let name: KeyboardShortcuts.Name
    let requiresAI: Bool

    static let all: [GlobalShortcutDescriptor] = [
        .init(id: "g-play", title: "Play / Pause", group: "Playback", name: .playPause, requiresAI: false),
        .init(id: "g-next", title: "Next Track", group: "Playback", name: .nextTrack, requiresAI: false),
        .init(id: "g-prev", title: "Previous Track", group: "Playback", name: .previousTrack, requiresAI: false),
        .init(id: "g-volup", title: "Volume Up", group: "Playback", name: .volumeUp, requiresAI: false),
        .init(id: "g-voldn", title: "Volume Down", group: "Playback", name: .volumeDown, requiresAI: false),
        .init(id: "g-mute", title: "Mute / Unmute", group: "Playback", name: .muteToggle, requiresAI: false),
        .init(id: "g-show", title: "Show Macarok Window", group: "Window & AI", name: .showMacarok, requiresAI: false),
        .init(id: "g-ai", title: "Show AI Assistant", group: "Window & AI", name: .showAIAssistant, requiresAI: true),
        .init(id: "g-ptt", title: "AI Push-to-Talk", group: "Window & AI", name: .aiPushToTalk, requiresAI: true),
        .init(id: "g-visnext", title: "Next Visualizer Preset", group: "Visualizations", name: .visualizerNextPreset, requiresAI: false),
        .init(id: "g-visrand", title: "Random Visualizer Preset", group: "Visualizations", name: .visualizerRandomPreset, requiresAI: false),
    ]
}

struct ShortcutsSettingsView: View {
    @Bindable var model: AppModel
    @State private var searchQuery = ""
    @State private var selectedCategory: ShortcutControlCategory? = nil
    @State private var rejectedShortcutKeys: Set<String> = []

    private var visibleCategories: [ShortcutControlCategory] {
        if let selectedCategory { return [selectedCategory] }
        return ShortcutControlCategory.allCases
    }

    private var conflictMap: [String: [String]] {
        var byShortcut: [KeyboardShortcuts.Shortcut: [LocalShortcutAction]] = [:]
        for action in LocalShortcutAction.allCases {
            if action.requiresAI && !model.settings.ai.enabled { continue }
            if let sc = model.localShortcut(action.key) {
                byShortcut[sc, default: []].append(action)
            }
        }
        var result: [String: [String]] = [:]
        for (_, actions) in byShortcut where actions.count > 1 {
            for action in actions {
                result[action.key] = actions.filter { $0.key != action.key }.map(\.title)
            }
        }
        return result
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()
            Form {
                if selectedCategory == nil && searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Section {
                        LabeledContent("Mac media keys", value: "Play / Pause · Previous · Next")
                        LabeledContent("Seeking & chapters", value: "← / → Seek · ⌥← / ⌥→ Chapters")
                    } header: {
                        Label("Built-in System Keys", systemImage: "command")
                    }
                }

                ForEach(visibleCategories) { category in
                    if category == .global {
                        globalSection
                    } else {
                        localCategorySection(category)
                    }
                }
            }
            .formStyle(.grouped)
        }
    }

    // MARK: - Top Filter & Search Bar

    private var headerBar: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField("Search shortcuts…", text: $searchQuery)
                        .textFieldStyle(.plain)
                    if !searchQuery.isEmpty {
                        Button { searchQuery = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(0.06)))

                Button("Restore Defaults") {
                    rejectedShortcutKeys.removeAll()
                    model.settings.localShortcuts = [:]
                }
                .disabled(model.settings.localShortcuts.isEmpty)
                .help("Restore all in-app keyboard shortcuts to their defaults")
            }

            // Category filter pills
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    categoryChip(title: "All Sections", symbol: "square.grid.2x2", isSelected: selectedCategory == nil) {
                        selectedCategory = nil
                    }
                    ForEach(ShortcutControlCategory.allCases) { category in
                        categoryChip(title: category.shortTitle, symbol: category.symbol, isSelected: selectedCategory == category) {
                            selectedCategory = (selectedCategory == category) ? nil : category
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.bar)
    }

    private func categoryChip(title: String, symbol: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(
                    Capsule().fill(isSelected ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.06))
                )
                .overlay(
                    Capsule().stroke(isSelected ? Color.accentColor.opacity(0.45) : Color.clear, lineWidth: 1)
                )
                .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
        }
        .buttonStyle(.plain)
    }

    // MARK: - Local Shortcut Category Section

    @ViewBuilder
    private func localCategorySection(_ category: ShortcutControlCategory) -> some View {
        let actions = filteredActions(in: category)
        if !actions.isEmpty {
            let hasOverrides = actions.contains { model.settings.localShortcuts[$0.key] != nil }
            Section {
                ForEach(actions) { action in
                    localRecorderRow(action)
                }
            } header: {
                HStack {
                    Label(category.title, systemImage: category.symbol)
                    Spacer()
                    if hasOverrides {
                        Button("Reset Section") {
                            for action in actions {
                                model.settings.localShortcuts.removeValue(forKey: action.key)
                                rejectedShortcutKeys.remove(action.key)
                            }
                        }
                        .font(.caption)
                        .buttonStyle(.link)
                    }
                }
            }
        }
    }

    private func filteredActions(in category: ShortcutControlCategory) -> [LocalShortcutAction] {
        let base = LocalShortcutAction.actions(in: category, aiEnabled: model.settings.ai.enabled)
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return base }
        return base.filter {
            $0.title.localizedCaseInsensitiveContains(q)
                || category.title.localizedCaseInsensitiveContains(q)
        }
    }

    private func localRecorderRow(_ action: LocalShortcutAction) -> some View {
        let conflicts = conflictMap[action.key] ?? []
        let isReservedArrow = rejectedShortcutKeys.contains(action.key)
            || model.localShortcut(action.key).map({ model.isReservedArrowShortcut($0) }) == true

        return LabeledContent(action.title) {
            VStack(alignment: .trailing, spacing: 3) {
                KeyboardShortcuts.Recorder(shortcut: Binding(get: {
                    model.localShortcut(action.key)
                }, set: { shortcut in
                    if let shortcut, model.isReservedArrowShortcut(shortcut) {
                        rejectedShortcutKeys.insert(action.key)
                        return
                    }
                    rejectedShortcutKeys.remove(action.key)
                    if let data = try? JSONEncoder().encode(shortcut) {
                        model.settings.localShortcuts[action.key] = data
                    }
                }))

                if isReservedArrow {
                    Text("Left and Right are reserved for seeking. Choose another shortcut.")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                } else if !conflicts.isEmpty {
                    Label("Conflicts with \(conflicts.joined(separator: ", "))", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    // MARK: - Global System-Wide Section

    @ViewBuilder
    private var globalSection: some View {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let items = GlobalShortcutDescriptor.all.filter { item in
            if item.requiresAI && !model.settings.ai.enabled { return false }
            guard !q.isEmpty else { return true }
            return item.title.localizedCaseInsensitiveContains(q)
                || item.group.localizedCaseInsensitiveContains(q)
                || "global".localizedCaseInsensitiveContains(q)
        }

        if !items.isEmpty {
            Section {
                ForEach(items) { item in
                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(item.title)
                            Text(item.group)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        KeyboardShortcuts.Recorder(for: item.name)
                    }
                }
                Text("Global shortcuts work even when Macarok is in the background. Clear a shortcut to disable it.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } header: {
                Label(ShortcutControlCategory.global.title, systemImage: ShortcutControlCategory.global.symbol)
            }
        }
    }
}
