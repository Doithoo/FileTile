import SwiftUI
import Observation

@Observable
final class PaneModel: Identifiable {
    let id = UUID()
    var columnLayouts: [String: ListColumnLayout] = [:]
    private var privateColumnLayouts: [String: ListColumnLayout] = [:]

    var columnLocation: String {
        if let savedSearchID { return "saved:" + savedSearchID.uuidString }
        if let tagFilter { return "tag:" + tagFilter }
        if !currentURL.isFileURL { return "virtual:" + currentURL.absoluteString }
        return (searchActive ? "search:" : "folder:") + currentURL.path
    }

    func columnLayout(at key: String) -> ListColumnLayout {
        privateColumnLayouts[key] ?? columnLayouts[key] ?? .initial
    }

    func setColumnLayout(_ layout: ListColumnLayout, at key: String) {
        guard key == columnLocation, layout != columnLayout(at: key) else { return }
        let override = layout == .initial ? nil : layout
        if VaultLibrary.shared.owner(of: currentURL) != nil {
            privateColumnLayouts[key] = override
        } else {
            columnLayouts[key] = override
        }
    }

    var currentURL: URL = FileManager.default.homeDirectoryForCurrentUser {
        didSet {
            if oldValue != currentURL && (!oldValue.isFileURL || !currentURL.isFileURL) {
                lastRecordedDirectory = nil
                if oldValue.isFileURL { previousDirectoryExpansions = expanded }
                expanded = currentURL.isFileURL ? previousDirectoryExpansions : []
                if currentURL.isFileURL { previousDirectoryExpansions = [] }
                invalidateRows()
            }
        }
    }
    private var previousDirectoryExpansions = Set<URL>()
    var items: [FileItem] = [] { didSet { invalidateRows() } }
    var selection = Set<URL>()
    private static let nameAscending = KeyPathComparator(\FileItem.name, comparator: .localizedStandard)
    private static let nameDescending = KeyPathComparator(\FileItem.name, comparator: .localizedStandard, order: .reverse)
    var sortOrder: [KeyPathComparator<FileItem>] = [PaneModel.nameAscending] { didSet { if oldValue != sortOrder { invalidateRows() } } }
    var errorMessage: String?
    private(set) var trashAccessDenied = false
    var loading = false
    var searchTruncated = false
    private(set) var isVisible = false
    @ObservationIgnored private var visibleOwners = Set<UUID?>()
    @ObservationIgnored private var needsDirectoryRefresh = false
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var loadGeneration = UUID()
    @ObservationIgnored private var lastRecordedDirectory: URL?
    /// A navigation location, never a directory for file operations.
    static let recentsURL = URL(string: "filetile://sidebar/recents")!
    static let allTagsURL = URL(string: "filetile://sidebar/tags")!
    var isAllTags: Bool { tagFilter == nil && currentURL == Self.allTagsURL }
    var isRecents: Bool { tagFilter == nil && currentURL == Self.recentsURL }
    var recentsSort: [KeyPathComparator<FileItem>] = [] { didSet { invalidateRows() } }
    var combinedTrash: Bool { tagFilter == nil && TrashLocation.isCombined(currentURL) }
    var revision = 0
    var criteria = SearchCriteria() { didSet { invalidateRows(); if !treeActive { cancelExpandAll() }; if searchSubfolders { restartSearch() } } }
    var hasSearchFilters: Bool { !filter.isEmpty || !criteria.isEmpty }
    @ObservationIgnored private var pendingSelection: Set<URL>?
    var filter = "" { didSet { invalidateRows(); if !treeActive { cancelExpandAll() }; if searchSubfolders { restartSearch() } } }
    /// Search the filter text in all subfolders instead of only filtering the current folder.
    var searchSubfolders = UserDefaults.standard.bool(forKey: "searchSubfolders") {
        didSet {
            invalidateRows()
            UserDefaults.standard.set(searchSubfolders, forKey: "searchSubfolders")
            restartSearch()
        }
    }
    var searchResults: [FileItem] = [] { didSet { invalidateRows() } }
    var searching = false
    var foldersScanned = 0
    /// Name of the tag whose files are shown (a Spotlight search over the whole Mac), nil in a normal folder.
    private(set) var tagFilter: String? { didSet { invalidateRows() } }
    /// Set when the list shows a saved search (tagFilter then holds its name).
    var savedSearchID: UUID?
    var tagResults: [FileItem] = [] { didSet { invalidateRows() } }
    var tagSearching = false
    @ObservationIgnored private var tagTask: Task<Void, Never>?
    var title: String {
        if let vault = VaultLibrary.shared.owner(of: currentURL), (VaultLibrary.shared.mounted[vault.id] ?? []).contains(where: { $0.path == currentURL.path }) { return vault.name }
        return tagFilter ?? (isAllTags ? L10n.tr("All Tags") : isRecents ? L10n.tr("Recents") : TrashLocation.isRoot(currentURL) ? L10n.tr("Trash") : CloudLocation.title(for: currentURL))
    }
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    var searchActive: Bool { currentURL.isFileURL && tagFilter == nil && searchSubfolders && hasSearchFilters }
    /// Only a real, single-folder listing has an implicit destination. A local
    /// name filter still shows that folder; a recursive or tagged result does not.
    var displayedDirectory: URL? {
        currentURL.isFileURL && tagFilter == nil && !searchActive ? currentURL : nil
    }
    var creationDirectory: URL? {
        displayedDirectory.flatMap { FileCreation.canCreate(in: $0) ? $0 : nil }
    }
    /// 0 = list, 1 = icons
    var viewMode = 0 { didSet { invalidateRows(); if !treeActive { cancelExpandAll() } } }
    var showHidden = UserDefaults.standard.bool(forKey: "showHidden") { didSet { cancelExpandAll() } }

