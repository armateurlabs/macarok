import AppKit
import ImageIO
import MacarokCore
import SwiftUI

struct PodcastDiscoverySheet: View {
    @Environment(\.dismiss) private var dismiss
    let choose: (PodcastDirectoryResult) -> Void
    @State private var client = PodcastDirectoryClient()
    @State private var provider: PodcastDirectoryProvider = .podcastIndex
    @State private var query = ""
    @State private var results: [PodcastDirectoryResult] = []
    @State private var isSearching = false
    @State private var didSearch = false
    @State private var errorMessage: String?
    @State private var searchTask: Task<Void, Never>?
    @State private var requestID = UUID()

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Search Podcasts").font(.title2.weight(.semibold))
            Text("Choose a show, then subscribe to its publisher’s feed.").foregroundStyle(.secondary)
            HStack(spacing: 10) {
                TextField("Podcast title or author", text: $query).textFieldStyle(.roundedBorder).onSubmit(search)
                Button("Search", action: search).disabled(query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isSearching)
            }
            Picker("Directory", selection: $provider) {
                ForEach(PodcastDirectoryProvider.allCases) { Text($0.title).tag($0) }
            }.pickerStyle(.segmented)
            Group {
                if isSearching {
                    ProgressView("Searching \(provider.title)…").frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let errorMessage {
                    ContentUnavailableView("Could Not Search", systemImage: "exclamationmark.triangle", description: Text(errorMessage))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if results.isEmpty {
                    ContentUnavailableView(didSearch ? "No Podcasts Found" : "Find a Podcast", systemImage: "podcasts",
                                           description: Text(didSearch ? "Try another title or author." : "Search Podcast Index or Apple Podcasts."))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List(results) { result in
                        HStack(spacing: 12) {
                            DirectoryArtwork(url: result.artworkURL, symbol: "podcasts").frame(width: 46, height: 46)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(result.title).fontWeight(.medium).lineLimit(2)
                                Text(result.author).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                Text(result.feedURL.host ?? result.feedURL.absoluteString).font(.caption2).foregroundStyle(.tertiary).lineLimit(1)
                            }
                            Spacer(minLength: 8)
                            Button("Use Feed") { use(result) }
                        }.padding(.vertical, 5).contentShape(Rectangle()).onTapGesture(count: 2) { use(result) }
                    }.listStyle(.inset)
                }
            }
            HStack {
                Link(provider.title, destination: URL(string: provider == .podcastIndex ? "https://podcastindex.org" : "https://podcasts.apple.com")!)
                    .font(.caption)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }.padding(24).frame(width: 650, height: 590)
            .onChange(of: provider) { _, _ in
                searchTask?.cancel(); requestID = UUID(); results = []; errorMessage = nil; didSearch = false; isSearching = false
            }
            .onDisappear { searchTask?.cancel(); requestID = UUID() }
    }

    private func search() {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return }
        searchTask?.cancel()
        let id = UUID(), directory = provider
        requestID = id; isSearching = true; errorMessage = nil; didSearch = true
        searchTask = Task { @MainActor in
            defer { if requestID == id { isSearching = false } }
            do {
                let found = try await client.search(query: term, provider: directory)
                guard !Task.isCancelled, requestID == id else { return }
                results = found
            } catch is CancellationError { }
            catch { if !Task.isCancelled, requestID == id { errorMessage = error.localizedDescription } }
        }
    }

    private func use(_ result: PodcastDirectoryResult) { choose(result); dismiss() }
}

struct RadioDiscoverySheet: View {
    @Bindable var controller: RadioController
    @Bindable var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var draftQuery = ""
    @State private var searchTask: Task<Void, Never>?
    @State private var didSearch = false
    @State private var lastSearchedFilter: RadioSearchFilter?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Discover Internet Radio").font(.title2.weight(.semibold))
            HStack(spacing: 8) {
                TextField("Station name (optional)", text: $draftQuery)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(search)
                Button("Search", action: search)
                    .buttonStyle(.borderedProminent)
                    .disabled(controller.isSearching)
            }

