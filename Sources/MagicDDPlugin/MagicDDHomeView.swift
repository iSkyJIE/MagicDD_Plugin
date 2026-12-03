import SwiftUI
import UIKit
import GnoixPluginKit

// MARK: - Home view
//
// Paste a link -> detect the platform -> resolve via MoriCore -> pick a
// media item -> play it in the host web player or download it into the
// module's data directory. All user-visible strings go through
// `L.string(_:)` (plugin bundle, zh-Hans + en); no hardcoded Chinese-only
// UI. History is kept in `context.preferences` (max 20).
//
// NOTE: history lives here (same pattern as the template) under the
// distinct `MagicDDHistoryEntry` name so it cannot collide with a
// `HistoryEntry` type if `MoriHistory.swift` lands one; the download below
// is likewise inline (URLSession + `FilenameSanitizer`) so this view does
// not depend on `MoriDownloader`'s API. Either can be swapped for the
// shared implementation later without changing the UI.

/// One history row. Named `MagicDDHistoryEntry` (not `HistoryEntry`) to
/// avoid colliding with any `HistoryEntry` in `MoriHistory.swift`.
struct MagicDDHistoryEntry: Codable, Identifiable {
    var id: String { url }
    let url: String
    let title: String
    let platform: String
    let date: Date
}

@MainActor
final class MagicDDViewModel: ObservableObject {
    let context: GnoixModuleContext
    private let core: MoriCore

    @Published var urlText = ""
    @Published var isResolving = false
    @Published var result: ScrapeResult?
    @Published var detectedPlatform: MoriPlatform?
    @Published var errorKey: String?
    @Published var errorDetail: String?
    @Published var downloadProgress: Double?
    @Published var downloadingItemURL: String?
    @Published var downloadedFileName: String?
    @Published var history: [MagicDDHistoryEntry] = []
    @Published var showPlayer = false
    @Published var playingURL: String?

    private static let historyKey = "com.gnoix.plugin.magicdd.history"
    private static let filenameTemplateKey = "com.gnoix.plugin.magicdd.filenameTemplate"
    static let defaultFilenameTemplate = "%(title)s-%(id)s"

    init(context: GnoixModuleContext, core: MoriCore) {
        self.context = context
        self.core = core
        loadHistory()
    }