    private struct Location {
        let url: URL
        let catalogTag: String?
    }
    private var location: Location {
        Location(url: currentURL, catalogTag: currentURL == Self.allTagsURL && savedSearchID == nil ? tagFilter : nil)
    }
    private var backStack: [Location] = []
    private var forwardStack: [Location] = []

    var canGoBack: Bool { !backStack.isEmpty }
    var canGoForward: Bool { !forwardStack.isEmpty }
    var canGoUp: Bool { currentURL.isFileURL && currentURL.path != "/" }

    // Views must observe row changes even on a cache hit. Selection is independent.
    private var rowRevision = 0
    @ObservationIgnored private var cachedRows: (foldersFirst: Bool, items: [FileItem])?
    @ObservationIgnored private var cachedFolderURLs: Set<URL>?
    func folders(in targets: Set<URL>) -> Set<URL> {
        guard !targets.isEmpty else { return [] }
        _ = rowRevision
        if cachedFolderURLs == nil {
            cachedFolderURLs = Set(sortedItems.lazy.filter(\.isDirectory).map(\.url))
        }
        return cachedFolderURLs?.intersection(targets) ?? []
    }

    private func invalidateRows() {
        cachedFolderURLs = nil
        cachedRows = nil
        rowRevision &+= 1
    }

    var sortedItems: [FileItem] {
        _ = rowRevision
        let foldersFirst = UserDefaults.standard.object(forKey: "foldersFirst") as? Bool ?? true
        if let cachedRows, cachedRows.foldersFirst == foldersFirst { return cachedRows.items }
        let visible: [FileItem]
        if tagFilter != nil {
            visible = filter.isEmpty ? tagResults : tagResults.filter { $0.name.localizedCaseInsensitiveContains(filter) }
        } else {
            visible = searchActive ? searchResults
                : hasSearchFilters ? items.filter { criteria.matches(withApplicationSize($0), name: filter) } : items
        }
        let top = isRecents ? (recentsSort.isEmpty ? visible : visible.sorted(using: recentsSort)) : ordered(visible, foldersFirst: foldersFirst)
        var result = top
        tagDepths.removeAll(keepingCapacity: true)
        if treeActive && !expanded.isEmpty {
            if tagFilter != nil || isRecents {
                result = flattenTagResults(top, foldersFirst: foldersFirst)
            } else {
                result = flatten(top, foldersFirst: foldersFirst)
            }
        }
        cachedRows = (foldersFirst, result)
        return result
    }

    private func ordered(_ list: [FileItem], foldersFirst: Bool) -> [FileItem] {
        let sized = applicationSizes.isEmpty ? list : list.map(withApplicationSize)
        // Keep the system's natural ordering while avoiding a type-erased key
        // path comparison for every pair in the default Name sort.
        if sortOrder.count == 1, let order = sortOrder.first,
           order == Self.nameAscending || order == Self.nameDescending {
            let before: ComparisonResult = order.order == .forward ? .orderedAscending : .orderedDescending
            let comparator = String.StandardComparator.localizedStandard
            return sized.sorted { lhs, rhs in
                if foldersFirst && lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
                return comparator.compare(lhs.name, rhs.name) == before
            }
        }
        let sorted = sized.sorted(using: sortOrder)
        guard foldersFirst else { return sorted }
        return sorted.filter { $0.isDirectory } + sorted.filter { !$0.isDirectory }
    }

    // MARK: Folders opened in place (list view)

    /// Folders that are open in the list. Kept while moving between folders, cleared only by closing them.
    var expanded = Set<URL>() { didSet { invalidateRows() } }
    private var children: [URL: [FileItem]] = [:] { didSet { invalidateRows() } }
    var loadingFolders = Set<URL>()
    var expansionErrors: [URL: String] = [:]
    @ObservationIgnored private var expansionTasks: [URL: Task<Void, Never>] = [:]

    private(set) var expandingAll = false
    @ObservationIgnored private var expandAllTask: Task<Void, Never>?
    @ObservationIgnored private var expandAllGeneration = UUID()

    @ObservationIgnored private var tagDepths: [URL: Int] = [:]
    private var directoryTree: (open: Set<URL>, children: [URL: [FileItem]])?
    var directoryExpansions: Set<URL> { directoryTree?.open ?? expanded }
    private var treeRoots: [FileItem] { tagFilter == nil ? items : tagResults }

    var canExpandAll: Bool { treeActive && !loading && treeRoots.contains(where: \.expandable) }
    var canCollapseAll: Bool { treeActive && (expandingAll || !expanded.isEmpty) }

    func cancelExpandAll() {
        expandAllTask?.cancel()
        expandAllTask = nil
        expandAllGeneration = UUID()
        expandingAll = false
    }

