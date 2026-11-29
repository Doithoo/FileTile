import AudioToolbox
import Foundation

enum TrashSound {
    // Use the copy supplied by macOS. If the sound is unavailable, trashing stays silent.
    static let soundID: SystemSoundID? = {
        let component = URL(fileURLWithPath: "/System/Library/Components/CoreAudio.component")
        guard let url = Bundle(url: component)?.sharedSupportURL?
            .appending(path: "SystemSounds/finder/move to trash.aif") else { return nil }
        var id: SystemSoundID = 0
        return AudioServicesCreateSystemSoundID(url as CFURL, &id) == noErr ? id : nil
    }()

    static func play() {
        // Registered system sounds respect the user's interface sound effects preference.
        if let soundID { AudioServicesPlaySystemSound(soundID) }
    }
}

/// Remember display order before the directory watcher can remove the selected rows.
struct TrashSelection {
    private let rows: [FileItem]
    private let last: Int
    private let targets: Set<URL>
    private let directory: URL
    private let filter: String
    private let criteria: SearchCriteria
    private let tag: String?
    private let savedSearch: UUID?
    private let sort: [KeyPathComparator<FileItem>]
    private let recursive: Bool
    private let viewMode: Int

    init?(_ pane: PaneModel, targets: Set<URL>) {
        guard targets == pane.selection, !targets.isEmpty else { return nil }
        let rows = pane.sortedItems
        guard let last = rows.lastIndex(where: { targets.contains($0.url) }) else { return nil }
        self.rows = rows
        self.last = last
        self.targets = targets
        directory = pane.currentURL
        filter = pane.filter
        criteria = pane.criteria
        tag = pane.tagFilter
        savedSearch = pane.savedSearchID
        sort = pane.sortOrder
        recursive = pane.searchSubfolders
        viewMode = pane.viewMode
    }

    func apply(to pane: PaneModel, moved: Set<URL>) {
        guard !moved.isEmpty, pane.currentURL == directory, pane.filter == filter,
              pane.criteria == criteria, pane.tagFilter == tag, pane.savedSearchID == savedSearch,
              pane.sortOrder == sort, pane.searchSubfolders == recursive, pane.viewMode == viewMode,
              pane.selection.isSubset(of: targets) else { return }

        let visible = Set(pane.sortedItems.map(\.url))
        let removedPaths = Set(moved.map(\.path))
        func survives(_ url: URL) -> Bool {
            guard visible.contains(url) else { return false }
            // Expanded folders and recursive searches can also show a removed item's children.
            var path = url.path[...]
            while !path.isEmpty {
                if removedPaths.contains(String(path)) { return false }
                guard let slash = path.lastIndex(of: "/") else { break }
                path = path[..<slash]
            }
            return true
        }

        let remaining = pane.selection.filter(survives)
        if !remaining.isEmpty { pane.selection = remaining; return }
        let next = rows[(last + 1)...].first { survives($0.url) }
            ?? rows[..<last].reversed().first { survives($0.url) }
        pane.selection = next.map { [$0.url] } ?? []
    }
}