    func pasteFromClipboard() {
        if let text = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines),
           !text.isEmpty {
            urlText = text
        }
    }

    func resolve() async {
        let input = urlText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty else {
            errorKey = "home.error.invalidURL"
            errorDetail = nil
            return
        }
        guard context.network.isConnected else {
            errorKey = "home.error.network"
            errorDetail = nil
            return
        }
        // Platform detect first, so an unsupported link fails fast with a
        // clear message instead of a generic scraper error.
        guard let platform = core.supportedPlatform(for: input) else {
            errorKey = "home.error.unsupported"
            errorDetail = nil
            detectedPlatform = nil
            return
        }
        detectedPlatform = platform
        isResolving = true
        errorKey = nil
        errorDetail = nil
        result = nil
        downloadedFileName = nil
        defer { isResolving = false }
        do {
            let resolved = try await core.resolve(url: input)
            guard resolved.hasMedia else {
                errorKey = "home.error.noMedia"
                return
            }
            result = resolved
            addToHistory(url: input, title: resolved.title, platform: platform.displayName)
            context.logger.log("Resolved \(resolved.downloads.count) media via \(platform.displayName)", level: .info, tag: "MagicDDPlugin")
        } catch let error as MoriError {
            switch error {
            case .unsupportedPlatform:
                errorKey = "home.error.unsupported"
            case .scrapeFailed(let message):
                errorKey = "home.error.scrapeFailed"
                errorDetail = message
            case .noMedia:
                errorKey = "home.error.noMedia"
            case .engineNotReady(let detail):
                errorKey = "home.error.engineNotReady"
                errorDetail = detail
            }
            context.logger.log("Resolve failed: \(error.localizedDescription)", level: .warn, tag: "MagicDDPlugin")
        } catch {
            errorKey = "home.error.resolveFailed"
            context.logger.log("Resolve failed: \(error.localizedDescription)", level: .warn, tag: "MagicDDPlugin")
        }
    }

    func play(_ item: MediaItem) {
        playingURL = item.url
        showPlayer = true
    }

    func download(_ item: MediaItem) async {
        guard let url = item.urlValue else {
            errorKey = "home.error.download"
            errorDetail = nil
            return
        }
        downloadProgress = 0
        downloadingItemURL = item.url
        downloadedFileName = nil
        errorKey = nil
        errorDetail = nil
        defer {
            downloadProgress = nil
            downloadingItemURL = nil
        }
        do {
            var request = URLRequest(url: url)
            // The bundle's headers (often Referer/Cookie) MUST be sent.
            for (field, value) in item.headers {
                request.setValue(value, forHTTPHeaderField: field)
            }
            let downloadsDir = context.storage.dataDirectory.appendingPathComponent("Downloads", isDirectory: true)
            try FileManager.default.createDirectory(at: downloadsDir, withIntermediateDirectories: true)
            let filename = filename(for: item)
            let destination = downloadsDir.appendingPathComponent(filename)
            let (bytes, response) = try await URLSession.shared.bytes(for: request)
            let total = response.expectedContentLength
            var data = Data()
            if total > 0 { data.reserveCapacity(Int(total)) }
            var received: Int64 = 0
            for try await chunk in bytes {
                data.append(chunk)
                received += Int64(chunk.count)
                if total > 0 {
                    downloadProgress = Double(received) / Double(total)
                }
            }
            try data.write(to: destination, options: .atomic)
            downloadedFileName = filename
            context.logger.log("Downloaded: \(filename)", level: .info, tag: "MagicDDPlugin")
        } catch {
            errorKey = "home.error.download"
            context.logger.log("Download failed: \(error.localizedDescription)", level: .error, tag: "MagicDDPlugin")
        }
    }

    // MARK: Filename (template + sanitizer)

    /// Applies the user's filename template (`%(title)s`, `%(id)s`,
    /// `%(type)s`) and appends the extension inferred by
    /// `FilenameSanitizer`. `%(id)s` is the last path component of the
    /// source URL (e.g. a short-video id), falling back to "media".
    private func filename(for item: MediaItem) -> String {
        let template = context.preferences.string(forKey: Self.filenameTemplateKey)
            ?? Self.defaultFilenameTemplate
        let title = FilenameSanitizer.sanitize(result?.title ?? "")
        let id = FilenameSanitizer.sanitize(idFromSourceURL())
        let stem = template
            .replacingOccurrences(of: "%(title)s", with: title)
            .replacingOccurrences(of: "%(id)s", with: id)
            .replacingOccurrences(of: "%(type)s", with: FilenameSanitizer.sanitize(item.type))
        let cleanStem = FilenameSanitizer.sanitize(stem)
        return "\(cleanStem).\(FilenameSanitizer.fileExtension(for: item))"
    }

    private func idFromSourceURL() -> String {
        guard let sourceUrl = result?.sourceUrl,
              let url = URL(string: sourceUrl),
              !url.lastPathComponent.isEmpty else {
            return "media"
        }
        return url.deletingPathExtension().lastPathComponent
    }

    // MARK: History (preferences, max 20 entries)

    private func loadHistory() {
        guard let json = context.preferences.string(forKey: Self.historyKey),
              let data = json.data(using: .utf8),
              let entries = try? JSONDecoder().decode([MagicDDHistoryEntry].self, from: data) else {
            history = []
            return
        }
        history = entries
    }

    private func saveHistory() {
        guard let data = try? JSONEncoder().encode(history),
              let json = String(data: data, encoding: .utf8) else { return }
        context.preferences.set(json, forKey: Self.historyKey)
    }

    private func addToHistory(url: String, title: String, platform: String) {
        history.removeAll { $0.url == url }
        history.insert(MagicDDHistoryEntry(url: url, title: title, platform: platform, date: Date()), at: 0)
        history = Array(history.prefix(20))
        saveHistory()
    }

    func clearHistory() {
        history = []
        context.preferences.removeObject(forKey: Self.historyKey)
    }
}

struct MagicDDHomeView: View {
    let context: GnoixModuleContext
    let core: MoriCore
    @StateObject private var viewModel: MagicDDViewModel
    @StateObject private var language = LanguageRefresh()