    func toggleExpandAll() {
        if expandingAll { cancelExpandAll() } else { expandAll() }
    }

    /// Read off the main thread and apply a single bounded tree update. Cancelling
    /// preserves the tree as it was before the request; stale workers cannot reopen it.
    func expandAll(limits: FolderExpansion.Limits = .init()) {
        guard canExpandAll, !expandingAll else { return }
        cancelExpansions()
        let generation = UUID()
        expandAllGeneration = generation
        expandingAll = true
        let root = currentURL, hidden = showHidden, roots = treeRoots
        expandAllTask = Task { [weak self] in
            let worker = Task.detached(priority: .userInitiated) {
                try FolderExpansion.read(roots: roots, hidden: hidden, limits: limits)
            }
            let result = await withTaskCancellationHandler { await worker.result } onCancel: { worker.cancel() }
            guard let self, !Task.isCancelled, self.expandAllGeneration == generation,
                  self.currentURL == root, self.treeActive, self.showHidden == hidden else { return }
            self.expandingAll = false
            self.expandAllTask = nil
            if case .success(let tree) = result {
                self.children.merge(tree.children) { _, new in new }
                self.expanded.formUnion(tree.children.keys)
                for url in tree.children.keys { self.expansionErrors[url] = nil }
                self.expansionErrors.merge(tree.errors) { _, new in new }
                self.observeTags(tree.children.values.flatMap { $0 })
                if tree.limited {
                    self.errorMessage = L10n.tr("Expansion stopped at the display limit (\(limits.folders) folders, \(limits.items) items, or \(limits.depth) levels). Open a subfolder to continue.")
                } else if !tree.errors.isEmpty {
                    self.errorMessage = L10n.tr("Could not expand \(tree.errors.count) folder(s). Other accessible folders were expanded.")
                }
            }
        }
    }

    /// Both directory and tag lists can be browsed in place; search results stay flat.
    var treeActive: Bool { !isAllTags && viewMode == 0 && savedSearchID == nil && !hasSearchFilters }

    /// How deep a row is below the folder that is shown (0 = directly inside it).
    func level(of url: URL) -> Int {
        guard treeActive else { return 0 }
        if tagFilter != nil || isRecents { return tagDepths[url] ?? 0 }
        let base = combinedTrash ? TrashLocation.root(containing: url) ?? currentURL : currentURL
        return max(0, url.pathComponents.count - base.pathComponents.count - 1)
    }

    private func flatten(_ list: [FileItem], foldersFirst: Bool) -> [FileItem] {
        var out: [FileItem] = []
        for item in list {
            out.append(item)
            if item.expandable, expanded.contains(item.url), let kids = children[item.url] {
                out += flatten(ordered(kids, foldersFirst: foldersFirst), foldersFirst: foldersFirst)
            }
        }
        return out
    }

    // A tag match is a root unless an open, reachable folder already displays it.
    // Discover these edges first: the child can sort before its tagged parent.
    private func flattenTagResults(_ roots: [FileItem], foldersFirst: Bool) -> [FileItem] {
        var nested = Set<URL>(), visited = Set<URL>()
        func discover(_ folder: FileItem) {
            guard folder.expandable, expanded.contains(folder.url),
                  visited.insert(folder.url).inserted, let list = children[folder.url] else { return }
            for item in list {
                nested.insert(item.url)
                discover(item)
            }
        }
        roots.forEach(discover)
        var rows = [FileItem]()
        func append(_ item: FileItem, depth: Int) {
            guard tagDepths[item.url] == nil else { return }
            tagDepths[item.url] = depth
            rows.append(depth == 0 ? item : Self.withParentFolder(item))
            if item.expandable, expanded.contains(item.url), let list = children[item.url] {
                for child in ordered(list, foldersFirst: foldersFirst) { append(child, depth: depth + 1) }
            }
        }
        for root in roots where !nested.contains(root.url) { append(root, depth: 0) }
        return rows
    }

    nonisolated static func readDirectory(_ dir: URL, hidden: Bool, explicitRoot: Bool = false) throws -> [FileItem] {
        let physical = dir.resolvingSymlinksInPath()
        let linked = physical.path != dir.path
        let urls = try FileManager.default.contentsOfDirectory(
            at: explicitRoot && linked ? physical : dir, includingPropertiesForKeys: FileItem.keys, options: hidden ? [] : [.skipsHiddenFiles])
        return try urls.map { url in
            try Task.checkCancellation()
            return FileItem(url: url, displayedURL: linked ? dir.appendingPathComponent(url.lastPathComponent, isDirectory: url.hasDirectoryPath) : nil)
        }
    }

    func toggleExpanded(_ url: URL) {
        let url = url.standardizedFileURL
        if expanded.contains(url) { collapse(url) } else { expand(url) }
    }