            HStack(spacing: 8) {
                RadioFacetFilterButton(
                    title: "Country",
                    systemImage: "globe",
                    options: controller.facets.countries,
                    selection: $controller.filter.countries,
                    searchable: true,
                    onClose: searchIfFilterChanged
                )
                RadioFacetFilterButton(
                    title: "Language",
                    systemImage: "character.bubble",
                    options: controller.facets.languages,
                    selection: $controller.filter.languages,
                    searchable: true,
                    onClose: searchIfFilterChanged
                )
                RadioFacetFilterButton(
                    title: "Format",
                    systemImage: "waveform",
                    options: controller.facets.formats,
                    selection: $controller.filter.formats,
                    searchable: false,
                    onClose: searchIfFilterChanged
                )
                RadioBitrateFilterButton(
                    selection: $controller.filter.bitrates,
                    onClose: searchIfFilterChanged
                )
                RadioFacetFilterButton(
                    title: "Tags",
                    systemImage: "tag",
                    options: controller.facets.tags,
                    selection: $controller.filter.tags,
                    searchable: true,
                    onClose: searchIfFilterChanged
                )
                Spacer(minLength: 0)
            }

            if controller.filter.hasActiveFilters {
                RadioActiveFilterBar(
                    filter: controller.filter,
                    facets: controller.facets,
                    onClearCountries: { controller.filter.countries.clear(); searchIfFilterChanged() },
                    onClearLanguages: { controller.filter.languages.clear(); searchIfFilterChanged() },
                    onClearFormats: { controller.filter.formats.clear(); searchIfFilterChanged() },
                    onClearBitrates: { controller.filter.bitrates.removeAll(); searchIfFilterChanged() },
                    onClearTags: { controller.filter.tags.clear(); searchIfFilterChanged() },
                    onResetAll: {
                        controller.clearFilters()
                        if didSearch { search() }
                    }
                )
            }