    init(context: GnoixModuleContext, core: MoriCore) {
        self.context = context
        self.core = core
        _viewModel = StateObject(wrappedValue: MagicDDViewModel(context: context, core: core))
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack {
                        TextField(L.string("home.urlPlaceholder"), text: $viewModel.urlText)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.URL)
                        Button(L.string("home.paste")) { viewModel.pasteFromClipboard() }
                    }
                    Button {
                        Task { await viewModel.resolve() }
                    } label: {
                        if viewModel.isResolving {
                            ProgressView(L.string("home.resolving"))
                        } else {
                            Text(L.string("home.resolve"))
                                .frame(maxWidth: .infinity)
                        }
                    }
                    .disabled(viewModel.isResolving || viewModel.urlText.isEmpty)
                    if let platform = viewModel.detectedPlatform {
                        Label("\(L.string("home.platform")): \(platform.displayName)", systemImage: "globe")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    Text(L.string("home.hint"))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                if let errorKey = viewModel.errorKey {
                    Section {
                        Label(L.string(errorKey), systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.red)
                        if let detail = viewModel.errorDetail, !detail.isEmpty {
                            Text(detail)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                if let result = viewModel.result {
                    Section(L.string("home.result")) {
                        resultCard(result)
                    }

                    Section(L.string("home.media")) {
                        Text(L.string("home.mediaHint"))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        ForEach(result.downloads) { item in
                            mediaRow(item)
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    Task { await viewModel.download(item) }
                                }
                        }
                    }

                    if let progress = viewModel.downloadProgress {
                        Section {
                            ProgressView(value: progress) {
                                Text(L.string("home.downloading"))
                            }
                        }
                    }
                    if let fileName = viewModel.downloadedFileName {
                        Section {
                            Label("\(L.string("home.downloaded")): \(fileName)", systemImage: "checkmark.circle")
                        }
                    }
                }

                if !viewModel.history.isEmpty {
                    Section(L.string("home.history")) {
                        ForEach(viewModel.history) { entry in
                            Button {
                                viewModel.urlText = entry.url
                                Task { await viewModel.resolve() }
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(entry.title.isEmpty ? entry.url : entry.title)
                                        .lineLimit(1)
                                    Text(entry.platform)
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        Button(L.string("home.clearHistory"), role: .destructive) {
                            viewModel.clearHistory()
                        }
                    }
                } else {
                    Section(L.string("home.history")) {
                        Text(L.string("home.emptyHistory"))
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle(L.string("plugin.title"))
            .sheet(isPresented: $viewModel.showPlayer) {
                if let url = viewModel.playingURL {
                    GnoixPlayerSurfaceRegistry.makeWebPlayer(url: url)
                }
            }
        }
        // Re-render when the host language changes (see Localization.swift).
        .id(language.tick)
    }

    private func resultCard(_ result: ScrapeResult) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let thumbnailURL = result.thumbnailURL {
                AsyncImage(url: thumbnailURL) { image in
                    image.resizable().scaledToFit()
                } placeholder: {
                    Color.secondary.opacity(0.2).frame(height: 120)
                }
                .clipShape(RoundedRectangle(cornerRadius: 8))
            }
            Text(result.title.isEmpty ? result.sourceUrl : result.title)
                .font(.headline)
            HStack(spacing: 12) {
                if !result.author.isEmpty {
                    Label(result.author, systemImage: "person")
                }
                Label(mediaKindLabel(result.type), systemImage: "photo")
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
        }
    }

    private func mediaRow(_ item: MediaItem) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(mediaLabel(item))
                        .font(.subheadline)
                    if item.isMirror {
                        Text(L.string("home.mirror"))
                            .font(.caption)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Color.secondary.opacity(0.2))
                            .clipShape(Capsule())
                    }
                }
                if viewModel.downloadingItemURL == item.url,
                   let progress = viewModel.downloadProgress {
                    ProgressView(value: progress)
                } else {
                    Text(L.string("home.download"))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            Button(L.string("home.play")) { viewModel.play(item) }
                .buttonStyle(.bordered)
        }
    }

    /// "720p · 128kbps" style label: the bundle's free-form type plus its
    /// quality string when present.
    private func mediaLabel(_ item: MediaItem) -> String {
        if let quality = item.quality, !quality.isEmpty, quality != item.type {
            return "\(item.type) · \(quality)"
        }
        return item.type
    }

    private func mediaKindLabel(_ kind: MediaKind) -> String {
        switch kind {
        case .video: return L.string("home.type.video")
        case .image: return L.string("home.type.image")
        case .audio: return L.string("home.type.audio")
        case .unknown: return L.string("home.type.unknown")
        }
    }
}