    func expand(_ url: URL) {
        let url = url.standardizedFileURL
        guard treeActive, !loadingFolders.contains(url), FileItem(url: url).expandable,
              (tagFilter != nil || combinedTrash || isRecents ? sortedItems.contains { $0.url == url }
                                : url.path.hasPrefix(currentURL.path == "/" ? "/" : currentURL.path + "/")) else { return }
        expanded.insert(url)
        loadingFolders.insert(url)
        expansionErrors[url] = nil
        let hidden = showHidden
        let root = currentURL
        expansionTasks[url]?.cancel()
        expansionTasks[url] = Task { [weak self] in
            let worker = Task.detached(priority: .userInitiated) { try Self.readDirectory(url, hidden: hidden) }
            let result = await withTaskCancellationHandler { await worker.result } onCancel: { worker.cancel() }
            guard let self, !Task.isCancelled, self.currentURL == root, self.expanded.contains(url) else { return }
            self.loadingFolders.remove(url)
            self.expansionTasks[url] = nil
            switch result {
            case .success(let items):
                self.children[url] = items
                self.observeTags(items)
            case .failure(let error):
                self.expanded.remove(url)
                self.expansionErrors[url] = error.localizedDescription
                self.errorMessage = L10n.tr("Could not expand \(url.lastPathComponent): \(error.localizedDescription)")
            }
        }
    }

    func collapse(_ url: URL) {
        cancelExpandAll()
        let url = url.standardizedFileURL
        let prefix = url.path + "/"
        for key in Array(expansionTasks.keys) where key == url || key.path.hasPrefix(prefix) {
            expansionTasks.removeValue(forKey: key)?.cancel()
            loadingFolders.remove(key)
        }
        expanded = expanded.filter { $0 != url && !$0.path.hasPrefix(prefix) }
        children = children.filter { $0.key != url && !$0.key.path.hasPrefix(prefix) }
        if tagFilter == nil && !isRecents { selection = selection.filter { !$0.path.hasPrefix(prefix) } }
        else if !selection.isEmpty { selection.formIntersection(sortedItems.map(\.url)) }
    }

    func collapseAll() {
        cancelExpandAll()
        expansionTasks.values.forEach { $0.cancel() }
        expansionTasks.removeAll()
        loadingFolders.removeAll()
        expanded.removeAll()
        children.removeAll()
        if combinedTrash || isRecents { selection.formIntersection(items.map(\.url)) }
        else if tagFilter == nil { selection = selection.filter { $0.deletingLastPathComponent() == currentURL } }
        else { selection.formIntersection(tagResults.map(\.url)) }
    }

    func setVisible(_ value: Bool, owner: UUID? = nil) {
        // During a split or drag SwiftUI can mount the new view before retiring its predecessor.
        if value { visibleOwners.insert(owner) } else { visibleOwners.remove(owner) }
        let visible = !visibleOwners.isEmpty
        guard visible != isVisible else { return }
        isVisible = visible
        if visible {
            lastRecordedDirectory = nil
            reload(keepSelection: true)
            if searchActive { restartSearch() }
            if tagFilter != nil { startTagQuery() }
        }
        else { stop() }
    }

    func stop() {
        visibleOwners.removeAll()
        isVisible = false
        needsDirectoryRefresh = false
        stopWatching()
        loadTask?.cancel()
        loadGeneration = UUID()
        loading = false
        searchTask?.cancel()
        searching = false
        sizeTask?.cancel()
        tagTask?.cancel()
        cancelExpansions()
    }

    private func cancelExpansions() {
        cancelExpandAll()
        expansionTasks.values.forEach { $0.cancel() }
        expansionTasks.removeAll()
        loadingFolders.removeAll()
    }

    init(url: URL? = nil) {
        if let url { currentURL = url.standardizedFileURL }
    }

    func navigate(to url: URL) {
        pendingSelection = nil
        let target = url.standardizedFileURL
        let old = location
        guard target != currentURL || tagFilter != nil else { return }
        clearTag()
        if target == currentURL && old.catalogTag == nil { load(); return }
        backStack.append(old)
        forwardStack.removeAll()
        currentURL = target
        clearSearch()
        load()
    }

    func navigateSelecting(_ url: URL) {
        navigateSelecting([url])
    }

    func navigateSelecting(_ urls: Set<URL>) {
        let targets = Set(urls.map(\.standardizedFileURL))
        guard let parent = targets.first?.deletingLastPathComponent(),
              targets.allSatisfy({ $0.deletingLastPathComponent().path == parent.path }) else { return }
        clearSearch()
        clearTag()
        let revealHidden = !showHidden && targets.contains { $0.lastPathComponent.hasPrefix(".") }
        let sameFolder = currentURL.path == parent.path
        if revealHidden { showHidden = true }
        navigate(to: parent)
        if revealHidden && sameFolder { load() }
        if !loading, targets.isSubset(of: Set(items.map(\.url))) {
            selection = targets
        } else {
            if !loading { load() }
            pendingSelection = targets
        }
    }

    func clearSearch() {
        pendingSelection = nil
        filter = ""
        criteria = SearchCriteria()
        stopSearch()
        searchResults = []
        selection.removeAll()
    }

    func leaveVault(_ root: URL) {
        let tree = FileOperationSafety.RelativeRoot(root)
        func inside(_ url: URL) -> Bool { url.isFileURL && tree.relative(url) != nil }
        if inside(currentURL) { navigate(to: FileManager.default.homeDirectoryForCurrentUser) }
        backStack.removeAll { inside($0.url) }; forwardStack.removeAll { inside($0.url) }
        previousDirectoryExpansions = previousDirectoryExpansions.filter { !inside($0) }
        expanded = expanded.filter { !inside($0) }
        children = children.filter { !inside($0.key) }
        items.removeAll { inside($0.url) }; searchResults.removeAll { inside($0.url) }
        tagResults.removeAll { inside($0.url) }; selection = selection.filter { !inside($0) }
    }