            Group {
                if controller.isSearching {
                    ProgressView("Searching Radio Browser…").frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if controller.results.isEmpty {
                    ContentUnavailableView(
                        didSearch ? "No Stations Found" : "Find a Station",
                        systemImage: "antenna.radiowaves.left.and.right",
                        description: Text(didSearch
                                          ? "Try broadening one of your filters or choosing Another / Any."
                                          : "Select preloaded filters (OR within a filter, AND across filters) or enter a station name.")
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    RadioDiscoveryResultsList(
                        results: controller.results,
                        favoriteIDs: controller.favoriteStationIDs,
                        controller: controller
                    )
                }
            }
            if let error = controller.errorMessage {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 10) {
                Link("Radio Browser", destination: URL(string: "https://www.radio-browser.info")!).font(.caption)
                if controller.isLoadingFacets {
                    ProgressView().controlSize(.mini)
                    Text("Loading filters…").font(.caption).foregroundStyle(.secondary)
                } else if !controller.results.isEmpty {
                    Text("\(controller.results.count) \(controller.results.count == 1 ? "station" : "stations")")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(24)
        .frame(width: 760, height: 640)
        .onAppear {
            draftQuery = controller.query
            model.radioDiscoveryOwnsCertificates = true
        }
        .task {
            await controller.preloadFacets()
        }
        .onDisappear {
            searchTask?.cancel(); controller.cancelSearch()
            model.radioDiscoveryOwnsCertificates = false
            if model.certificatePrompts.first?.challenge.sourceID == RadioLibrary.sourceID { model.answerCertificate(false) }
        }
        .sheet(isPresented: Binding(get: { model.radioDiscoveryOwnsCertificates && !model.certificatePrompts.isEmpty }, set: { if !$0 && model.radioDiscoveryOwnsCertificates { model.answerCertificate(false) } })) {
            if let prompt = model.certificatePrompts.first { CertificateSheet(prompt: prompt, answer: model.answerCertificate) }
        }
    }

    private func search() {
        controller.query = draftQuery
        let current = controller.filter
        lastSearchedFilter = current
        searchTask?.cancel()
        didSearch = true
        searchTask = Task { await controller.search() }
    }

    private func searchIfFilterChanged() {
        controller.query = draftQuery
        let current = controller.filter
        guard current != lastSearchedFilter else { return }
        if didSearch || current.hasActiveFilters || !draftQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            search()
        }
    }
}

private struct RadioDiscoveryResultsList: View {
    let results: [RadioStationRecord]
    let favoriteIDs: Set<String>
    let controller: RadioController

    var body: some View {
        List(results) { station in
            let isFavorite = favoriteIDs.contains(station.id)
            HStack(spacing: 12) {
                RadioStationLabel(station: station, favoriteOverride: isFavorite)
                Spacer(minLength: 8)
                Button {
                    Task {
                        if isFavorite { await controller.removeFavorite(station) }
                        else { await controller.saveFavorite(station) }
                    }
                } label: {
                    Image(systemName: isFavorite ? "star.fill" : "star")
                }
                .help(isFavorite ? "Remove station from Favorites" : "Save station to Favorites")
                .accessibilityLabel(isFavorite ? "Remove \(station.title) from Favorites" : "Save \(station.title) to Favorites")
                Button("Play") { Task { await controller.addToPlaylist(station, playNow: true) } }
            }
            .padding(.vertical, 4)
            .contextMenu {
                RadioStationActions(controller: controller, station: station)
            }
        }
        .listStyle(.inset)
    }
}

private struct RadioFacetFilterButton: View {
    let title: String
    let systemImage: String
    let options: [RadioFacetOption]
    @Binding var selection: RadioFacetSelection
    let searchable: Bool
    let onClose: () -> Void

    @State private var isPresented = false
    @State private var filterText = ""

    private var filteredOptions: [RadioFacetOption] {
        let term = filterText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return options }
        return options.filter {
            $0.label.localizedStandardContains(term) || $0.id.localizedStandardContains(term)
        }
    }

    private var buttonLabel: String {
        guard !selection.isWildcard else { return title }
        let labels = options.filter { selection.selected.contains($0.id) }.map(\.label)
        var parts = labels
        if selection.includeOther { parts.append("Other") }
        let total = selection.selected.count + (selection.includeOther ? 1 : 0)
        if parts.isEmpty { return "\(title) (\(total))" }
        if parts.count == 1 { return "\(title): \(parts[0])" }
        return "\(title): \(parts.count)"
    }

    var body: some View {
        Button {
            isPresented.toggle()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: systemImage).font(.caption)
                Text(buttonLabel).lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary)
            }
        }
        .buttonStyle(.bordered)
        .tint(selection.isWildcard ? nil : .accentColor)
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(title).font(.headline)
                    Spacer()
                    Button("Any (All)") {
                        selection.clear()
                    }
                    .buttonStyle(.borderless)
                    .font(.caption)
                    .disabled(selection.isWildcard)
                }

                if searchable {
                    TextField("Filter \(title.lowercased())…", text: $filterText)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                }

                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        Button {
                            selection.clear()
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: selection.isWildcard ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(selection.isWildcard ? Color.accentColor : Color.secondary)
                                Text("Any (Wildcard)").fontWeight(selection.isWildcard ? .medium : .regular)
                                Spacer()
                            }
                            .contentShape(Rectangle())
                            .padding(.vertical, 3)
                            .padding(.horizontal, 4)
                        }
                        .buttonStyle(.plain)

                        Divider().padding(.vertical, 2)

                        ForEach(filteredOptions) { option in
                            let selected = selection.selected.contains(option.id)
                            Button {
                                selection.toggle(option.id)
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: selected ? "checkmark.square.fill" : "square")
                                        .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                                    Text(option.label).lineLimit(1)
                                    Spacer(minLength: 8)
                                    if option.stationCount > 0 {
                                        Text(compactCount(option.stationCount))
                                            .font(.caption2.monospacedDigit())
                                            .foregroundStyle(.tertiary)
                                    }
                                }
                                .contentShape(Rectangle())
                                .padding(.vertical, 3)
                                .padding(.horizontal, 4)
                            }
                            .buttonStyle(.plain)
                        }

                        Divider().padding(.vertical, 2)

                        Button {
                            selection.toggleOther()
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: selection.includeOther ? "checkmark.square.fill" : "square")
                                    .foregroundStyle(selection.includeOther ? Color.accentColor : Color.secondary)
                                Text("Other (not in list)")
                                Spacer()
                            }
                            .contentShape(Rectangle())
                            .padding(.vertical, 3)
                            .padding(.horizontal, 4)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .frame(maxHeight: 250)

                Text("Select multiple values to match any of them (OR).")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .padding(12)
            .frame(width: 245)
        }
        .onChange(of: isPresented) { _, presented in
            if !presented {
                filterText = ""
                onClose()
            }
        }
    }

    private func compactCount(_ count: Int) -> String {
        if count >= 1000 { return String(format: "%.1fk", Double(count) / 1000.0) }
        return "\(count)"
    }
}

