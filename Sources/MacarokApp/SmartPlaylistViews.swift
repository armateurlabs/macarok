import MacarokCore
import SwiftUI

extension AppModel {
    func reloadSmartPlaylists() async {
        do {
            smartPlaylists = try await performLibraryWork { try $0.smartPlaylists() }
        } catch {
            fail("Could not load smart playlists", error.localizedDescription)
        }
    }

    func evaluateSmartPlaylist(_ playlist: SmartPlaylistRecord) -> [TrackRecord] {
        playlist.evaluate(against: tracks)
    }

    func loadSmartPlaylist(_ playlist: SmartPlaylistRecord, replace: Bool = true, play: Bool = false) {
        let matched = evaluateSmartPlaylist(playlist)
        guard !matched.isEmpty else {
            status = "Smart playlist “\(playlist.name)” matched no tracks in this scope."
            return
        }
        if replace {
            let before = queueEditState()
            queue = matched.map(QueueItem.init)
            registerQueueEdit(before, name: "Load Smart Playlist “\(playlist.name)”")
            if play, let first = queue.first { playQueueItem(first.id) }
            else { saveQueue() }
        } else {
            add(matched, play: play)
        }
        status = "Loaded \(matched.count) tracks from “\(playlist.name)”."
    }

    func saveSmartPlaylist(_ playlist: SmartPlaylistRecord) {
        Task {
            do {
                _ = try await performLibraryWork { try $0.saveSmartPlaylist(playlist) }
                await reloadSmartPlaylists()
                status = "Saved smart playlist “\(playlist.name)”."
            } catch {
                fail("Could not save smart playlist", error.localizedDescription)
            }
        }
    }

    func deleteSmartPlaylist(_ playlist: SmartPlaylistRecord) {
        Task {
            do {
                try await performLibraryWork { try $0.deleteSmartPlaylist(id: playlist.id) }
                await reloadSmartPlaylists()
                status = "Deleted smart playlist “\(playlist.name)”."
            } catch {
                fail("Could not delete smart playlist", error.localizedDescription)
            }
        }
    }
}

struct SmartPlaylistManagerSheet: View {
    @Bindable var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var editing: SmartPlaylistRecord?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Smart Playlists").font(.title2.weight(.semibold))
                    Text("Dynamic rule-based playlists evaluated against your current library scope.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    editing = SmartPlaylistRecord(
                        name: "New Smart Playlist",
                        matchMode: .all,
                        rules: [SmartPlaylistRule(field: .rating, op: .atLeast, value: "4")],
                        sort: .mostPlayed,
                        limit: 50
                    )
                } label: {
                    Label("New Smart Playlist…", systemImage: "plus")
                }
                .buttonStyle(.borderedProminent)
            }

            List {
                if !model.smartPlaylists.isEmpty {
                    Section("Your Smart Playlists") {
                        ForEach(model.smartPlaylists) { playlist in
                            let count = model.evaluateSmartPlaylist(playlist).count
                            HStack(spacing: 10) {
                                Image(systemName: "gearshape.2").foregroundStyle(Color.accentColor)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(playlist.name).fontWeight(.medium)
                                    Text(ruleSummary(playlist, count: count))
                                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer()
                                Button("Add") { model.loadSmartPlaylist(playlist, replace: false, play: false) }
                                    .disabled(count == 0)
                                Button("Play") {
                                    model.loadSmartPlaylist(playlist, replace: true, play: true)
                                    dismiss()
                                }
                                .disabled(count == 0)
                                Button("Edit") { editing = playlist }
                                Button(role: .destructive) { model.deleteSmartPlaylist(playlist) } label: {
                                    Image(systemName: "trash")
                                }
                                .buttonStyle(.borderless)
                                .help("Delete smart playlist")
                            }
                            .padding(.vertical, 3)
                        }
                    }
                }

                Section("Starter Templates") {
                    ForEach(SmartPlaylistRecord.starterTemplates) { template in
                        let count = model.evaluateSmartPlaylist(template).count
                        HStack(spacing: 10) {
                            Image(systemName: "sparkles").foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(template.name).fontWeight(.medium)
                                Text(ruleSummary(template, count: count))
                                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer()
                            Button("Save") {
                                var copy = template
                                copy.id = UUID().uuidString
                                model.saveSmartPlaylist(copy)
                            }
                            Button("Play") {
                                model.loadSmartPlaylist(template, replace: true, play: true)
                                dismiss()
                            }
                            .disabled(count == 0)
                        }
                        .padding(.vertical, 3)
                    }
                }
            }
            .listStyle(.inset)

            HStack {
                Text("\(model.tracks.count.formatted()) tracks in \(model.scopeTitle)")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(22)
        .frame(width: 680, height: 540)
        .task { await model.reloadSmartPlaylists() }
        .sheet(item: $editing) { playlist in
            SmartPlaylistEditorSheet(model: model, initial: playlist) { saved in
                model.saveSmartPlaylist(saved)
            }
        }
    }

    private func ruleSummary(_ playlist: SmartPlaylistRecord, count: Int) -> String {
        let glue = playlist.matchMode == .all ? " AND " : " OR "
        let rules = playlist.rules.map { rule in
            rule.op.requiresValue ? "\(rule.field.title) \(rule.op.title) \(rule.value)" : "\(rule.field.title) \(rule.op.title)"
        }.joined(separator: glue)
        let prefix = rules.isEmpty ? "All tracks" : rules
        return "\(count) \(count == 1 ? "track" : "tracks") · \(prefix)"
    }
}