    func goBack() {
        guard let prev = backStack.popLast() else { return }
        forwardStack.append(location)
        restore(prev)
    }

    func goForward() {
        guard let next = forwardStack.popLast() else { return }
        backStack.append(location)
        restore(next)
    }

    private func restore(_ destination: Location) {
        clearTag()
        currentURL = destination.url
        clearSearch()
        load()
        if let name = destination.catalogTag { beginTag(name) }
    }

    func goUp() {
        guard canGoUp else { return }
        navigate(to: currentURL.deletingLastPathComponent())
    }

    /// Explicitly browse a package while ordinary Open keeps launching it.
    func showPackageContents(_ url: URL) {
        guard FileItem(url: url).canShowPackageContents else { return }
        navigate(to: url)
    }

    func open(_ urls: Set<URL>) {
        for url in urls {
            let item = FileItem(url: url)
            if item.isDirectory && (!item.isPackage || (isRecents && RecentItems.shared.items.contains { $0.path == url.path && $0.directory })) {
                navigate(to: url)
                return
            } else {
                if NSWorkspace.shared.open(url) { RecentItems.shared.record(url, directory: false) }
                else if isRecents {
                    errorMessage = L10n.tr("Could not open “\(url.lastPathComponent)”. It may have moved or its disk may be disconnected.")
                }
            }
        }
    }

    func toggleHidden() {
        showHidden.toggle()
        load()
    }

    func load() {
        cancelExpansions()
        sizeTask?.cancel()
        expansionErrors.removeAll()
        reload(keepSelection: false)
    }

    /// Let the current read publish, then take one fresh snapshot for any events that arrived during it.
    func refreshVisibleDirectory() {
        guard isVisible else { return }
        if loading { needsDirectoryRefresh = true }
        else { reloadKeepingSelection() }
    }

    /// Re-reads the folder (and the tag view) after a change made in the app, keeping the selection.
    func reloadKeepingSelection() {
        reload(keepSelection: true)
        if tagFilter != nil { startTagQuery() }
        if searchActive { restartSearch() }
    }

    // MARK: Tags

    func urlsTagged(_ name: String) -> [URL] {
        func matches(_ rows: [FileItem]) -> [URL] {
            rows.compactMap { row in row.tags.contains { $0.caseInsensitiveCompare(name) == .orderedSame } ? row.url : nil }
        }
        return matches(items) + matches(searchResults) + matches(tagResults) + children.values.flatMap(matches)
    }

    /// Also handles volumes without a Spotlight index when their folders are browsed.
    private func observeTags(_ rows: [FileItem]) {
        let store = TagStore.shared
        store.remember(rows.flatMap(\.tags))
        guard !store.deleted.isEmpty else { return }
        var urls: [URL] = [], names = Set<String>()
        for row in rows {
            let matches = row.tags.filter(store.isDeleted)
            if !matches.isEmpty {
                urls.append(row.url)
                names.formUnion(matches.map { $0.folding(options: .caseInsensitive, locale: nil) })
            }
        }
        guard !urls.isEmpty else { return }
        Task { [weak self] in
            let result = await store.clean(names, urls: urls)
            AppModel.updateCleanedTags(result)
            if let error = result.failed.first { self?.errorMessage = error }
        }
    }

    /// Shows new tags on files without re-reading the folder.
    func applyTagChanges(_ map: [URL: [String]]) {
        for i in items.indices { if let t = map[items[i].url] { items[i].tags = t } }
        for key in Array(children.keys) {
            guard var list = children[key] else { continue }
            for i in list.indices { if let t = map[list[i].url] { list[i].tags = t } }
            children[key] = list
        }
        for i in searchResults.indices { if let t = map[searchResults[i].url] { searchResults[i].tags = t } }
        if tagFilter != nil {
            for i in tagResults.indices { if let t = map[tagResults[i].url] { tagResults[i].tags = t } }
        }
        if let f = tagFilter, savedSearchID == nil {
            let store = TagStore.shared
            tagResults.removeAll { item in map[item.url] != nil && !item.tags.contains { store.matches($0, f) } }
        }
    }

    private func switchQueryTree(entering: Bool) {
        cancelExpansions()
        loadTask?.cancel()
        loadGeneration = UUID()
        loading = false
        expansionErrors.removeAll()
        errorMessage = nil
        if entering {
            if tagFilter == nil { directoryTree = (expanded, children) }
            expanded = []
            children = [:]
        } else if let tree = directoryTree {
            expanded = tree.open
            children = tree.children
            directoryTree = nil
        }
    }

    func showSaved(_ search: SavedSearch) {
        switchQueryTree(entering: true)
        savedSearchID = search.id
        tagFilter = search.name
        tagResults = []
        selection.removeAll()
        filter = ""
        criteria = SearchCriteria()
        startTagQuery()
    }

    func showTag(_ name: String) {
        if currentURL == Self.allTagsURL, tagFilter != name {
            backStack.append(location)
            forwardStack.removeAll()
        }
        beginTag(name)
    }

