import Foundation
import Observation

/// Paths only: browsing Recents never enumerates a disk or wakes a detached volume.
nonisolated struct RecentItem: Codable, Equatable, Identifiable, Sendable {
    let path: String
    let directory: Bool
    var id: String { path }
    var url: URL { URL(fileURLWithPath: path, isDirectory: directory) }
}

@Observable final class RecentItems {
    static let shared = RecentItems()
    private static let key = "recentItems.v1"
    private static let legacyKey = "recentFolders.v1"
    private let defaults: UserDefaults
    private(set) var items: [RecentItem] = []
    var folders: [URL] { items.lazy.filter(\.directory).prefix(20).map(\.url) }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let stored = defaults.data(forKey: Self.key)
        let rows = stored.flatMap { try? JSONDecoder().decode([RecentItem].self, from: $0) }
            ?? (defaults.stringArray(forKey: Self.legacyKey) ?? []).map { RecentItem(path: $0, directory: true) }
        var seen = Set<String>()
        items = rows.filter { $0.path.hasPrefix("/") && !TrashLocation.contains($0.url) && seen.insert($0.path).inserted }.prefix(50).map { $0 }
        if defaults.object(forKey: Self.legacyKey) != nil {
            save()
            defaults.removeObject(forKey: Self.legacyKey)
        }
    }

    func record(_ url: URL, directory: Bool) {
        guard url.isFileURL, VaultLibrary.shared.owner(of: url) == nil, !TrashLocation.contains(url) else { return }
        let item = RecentItem(path: url.standardizedFileURL.path, directory: directory)
        guard items.first != item else { return }
        items.removeAll { $0.path == item.path }
        items.insert(item, at: 0)
        if items.count > 50 { items.removeLast(items.count - 50) }
        save()
    }

    func clearFolders() { items.removeAll(where: \.directory); save() }
    func clear() { items.removeAll(); save() }

    private func save() {
        if let data = try? JSONEncoder().encode(items) { defaults.set(data, forKey: Self.key) }
    }
}