private struct RadioBitrateFilterButton: View {
    @Binding var selection: Set<RadioBitrateFilter>
    let onClose: () -> Void
    @State private var isPresented = false

    private var buttonLabel: String {
        guard !selection.isEmpty else { return "Bitrate" }
        if selection.count == 1, let single = selection.first {
            return "Bitrate: \(single.shortLabel)"
        }
        return "Bitrate: \(selection.count)"
    }

    var body: some View {
        Button {
            isPresented.toggle()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "speedometer").font(.caption)
                Text(buttonLabel).lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary)
            }
        }
        .buttonStyle(.bordered)
        .tint(selection.isEmpty ? nil : .accentColor)
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Bitrate").font(.headline)
                    Spacer()
                    Button("Any (All)") {
                        selection.removeAll()
                    }
                    .buttonStyle(.borderless)
                    .font(.caption)
                    .disabled(selection.isEmpty)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Button {
                        selection.removeAll()
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: selection.isEmpty ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(selection.isEmpty ? Color.accentColor : Color.secondary)
                            Text("Any (Wildcard)").fontWeight(selection.isEmpty ? .medium : .regular)
                            Spacer()
                        }
                        .contentShape(Rectangle())
                        .padding(.vertical, 3)
                        .padding(.horizontal, 4)
                    }
                    .buttonStyle(.plain)

                    Divider().padding(.vertical, 2)

                    ForEach(RadioBitrateFilter.allCases.filter { $0 != .other }) { bucket in
                        let selected = selection.contains(bucket)
                        Button {
                            toggle(bucket)
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: selected ? "checkmark.square.fill" : "square")
                                    .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                                Text(bucket.label)
                                Spacer()
                            }
                            .contentShape(Rectangle())
                            .padding(.vertical, 3)
                            .padding(.horizontal, 4)
                        }
                        .buttonStyle(.plain)
                    }

                    Divider().padding(.vertical, 2)

                    let otherSelected = selection.contains(.other)
                    Button {
                        toggle(.other)
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: otherSelected ? "checkmark.square.fill" : "square")
                                .foregroundStyle(otherSelected ? Color.accentColor : Color.secondary)
                            Text(RadioBitrateFilter.other.label)
                            Spacer()
                        }
                        .contentShape(Rectangle())
                        .padding(.vertical, 3)
                        .padding(.horizontal, 4)
                    }
                    .buttonStyle(.plain)
                }

                Text("Select multiple ranges to match any of them (OR).")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .padding(12)
            .frame(width: 245)
        }
        .onChange(of: isPresented) { _, presented in
            if !presented { onClose() }
        }
    }

    private func toggle(_ bucket: RadioBitrateFilter) {
        if selection.contains(bucket) { selection.remove(bucket) }
        else { selection.insert(bucket) }
    }
}