    private func beginTag(_ name: String) {
        switchQueryTree(entering: true)
        savedSearchID = nil
        let onNetwork = currentURL.isFileURL && (try? currentURL.resourceValues(forKeys: [.volumeIsLocalKey]))?.volumeIsLocal == false
        tagScanRoot = onNetwork ? currentURL : nil
        tagFilter = name
        tagResults = []
        selection.removeAll()
        filter = ""
        criteria = SearchCriteria()
        startTagQuery()
    }

    func clearTag() {
        guard tagFilter != nil else { return }
        switchQueryTree(entering: false)
        tagTask?.cancel()
        tagFilter = nil
        savedSearchID = nil
        tagResults = []
        tagSearching = false
    }

    /// Folder to scan by hand when the tag view was opened on a network disk (Spotlight does not index those).
    @ObservationIgnored private var tagScanRoot: URL?

    private func startTagQuery() {
        tagTask?.cancel()
        guard let name = tagFilter else { return }
        tagSearching = true
        let saved = savedSearchID.flatMap { SavedSearchStore.shared.item($0) }
        let query = saved.map { $0.makeQuery() }
        let folder = saved?.folder ?? ""
        let scanRoot = saved == nil ? tagScanRoot : nil
        tagTask = Task { [weak self] in
            var urls: [URL]
            if let query { urls = await SpotlightSearch.run(query, onlyIn: folder) } else { urls = await TagQuery.run(name) }
            guard let self, !Task.isCancelled, self.tagFilter == name else { return }
            self.showTagResults(urls, finished: scanRoot == nil)
            guard let scanRoot else { return }
            let extra = await TagQuery.scan(name, root: scanRoot)
            guard !Task.isCancelled, self.tagFilter == name else { return }
            let known = Set(urls)
            urls += extra.filter { !known.contains($0) }
            self.showTagResults(urls, finished: true)
        }
    }

    nonisolated private static func withParentFolder(_ item: FileItem) -> FileItem {
        var row = item
        row.folder = (item.url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath
        return row
    }

    func showTagResults(_ urls: [URL], finished: Bool) {
        var seen = Set<URL>()
        tagResults = urls.compactMap { url in
            // Spotlight emits paths without a directory hint. Match the URL identity
            // returned by directory enumeration, including its trailing slash.
            let canonical = URL(fileURLWithPath: url.path)
            guard seen.insert(canonical.standardizedFileURL).inserted else { return nil }
            return Self.withParentFolder(FileItem(url: canonical))
        }
        observeTags(tagResults)
        if finished { tagSearching = false }
    }

    private func reload(keepSelection: Bool) {
        startWatching()
        needsDirectoryRefresh = false
        cancelExpandAll()
        loadTask?.cancel()
        let generation = UUID()
        loadGeneration = generation
        if isAllTags {
            loading = false
            errorMessage = nil
            trashAccessDenied = false
            items = []
            children = [:]
            selection.removeAll()
            return
        }
        let root = currentURL
        let hidden = showHidden
        let base = root.path == "/" ? "/" : root.path + "/"
        let isQuery = tagFilter != nil
        let combined = combinedTrash
        let recent = isRecents ? RecentItems.shared.items : nil
        let openFolders = expanded.filter { recent != nil || isQuery || (combined ? TrashLocation.contains($0) : $0.path.hasPrefix(base)) }
        if !keepSelection {
            selection.removeAll()
            if !isQuery { items = [] }
            children = [:]
        }
        loading = true
        errorMessage = nil
        trashAccessDenied = false
        loadTask = Task { [weak self] in
            let worker = Task.detached(priority: .userInitiated) {
                let listing = combined ? try TrashLocation.read(roots: TrashLocation.mountedRoots(), hidden: hidden) : nil
                let items: [FileItem]?
                if let recent {
                    items = try recent.compactMap { entry in
                        try Task.checkCancellation()
                        let url = entry.url
                        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
                        return Self.withParentFolder(FileItem(url: url))
                    }
                } else {
                    items = isQuery ? nil : try listing?.items ?? Self.readDirectory(root, hidden: hidden, explicitRoot: true)
                }
                var descendants: [URL: [FileItem]] = [:]
                for url in openFolders {
                    try Task.checkCancellation()
                    if let list = try? Self.readDirectory(url, hidden: hidden) { descendants[url] = list }
                }
                return (items, descendants, listing)
            }
            let result = await withTaskCancellationHandler { await worker.result } onCancel: { worker.cancel() }
            guard let self, !Task.isCancelled, self.loadGeneration == generation, self.currentURL == root else { return }
            self.loading = false
            defer { if self.needsDirectoryRefresh { self.refreshVisibleDirectory() } }
            switch result {
            case .success(let (items, descendants, listing)):
                if let listing {
                    self.syncTrashWatches(listing.roots)
                    self.trashAccessDenied = listing.denied
                    if !listing.issues.isEmpty { self.errorMessage = listing.issues.joined(separator: "\n") }
                }
                if let items { self.items = items }
                if recent == nil, !isQuery, self.isVisible && self.lastRecordedDirectory != root {
                    RecentItems.shared.record(root, directory: true)
                    self.lastRecordedDirectory = root
                }
                // Preserve expansions completed while the root was being refreshed.
                let completedMeanwhile = self.children.filter { !openFolders.contains($0.key) && self.expanded.contains($0.key) }
                self.observeTags(descendants.values.flatMap { $0 })
                self.children = descendants.filter { self.expanded.contains($0.key) }
                    .merging(completedMeanwhile) { _, newer in newer }
                for url in Array(self.expanded) where (isQuery || url.path.hasPrefix(base)) && self.children[url] == nil && !self.loadingFolders.contains(url) {
                    self.expand(url)
                }
                guard let items else { self.revision += 1; return }
                self.observeTags(items)
                let pending = self.pendingSelection.flatMap { $0.first?.deletingLastPathComponent().path == root.path ? $0 : nil }
                if pending != nil || (!self.selection.isEmpty && !isQuery && !self.searchActive) {
                    let wanted = pending ?? self.selection
                    var found = Set(items.lazy.map(\.url).filter(wanted.contains))
                    for list in self.children.values where found.count < wanted.count {
                        found.formUnion(list.lazy.map(\.url).filter(wanted.contains))
                    }
                    self.selection = found
                    if pending != nil { self.pendingSelection = nil }
                }
                self.revision += 1
                if recent == nil { self.startFolderSizes() }
            case .failure(let error):
                self.items = []
                self.children = [:]
                self.errorMessage = error.localizedDescription
                self.trashAccessDenied = TrashLocation.contains(root)
                    && ((error as? CocoaError)?.code == .fileReadNoPermission
                        || (error as NSError).domain == NSPOSIXErrorDomain
                        && [Int(EACCES), Int(EPERM)].contains((error as NSError).code))
            }
        }
        if !keepSelection && searchActive { restartSearch() }
    }

    // MARK: Search in subfolders

    func stopSearch() {
        searchTask?.cancel()
        searching = false
    }

    func restartSearch() {
        searchTask?.cancel()
        searchResults = []
        foldersScanned = 0
        searchTruncated = false
        guard searchActive else { searching = false; return }
        searching = true
        let root = currentURL.standardizedFileURL
        let query = filter, criteria = criteria
        let hidden = showHidden
        searchTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            let stream = AsyncStream<SearchBatch> { cont in
                let worker = Task.detached(priority: .userInitiated) {
                    let roots = TrashLocation.isCombined(root) ? TrashLocation.mountedRoots().filter { $0.resolvingSymlinksInPath().path == $0.path } : [root]
                    Self.scan(roots: roots, query: query, criteria: criteria, hidden: hidden, into: cont)
                    cont.finish()
                }
                cont.onTermination = { _ in worker.cancel() }
            }
            for await batch in stream {
                guard let self, !Task.isCancelled else { return }
                let base = FileOperationSafety.RelativeRoot(root)
                let matches = batch.urls.map { url in
                    var item = FileItem(url: url)
                    item.folder = base.relative(url.deletingLastPathComponent()) ?? url.deletingLastPathComponent().path
                    return item
                }
                self.observeTags(matches)
                self.searchResults.append(contentsOf: matches)
                self.foldersScanned = batch.folders
                self.searchTruncated = batch.truncated
            }
            guard !Task.isCancelled else { return }
            self?.searching = false
        }
    }

