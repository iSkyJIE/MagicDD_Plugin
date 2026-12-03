import Foundation
import GnoixPluginKit

// MARK: - MoriHistory: resolve history in context.preferences
//
// Same pattern as the template's HistoryEntry handling (JSON-encoded
// array under one preferences key, max 20 entries, newest first,
// re-resolving the same URL moves it to the top instead of duplicating).
// `platform` is the display name (e.g. "YouTube"), kept as a plain
// String so the entry stays trivially Codable.

public struct HistoryEntry: Codable, Identifiable, Equatable {
    public var id: String { url }
    public let url: String
    public let title: String
    public let platform: String
    public let date: Date

    public init(url: String, title: String, platform: String, date: Date = Date()) {
        self.url = url
        self.title = title
        self.platform = platform
        self.date = date
    }
}

public final class MoriHistory {

    public static let maxEntries = 20
    private static let historyKey = "com.gnoix.plugin.magicdd.history"

    private let context: GnoixModuleContext

    public init(context: GnoixModuleContext) {
        self.context = context
    }

    public func load() -> [HistoryEntry] {
        guard let json = context.preferences.string(forKey: Self.historyKey),
              let data = json.data(using: .utf8),
              let entries = try? JSONDecoder().decode([HistoryEntry].self, from: data) else {
            return []
        }
        return entries
    }

    public func add(url: String, title: String, platform: String) {
        var entries = load()
        entries.removeAll { $0.url == url }
        entries.insert(HistoryEntry(url: url, title: title, platform: platform, date: Date()), at: 0)
        save(Array(entries.prefix(Self.maxEntries)))
    }

    public func clear() {
        context.preferences.removeObject(forKey: Self.historyKey)
    }

    private func save(_ entries: [HistoryEntry]) {
        guard let data = try? JSONEncoder().encode(entries),
              let json = String(data: data, encoding: .utf8) else { return }
        context.preferences.set(json, forKey: Self.historyKey)
    }
}