private struct RadioActiveFilterBar: View {
    let filter: RadioSearchFilter
    let facets: RadioFacetCatalog
    let onClearCountries: () -> Void
    let onClearLanguages: () -> Void
    let onClearFormats: () -> Void
    let onClearBitrates: () -> Void
    let onClearTags: () -> Void
    let onResetAll: () -> Void

    private struct Pill: Identifiable {
        let id: String
        let title: String
        let summary: String
        let clear: () -> Void
    }

    private var pills: [Pill] {
        var result: [Pill] = []
        if !filter.countries.isWildcard {
            result.append(Pill(id: "country", title: "Country", summary: summary(filter.countries, options: facets.countries), clear: onClearCountries))
        }
        if !filter.languages.isWildcard {
            result.append(Pill(id: "language", title: "Language", summary: summary(filter.languages, options: facets.languages), clear: onClearLanguages))
        }
        if !filter.formats.isWildcard {
            result.append(Pill(id: "format", title: "Format", summary: summary(filter.formats, options: facets.formats), clear: onClearFormats))
        }
        if !filter.bitrates.isEmpty {
            let ordered = RadioBitrateFilter.allCases.filter { filter.bitrates.contains($0) }.map(\.shortLabel)
            result.append(Pill(id: "bitrate", title: "Bitrate", summary: ordered.joined(separator: " OR "), clear: onClearBitrates))
        }
        if !filter.tags.isWildcard {
            result.append(Pill(id: "tags", title: "Tags", summary: summary(filter.tags, options: facets.tags), clear: onClearTags))
        }
        return result
    }

    var body: some View {
        HStack(spacing: 6) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(Array(pills.enumerated()), id: \.element.id) { index, pill in
                        if index > 0 {
                            Text("AND")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                        HStack(spacing: 5) {
                            Text("\(pill.title):").fontWeight(.medium)
                            Text(pill.summary).lineLimit(1)
                            Button(action: pill.clear) {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Clear \(pill.title) filter")
                        }
                        .font(.caption)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.accentColor.opacity(0.12), in: Capsule())
                    }
                }
            }
            Button("Reset", action: onResetAll)
                .buttonStyle(.borderless)
                .font(.caption)
        }
    }

    private func summary(_ selection: RadioFacetSelection, options: [RadioFacetOption]) -> String {
        var names = options.filter { selection.selected.contains($0.id) }.map(\.label)
        let known = Set(options.map(\.id))
        let extras = selection.selected.filter { !known.contains($0) }.sorted()
        names.append(contentsOf: extras)
        if selection.includeOther { names.append("Other") }
        if names.count <= 3 { return names.joined(separator: " OR ") }
        return "\(names.prefix(2).joined(separator: " OR ")) OR +\(names.count - 2)"
    }
}

struct DirectoryArtwork: View {
    let url: URL?
    let symbol: String
    @State private var image: NSImage?

    var body: some View {
        Rectangle().fill(.quaternary).overlay {
            if let image {
                Image(nsImage: image).resizable().scaledToFit()
            } else {
                Image(systemName: symbol).resizable().scaledToFit().foregroundStyle(.tertiary).padding(10)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 5))
        .accessibilityHidden(true)
        .task(id: url) {
            guard let url else { image = nil; return }
            if let cached = DirectoryArtworkCache.shared.cachedImage(for: url) {
                image = cached
                return
            }
            image = nil
            let loaded = await DirectoryArtworkCache.shared.loadImage(for: url)
            if !Task.isCancelled { image = loaded }
        }
    }
}