struct SmartPlaylistEditorSheet: View {
    @Bindable var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var draft: SmartPlaylistRecord
    @State private var hasLimit: Bool
    @State private var limitValue: Int
    let onSave: (SmartPlaylistRecord) -> Void

    init(model: AppModel, initial: SmartPlaylistRecord, onSave: @escaping (SmartPlaylistRecord) -> Void) {
        self.model = model
        self._draft = State(initialValue: initial)
        self._hasLimit = State(initialValue: initial.limit != nil)
        self._limitValue = State(initialValue: initial.limit ?? 50)
        self.onSave = onSave
    }

    private var previewCount: Int {
        var current = draft
        current.limit = hasLimit ? limitValue : nil
        return model.evaluateSmartPlaylist(current).count
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Edit Smart Playlist").font(.title3.weight(.semibold))

            HStack(spacing: 10) {
                TextField("Playlist name", text: $draft.name).textFieldStyle(.roundedBorder)
                Picker("Match", selection: $draft.matchMode) {
                    ForEach(SmartPlaylistMatchMode.allCases) { Text($0.title).tag($0) }
                }
                .frame(width: 175)
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Rules").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    Spacer()
                    Button {
                        draft.rules.append(SmartPlaylistRule(field: .genre, op: .contains, value: ""))
                    } label: {
                        Label("Add Rule", systemImage: "plus")
                    }
                    .controlSize(.small)
                }

                ScrollView {
                    VStack(spacing: 8) {
                        ForEach($draft.rules) { $rule in
                            HStack(spacing: 8) {
                                Picker("Field", selection: $rule.field) {
                                    ForEach(SmartPlaylistField.allCases) { Text($0.title).tag($0) }
                                }
                                .labelsHidden()
                                .frame(width: 165)
                                .onChange(of: rule.field) { _, newField in
                                    if !newField.supportedOperators.contains(rule.op), let first = newField.supportedOperators.first {
                                        rule.op = first
                                    }
                                }

                                Picker("Operator", selection: $rule.op) {
                                    ForEach(rule.field.supportedOperators) { Text($0.title).tag($0) }
                                }
                                .labelsHidden()
                                .frame(width: 135)

                                if rule.op.requiresValue {
                                    TextField(rule.field.placeholder, text: $rule.value)
                                        .textFieldStyle(.roundedBorder)
                                } else {
                                    Spacer()
                                }

                                Button(role: .destructive) {
                                    draft.rules.removeAll { $0.id == rule.id }
                                } label: {
                                    Image(systemName: "minus.circle")
                                }
                                .buttonStyle(.borderless)
                                .disabled(draft.rules.count <= 1)
                            }
                        }
                    }
                }
                .frame(minHeight: 140, maxHeight: 220)
            }

            Divider()

            HStack(spacing: 14) {
                Picker("Sort by", selection: $draft.sort) {
                    ForEach(SmartPlaylistSort.allCases) { Text($0.title).tag($0) }
                }
                .frame(width: 210)

                Toggle("Limit to", isOn: $hasLimit)
                if hasLimit {
                    TextField("50", value: $limitValue, format: .number)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 58)
                    Text("tracks").foregroundStyle(.secondary)
                }
                Spacer()
            }

            HStack {
                Label("Matches \(previewCount) \(previewCount == 1 ? "track" : "tracks") in \(model.scopeTitle)", systemImage: "music.note.list")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    var result = draft
                    result.name = result.name.trimmingCharacters(in: .whitespacesAndNewlines)
                    result.limit = hasLimit ? max(1, limitValue) : nil
                    onSave(result)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .disabled(draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(22)
        .frame(width: 640)
    }
}