    nonisolated private static func scan(roots: [URL], query: String, criteria: SearchCriteria, hidden: Bool, into cont: AsyncStream<SearchBatch>.Continuation) {
        var options: FileManager.DirectoryEnumerationOptions = [.skipsPackageDescendants]
        if !hidden { options.insert(.skipsHiddenFiles) }
        let now = Date()
        var batch: [URL] = []
        var folders = 0
        var found = 0
        var last = Date()
        traversal: for root in roots {
            guard let en = FileManager.default.enumerator(
                at: root, includingPropertiesForKeys: [.isDirectoryKey, .isPackageKey, .fileSizeKey, .contentModificationDateKey], options: options) else { continue }
            while let url = en.nextObject() as? URL {
                if Task.isCancelled { return }
                let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey, .fileSizeKey, .contentModificationDateKey])
                let directory = values?.isDirectory == true && values?.isPackage != true
                if directory { folders += 1 }
                if criteria.matches(url: url, directory: directory, size: values?.fileSize.map(Int64.init),
                                    modified: values?.contentModificationDate, name: query, now: now) {
                    batch.append(url)
                    found += 1
                    if found >= 5000 { break traversal }
                }
                if Date().timeIntervalSince(last) > 0.15 {
                    cont.yield(SearchBatch(urls: batch, folders: folders))
                    batch = []
                    last = Date()
                }
            }
        }
        cont.yield(SearchBatch(urls: batch, folders: folders, truncated: found >= 5000))
    }

    // MARK: Watching the folder for changes made outside the app

    @ObservationIgnored private var watchID: UUID?
    @ObservationIgnored private var watchedURL: URL?

    @ObservationIgnored private var extraTrashWatches: [URL: UUID] = [:]

    private func syncTrashWatches(_ roots: [URL]) {
        guard isVisible && combinedTrash else { return }
        let external = Set(roots.filter { !TrashLocation.isCombined($0) })
        for old in extraTrashWatches.keys.filter({ !external.contains($0) }) {
            if let id = extraTrashWatches.removeValue(forKey: old) { DirectoryMonitor.shared.remove(id) }
        }
        for root in external where extraTrashWatches[root] == nil {
            // The user's trash may not exist until the first deletion on this disk.
            let volume = root.deletingLastPathComponent().deletingLastPathComponent()
            let path = root.path, prefix = path + "/"
            extraTrashWatches[root] = DirectoryMonitor.shared.observe(volume) { [weak self] paths in
                guard let self, self.combinedTrash, paths.isEmpty || paths.contains(where: {
                    $0 == path || $0.hasPrefix(prefix) || $0 == root.deletingLastPathComponent().path
                }) else { return }
                self.refreshVisibleDirectory()
            }
        }
    }

    private func stopWatching() {
        extraTrashWatches.values.forEach { DirectoryMonitor.shared.remove($0) }
        extraTrashWatches.removeAll()
        if let watchID { DirectoryMonitor.shared.remove(watchID) }
        watchID = nil
        watchedURL = nil
    }

    private func startWatching() {
        let root = currentURL
        guard root.isFileURL else { stopWatching(); return }
        guard isVisible, root != watchedURL else { return }
        stopWatching()
        watchedURL = root
        watchID = DirectoryMonitor.shared.observe(root) { [weak self] paths in
            guard let self, self.isVisible, self.currentURL == root else { return }
            // Ignore unrelated changes deep inside collapsed folders (especially Home/Library).
            let visible = Set(([self.currentURL] + Array(self.expanded)).map { $0.resolvingSymlinksInPath().path })
            guard self.searchActive || paths.isEmpty || UserDefaults.standard.bool(forKey: "calculateFolderSizes") || paths.contains(where: {
                let entry = $0 as NSString
                if visible.contains($0) || visible.contains(entry.deletingLastPathComponent) { return true }
                // macOS may report /private/var for a pane opened via /var. Resolve
                // the parent, not a just-renamed entry or a link to a different folder.
                let parent = URL(fileURLWithPath: entry.deletingLastPathComponent).resolvingSymlinksInPath()
                return visible.contains(parent.path) || visible.contains(parent.appendingPathComponent(entry.lastPathComponent).path)
            }) else { return }
            self.refreshVisibleDirectory()
        }
    }

    struct ApplicationSizeRequest: Equatable, Sendable {
        let urls: Set<URL>
        let revision: Int
    }

    @ObservationIgnored private var applicationSizes = [URL: Int64]() { didSet { invalidateRows() } }

    private func withApplicationSize(_ item: FileItem) -> FileItem {
        guard let size = applicationSizes[item.url], item.isApplicationBundle else { return item }
        var row = item
        row.size = size
        row.sizeCalculated = true
        return row
    }

    var applicationSizeRequest: ApplicationSizeRequest? {
        let roots = tagFilter != nil ? tagResults : searchActive ? searchResults : items
        var urls = Set(roots.lazy.filter(\.isApplicationBundle).map(\.url))
        if treeActive {
            for folder in expanded {
                if let list = children[folder] { urls.formUnion(list.lazy.filter(\.isApplicationBundle).map(\.url)) }
            }
        }
        return urls.isEmpty ? nil : .init(urls: urls, revision: revision)
    }

    /// Bound to the lifetime of the list, so navigating away also cancels a slow volume scan.
    func loadApplicationSizes(_ request: ApplicationSizeRequest?) async {
        guard let request else {
            if !applicationSizes.isEmpty { applicationSizes = [:] }
            return
        }
        let worker = Task.detached(priority: .utility) { [weak self] in
            var indexed = [URL: Int64](), missing = [URL]()
            for url in request.urls {
                guard !Task.isCancelled else { return }
                if let size = ApplicationBundleSize.indexed(url) { indexed[url] = size }
                else { missing.append(url) }
            }
            await self?.setApplicationSizes(indexed)
            for url in missing {
                guard !Task.isCancelled else { return }
                if let size = ApplicationBundleSize.measure(url) {
                    await self?.setMeasuredApplicationSize(size, at: url)
                }
            }
        }
        await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
    }

    private func setApplicationSizes(_ sizes: [URL: Int64]) {
        if !Task.isCancelled && sizes != applicationSizes { applicationSizes = sizes }
    }

    private func setMeasuredApplicationSize(_ size: Int64, at url: URL) {
        if !Task.isCancelled { applicationSizes[url] = size }
    }

    @ObservationIgnored private var sizeTask: Task<Void, Never>?

    /// Calculates the total size of every folder in the background when "Calculate all folder sizes" is on.
    private func startFolderSizes() {
        sizeTask?.cancel()
        guard isVisible, UserDefaults.standard.bool(forKey: "calculateFolderSizes") else { return }
        let folders = items.filter { $0.isDirectory && !$0.isApplicationBundle }.map(\.url)
        guard !folders.isEmpty else { return }
        let dir = currentURL
        sizeTask = Task { [weak self] in
            for url in folders {
                if Task.isCancelled { return }
                let worker = Task.detached(priority: .utility) { FileTools.size(of: url) }
                let size = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
                if Task.isCancelled { return }
                guard let self, self.currentURL == dir,
                      let i = self.items.firstIndex(where: { $0.url == url }) else { continue }
                self.items[i].size = size
                self.items[i].sizeCalculated = true
            }
        }
    }
}

nonisolated struct SearchBatch: Sendable {
    var urls: [URL]
    var folders: Int
    var truncated = false
}