private final class SendableImageCache: @unchecked Sendable {
    private let cache: NSCache<NSURL, NSImage> = {
        let c = NSCache<NSURL, NSImage>()
        c.countLimit = 300
        c.totalCostLimit = 24 * 1024 * 1024
        return c
    }()
    func object(for url: URL) -> NSImage? { cache.object(forKey: url as NSURL) }
    func setObject(_ image: NSImage, for url: URL, cost: Int) { cache.setObject(image, forKey: url as NSURL, cost: cost) }
}

private actor DirectoryArtworkCache {
    static let shared = DirectoryArtworkCache()

    private nonisolated let cache = SendableImageCache()
    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 5
        config.timeoutIntervalForResource = 8
        config.httpMaximumConnectionsPerHost = 2
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config)
    }()
    private var failed: Set<URL> = []
    private var activeCount = 0
    private var waiters: [(id: UUID, continuation: CheckedContinuation<Bool, Never>)] = []
    private let maxConcurrent = 6

    nonisolated func cachedImage(for url: URL) -> NSImage? {
        cache.object(for: url)
    }

    func loadImage(for url: URL) async -> NSImage? {
        if let cached = cache.object(for: url) { return cached }
        guard Self.isSupportedArtworkURL(url), !failed.contains(url) else { return nil }

        guard await acquireSlot() else { return nil }
        defer { releaseSlot() }

        if Task.isCancelled { return nil }
        if let cached = cache.object(for: url) { return cached }
        if failed.contains(url) { return nil }

        var request = URLRequest(url: url)
        request.timeoutInterval = 5
        request.setValue("Macarok/1.0", forHTTPHeaderField: "User-Agent")

        do {
            let (data, response) = try await session.data(for: request)
            guard !Task.isCancelled else { return nil }
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  !data.isEmpty, data.count <= 512 * 1024 else {
                markFailed(url)
                return nil
            }
            if let mime = http.mimeType?.lowercased(), !mime.isEmpty, mime != "application/octet-stream" {
                guard mime.hasPrefix("image/"), !mime.contains("svg") else {
                    markFailed(url)
                    return nil
                }
            }
            let decoded = await Task.detached(priority: .utility) {
                Self.decodeThumbnail(from: data, maxPixelSize: 96)
            }.value
            guard !Task.isCancelled else { return nil }
            guard let decoded else {
                markFailed(url)
                return nil
            }
            cache.setObject(decoded, for: url, cost: data.count)
            return decoded
        } catch {
            if !(error is CancellationError) && (error as? URLError)?.code != .cancelled {
                markFailed(url)
            }
            return nil
        }
    }

    private static func isSupportedArtworkURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http", url.host != nil else {
            return false
        }
        let ext = url.pathExtension.lowercased()
        if ext == "svg" || ext == "svgz" || ext == "html" || ext == "htm" || ext == "php" { return false }
        return true
    }

    private nonisolated static func decodeThumbnail(from data: Data, maxPixelSize: Int) -> NSImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
    }

    private func markFailed(_ url: URL) {
        if failed.count >= 500 { failed.removeAll(keepingCapacity: true) }
        failed.insert(url)
    }

    private func acquireSlot() async -> Bool {
        if Task.isCancelled { return false }
        if activeCount < maxConcurrent {
            activeCount += 1
            return true
        }
        let waiterID = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume(returning: false)
                } else if activeCount < maxConcurrent {
                    activeCount += 1
                    continuation.resume(returning: true)
                } else {
                    waiters.append((waiterID, continuation))
                }
            }
        } onCancel: {
            Task { await self.cancelWaiter(id: waiterID) }
        }
    }

    private func cancelWaiter(id: UUID) {
        if let index = waiters.firstIndex(where: { $0.id == id }) {
            let waiter = waiters.remove(at: index)
            waiter.continuation.resume(returning: false)
        }
    }

    private func releaseSlot() {
        while !waiters.isEmpty {
            let next = waiters.removeFirst()
            next.continuation.resume(returning: true)
            return
        }
        activeCount = max(0, activeCount - 1)
    }
}
