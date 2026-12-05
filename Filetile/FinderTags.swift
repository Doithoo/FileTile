import SwiftUI
import AppKit
import Observation

/// A tag shown in the sidebar and in the Tags menu. Named tags may also have a user-selected display colour.
struct TagInfo: Identifiable, Hashable {
    let name: String
    let color: NSColor?
    var id: String { name }
}

/// An opaque sRGB colour. Store six hex digits independently of the system appearance.
struct TagRGB: Equatable {
    let value: Int

    init?(hex: String) {
        var digits = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if digits.hasPrefix("#") { digits.removeFirst() }
        guard digits.utf8.count == 6, digits.utf8.allSatisfy({
            (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
        }), let value = Int(digits, radix: 16) else { return nil }
        self.value = value
    }

    init?(_ color: NSColor) {
        guard let rgb = color.usingColorSpace(.sRGB) else { return nil }
        func byte(_ c: CGFloat) -> Int { Int((min(1, max(0, c)) * 255).rounded()) }
        value = (byte(rgb.redComponent) << 16) | (byte(rgb.greenComponent) << 8) | byte(rgb.blueComponent)
    }

    var hex: String { String(format: "#%06X", value) }
    var color: NSColor {
        NSColor(srgbRed: CGFloat(value >> 16) / 255, green: CGFloat(value >> 8 & 255) / 255,
                blue: CGFloat(value & 255) / 255, alpha: 1)
    }
}

/// Standard Finder tags and the named tags Filetile knows about (created here or seen on files in opened folders).
@Observable
final class TagStore {
    static let shared = TagStore()

    /// Finder label numbers in menu order: Red, Orange, Yellow, Green, Blue, Purple, Gray.
    static let order = [6, 7, 5, 2, 4, 3, 1]
    private static let english = ["", "Gray", "Green", "Purple", "Blue", "Yellow", "Red", "Orange"]
    private static let colors: [NSColor] = [
        .clear, rgb(0x8e8e93), rgb(0x34c759), rgb(0xaf52de), rgb(0x0683ff), rgb(0xffcc00), rgb(0xff3b30), rgb(0xf97316),
    ]

    private static func rgb(_ hex: Int) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255,
                blue: CGFloat(hex & 0xff) / 255, alpha: 1)
    }

    static func swatch(_ index: Int) -> NSColor? {
        order.contains(index) ? colors[index] : nil
    }

    static func colorTitle(_ index: Int) -> String {
        index == 0 ? L10n.tr("No Color") : L10n.key(english[index])
    }

    private(set) var colorRevision = 0
    private var customColors: [String: String]
    private let labels: [String]
    let standard: [TagInfo]
    private(set) var custom: [String]
    // Old versions let users hide a tag without changing any files.
    private var removed: Set<String>
    private(set) var deleted: Set<String>
    private var assignedPaths: [String: [String]]
    private var cleaning: [String: Int] = [:]
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let labels = NSWorkspace.shared.fileLabels
        self.labels = labels
        standard = Self.order.map { n in
            TagInfo(name: n < labels.count ? labels[n] : Self.english[n], color: Self.colors[n])
        }
        if let stored = defaults.dictionary(forKey: "tags.colors.v2") {
            customColors = stored.compactMapValues { ($0 as? String).flatMap(TagRGB.init(hex:))?.hex }
        } else {
            let legacy = defaults.dictionary(forKey: "tags.colors.v1") as? [String: Int] ?? [:]
            let migrated = legacy.compactMapValues { Self.swatch($0).flatMap(TagRGB.init)?.hex }
            customColors = migrated
            if !legacy.isEmpty { defaults.set(migrated, forKey: "tags.colors.v2") }
        }
        deleted = Set(defaults.stringArray(forKey: "tags.deleted.v1") ?? [])
        assignedPaths = defaults.dictionary(forKey: "tags.assignments.v1") as? [String: [String]] ?? [:]
        custom = defaults.stringArray(forKey: "tags.custom") ?? []
        removed = Set(defaults.stringArray(forKey: "tags.removed") ?? [])
    }

    private(set) var indexedNames: [String] = []

    var sidebar: [TagInfo] { standard + custom.map { TagInfo(name: $0, color: color(for: $0)) } }
    var all: [TagInfo] {
        var result = sidebar
        var seen = Set(result.flatMap { aliases(of: $0.name) }.map { $0.folding(options: .caseInsensitive, locale: nil) })
        for name in (Array(removed) + indexedNames).sorted(by: { $0.localizedStandardCompare($1) == .orderedAscending }) {
            if !isDeleted(name), seen.insert(name.folding(options: .caseInsensitive, locale: nil)).inserted {
                result.append(TagInfo(name: name, color: color(for: name)))
            }
        }
        return result
    }

    /// Spotlight supplies distinct tag values without reading each result's file metadata.
    /// Leaving the catalog cancels the query; an unavailable index never blocks local tags.
    func refreshIndexedNames() async {
        let key = "kMDItemUserTags"
        let query = NSMetadataQuery()
        query.searchScopes = [NSMetadataQueryLocalComputerScope]
        query.predicate = NSPredicate(format: "%K LIKE %@", key, "*")
        query.valueListAttributes = [key]
        let completions = NotificationCenter.default.notifications(named: .NSMetadataQueryDidFinishGathering)
            .compactMap { ($0.object as? NSMetadataQuery).map(ObjectIdentifier.init) }
        guard !Task.isCancelled, query.start() else { return }
        defer { query.stop() }
        for await source in completions where source == ObjectIdentifier(query) {
            guard !Task.isCancelled else { return }
            indexedNames = (query.valueLists[key] ?? []).flatMap { tuple -> [String] in
                if let name = tuple.value as? String { return [name] }
                return tuple.value as? [String] ?? []
            }.filter { !$0.isEmpty }
            return
        }
    }

    func catalog(matching query: String) -> [TagInfo] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? all : all.filter { $0.name.localizedCaseInsensitiveContains(text) }
    }

    func existingName(_ name: String) -> String? {
        if let n = label(for: name), let i = Self.order.firstIndex(of: n) { return standard[i].name }
        guard !isDeleted(name) else { return nil }
        return (custom.first { $0.caseInsensitiveCompare(name) == .orderedSame }
                ?? removed.first { $0.caseInsensitiveCompare(name) == .orderedSame }
                ?? indexedNames.first { $0.caseInsensitiveCompare(name) == .orderedSame })
    }

    static func validName(_ input: String) -> String? {
        let name = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        return name
    }

    /// Label number 1...7 of a standard tag name (localized or English), nil for any other name.
    private func label(for name: String) -> Int? {
        for n in 1...7 {
            if name.caseInsensitiveCompare(Self.english[n]) == .orderedSame { return n }
            if n < labels.count, name.caseInsensitiveCompare(labels[n]) == .orderedSame { return n }
        }
        return nil
    }

    private func colorKey(_ name: String) -> String { name.folding(options: .caseInsensitive, locale: nil) }

    func color(for name: String) -> NSColor? {
        if let n = label(for: name) { return Self.swatch(n) }
        return customColors[colorKey(name)].flatMap(TagRGB.init(hex:))?.color
    }

    /// Changing a display preference never modifies Finder metadata on disk.
    func setColor(_ rgb: TagRGB?, for name: String) {
        guard let name = Self.validName(name), !isStandard(name),
              customColors[colorKey(name)] != rgb?.hex else { return }
        customColors[colorKey(name)] = rgb?.hex
        defaults.set(customColors, forKey: "tags.colors.v2")
        colorRevision += 1
    }
    func isStandard(_ name: String) -> Bool { label(for: name) != nil }

    /// Names a tag can have on disk: the localized name and the English one for standard tags.
    func aliases(of name: String) -> [String] {
        guard let n = label(for: name) else { return [name] }
        var out = [name]
        for c in [Self.english[n], n < labels.count ? labels[n] : ""] where !c.isEmpty && !out.contains(c) { out.append(c) }
        return out
    }

    /// True when a tag found on a file is the tag called `name`.
    func matches(_ fileTag: String, _ name: String) -> Bool {
        aliases(of: name).contains { $0.caseInsensitiveCompare(fileTag) == .orderedSame }
    }

    /// Adds named tags seen on files, except those the user removed from the sidebar.
    func remember(_ names: [String]) {
        var added = false
        var seen = Set<String>()
        for n in names where seen.insert(n).inserted && !n.isEmpty && !isStandard(n)
            && !custom.contains(where: { $0.caseInsensitiveCompare(n) == .orderedSame })
            && !isDeleted(n) && !removed.contains(where: { $0.caseInsensitiveCompare(n) == .orderedSame }) {
            custom.append(n)
            added = true
        }
        if added { save() }
    }

    func add(_ name: String) {
        guard let cleaned = Self.validName(name), !isStandard(cleaned), !isCleaning(cleaned) else { return }
        let key = colorKey(cleaned)
        if deleted.remove(key) != nil {
            assignedPaths[key] = nil
            defaults.set(assignedPaths, forKey: "tags.assignments.v1")
            defaults.set(Array(deleted), forKey: "tags.deleted.v1")
        }
        let canonical = existingName(cleaned) ?? cleaned
        removed.remove(canonical)
        if !custom.contains(canonical) { custom.append(canonical) }
        save()
    }

    func isDeleted(_ name: String) -> Bool { deleted.contains(colorKey(name)) }
    func isCleaning(_ name: String) -> Bool { cleaning[colorKey(name), default: 0] > 0 }

    // Remember explicit assignments even on disks without a Spotlight index.
    func recordAssignments(_ result: TagResult) {
        var added: [String: Set<String>] = [:], removed: [String: Set<String>] = [:]
        for (url, after) in result.after {
            let before = result.before[url] ?? []
            guard before != after, VaultLibrary.shared.owner(of: url) == nil else { continue }
            let old = Set(before.map(colorKey)), new = Set(after.map(colorKey))
            for key in new.subtracting(old) where !isStandard(key) && !isDeleted(key) {
                added[key, default: []].insert(url.path)
            }
            for key in old.subtracting(new) where !isStandard(key) {
                removed[key, default: []].insert(url.path)
            }
        }
        let keys = Set(added.keys).union(removed.keys)
        guard !keys.isEmpty else { return }
        for key in keys {
            var paths = Set(assignedPaths[key] ?? [])
            paths.subtract(removed[key] ?? [])
            paths.formUnion(added[key] ?? [])
            assignedPaths[key] = paths.isEmpty ? nil : Array(paths)
        }
        defaults.set(assignedPaths, forKey: "tags.assignments.v1")
    }

    /// Only a confirmed deletion creates a tombstone. Never migrate old hide actions into deletions.
    func beginDeletion(_ name: String) -> [URL]? {
        guard !isStandard(name), !isDeleted(name), existingName(name) != nil else { return nil }
        let key = colorKey(name)
        deleted.insert(key)
        custom.removeAll { matches($0, name) }
        removed = removed.filter { !matches($0, name) }
        indexedNames.removeAll { matches($0, name) }
        setColor(nil, for: name)
        defaults.set(Array(deleted), forKey: "tags.deleted.v1")
        save()
        let paths = assignedPaths[key] ?? []
        return paths.map { URL(fileURLWithPath: $0) }
    }

    /// Recheck the live metadata before writing: the index and pane snapshots may be stale.
    func clean(_ names: Set<String>, urls: [URL]) async -> TagResult {
        let active = names.intersection(deleted)
        guard !active.isEmpty, !urls.isEmpty else { return TagResult(before: [:], after: [:], failed: []) }
        for key in active { cleaning[key, default: 0] += 1 }
        defer { for key in active { cleaning[key, default: 1] -= 1 } }
        let result = await Task.detached(priority: .utility) {
            let change = TagChange.remove(aliases: Array(active))
            var batch = TagResult(before: [:], after: [:], failed: [])
            for url in urls {
                // Read immediately before the write, not before scanning the entire volume.
                let item = FinderTags.apply(change, to: [url])
                batch.after[url] = item.after[url]
                batch.failed += item.failed
            }
            return batch
        }.value
        for key in active {
            guard let old = assignedPaths[key] else { continue }
            let cleaned = Set(result.after.compactMap { url, tags in tags.contains { matches($0, key) } ? nil : url.path })
            let left = old.filter { !cleaned.contains($0) }
            if left != old {
                assignedPaths[key] = left.isEmpty ? nil : left
                defaults.set(assignedPaths, forKey: "tags.assignments.v1")
            }
        }
        return result
    }

    @ObservationIgnored private var mountObserver: NSObjectProtocol?
    func startDeletionRetries() {
        guard mountObserver == nil else { return }
        mountObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didMountNotification, object: nil, queue: .main) { [weak self] note in
            let volume = note.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL
            Task { @MainActor in if let volume { await self?.retryDeletions(in: volume) } }
        }
        Task { await retryDeletions(in: nil) }
    }

    private func retryDeletions(in volume: URL?) async {
        for key in deleted {
            let paths = (assignedPaths[key] ?? []).filter { path in volume.map { path.hasPrefix($0.path + "/") || path == $0.path } ?? true }
            _ = await indexedCleanup(key, known: paths.map { URL(fileURLWithPath: $0) }, in: volume)
        }
    }

    func indexedCleanup(_ name: String, known: [URL], in volume: URL? = nil) async -> [String] {
        let key = colorKey(name)
        guard isDeleted(name) else { return [] }
        cleaning[key, default: 0] += 1
        defer { cleaning[key, default: 1] -= 1 }
        var urls = known
        var errors: [String] = []
        do { urls += try await SpotlightSearch.allTagged(name, in: volume) }
        catch { errors.append(L10n.tr("Spotlight could not finish searching for tagged items.")) }
        var seen = Set<String>()
        let unique = urls.filter { seen.insert($0.path).inserted }
        let result = await clean([key], urls: unique)
        AppModel.updateCleanedTags(result)
        return errors + result.failed
    }

    private func save() {
        defaults.set(custom, forKey: "tags.custom")
        defaults.set(Array(removed), forKey: "tags.removed")
    }
}

enum FinderTags {
    nonisolated static func read(_ url: URL) -> [String] {
        // A fresh URL: the one from the file list carries cached (old) tag values.
        (try? URL(fileURLWithPath: url.path).resourceValues(forKeys: [.tagNamesKey]))?.tagNames ?? []
    }

    /// Returns an error text, or nil when the tags were written.
    nonisolated static func write(_ tags: [String], to url: URL) -> String? {
        do {
            // NSURL works on every macOS version; the Swift setter for tagNames needs macOS 26.
            try (URL(fileURLWithPath: url.path) as NSURL).setResourceValue(tags as NSArray, forKey: .tagNamesKey)
            return nil
        } catch {
            return "\(url.lastPathComponent): \(error.localizedDescription)"
        }
    }

    /// Menu title with a coloured circle in front (filled for standard tags, hollow for named tags).
    /// Drawn as text because menu item images are not shown reliably.
    static func menuTitle(_ name: String, color: NSColor?) -> NSAttributedString {
        let font = NSFont.menuFont(ofSize: 0)
        let out = NSMutableAttributedString(
            string: color == nil ? "○" : "●",
            attributes: [.foregroundColor: color ?? NSColor.secondaryLabelColor, .font: font])
        out.append(NSAttributedString(string: "  " + name, attributes: [.font: font]))
        return out
    }
}

/// Finds every file with a tag through Spotlight.
enum TagQuery {
    static func run(_ name: String) async -> [URL] {
        let clauses = TagStore.shared.aliases(of: name).map { "kMDItemUserTags == \"\(SavedSearch.escape($0))\"c" }
        return await SpotlightSearch.run(clauses.joined(separator: " || "), onlyIn: "")
    }
}

extension TagQuery {
    /// Looks through a folder (and everything in it) for files with the tag. Slow, used where Spotlight has no index.
    static func scan(_ name: String, root: URL) async -> [URL] {
        let names = TagStore.shared.aliases(of: name)
        let task = Task.detached(priority: .utility) { scanFolder(names, root) }
        return await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

    nonisolated private static func scanFolder(_ names: [String], _ root: URL) -> [URL] {
        guard let en = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: [.tagNamesKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        var out: [URL] = []
        var visited = 0
        while let url = en.nextObject() as? URL {
            if Task.isCancelled { break }
            visited += 1
            if visited > 100_000 { break }
            let tags = (try? url.resourceValues(forKeys: [.tagNamesKey]))?.tagNames ?? []
            if tags.contains(where: { t in names.contains { $0.caseInsensitiveCompare(t) == .orderedSame } }) {
                out.append(url)
                if out.count >= 3000 { break }
            }
        }
        return out
    }
}

/// Finder's built-in labels stay compact dots; a named tag always keeps its text.
final class TagBadgesView: NSView {
    struct Badge {
        let name: String
        let tint: NSColor?
        let isDot: Bool
    }

    let badges: [Badge]
    private let scale: CGFloat

    init(names: [String], scale: CGFloat, store: TagStore = .shared) {
        self.scale = scale
        badges = names.map { Badge(name: $0, tint: store.color(for: $0), isDot: store.isStandard($0)) }
        super.init(frame: .zero)
        let names = names.joined(separator: ", ")
        toolTip = names
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(names)
    }

    required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        let font = NSFont.systemFont(ofSize: 11 * scale, weight: .medium)
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        style.alignment = .center
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.labelColor, .paragraphStyle: style]
        let height = min(bounds.height, ceil(font.ascender - font.descender) + 3 * scale)
        let gap = 3 * scale, padding = 6 * scale
        var x = bounds.minX

        func pill(_ text: NSString, width: CGFloat, tint: NSColor?) {
            let rect = NSRect(x: x, y: bounds.midY - height / 2, width: width, height: height)
            let background = NSColor.controlBackgroundColor.blended(withFraction: tint == nil ? 0.14 : 0.42,
                                                                    of: tint ?? .secondaryLabelColor)
            (background ?? .controlBackgroundColor).setFill()
            NSBezierPath(roundedRect: rect, xRadius: height / 2, yRadius: height / 2).fill()
            let textHeight = text.size(withAttributes: attrs).height
            text.draw(in: NSRect(x: x + padding, y: bounds.midY - textHeight / 2,
                                 width: max(0, width - 2 * padding), height: textHeight), withAttributes: attrs)
        }

        for (index, badge) in badges.enumerated() {
            let text = badge.name as NSString
            let desired = badge.isDot ? 9 * scale : ceil(text.size(withAttributes: attrs).width) + 2 * padding
            let remaining = badges.count - index - 1
            let counter = "+\(remaining)" as NSString
            let reserved = remaining == 0 ? 0 : ceil(counter.size(withAttributes: attrs).width) + 2 * padding + gap
            let available = bounds.maxX - x
            let width = min(desired, available - reserved)
            if width < min(desired, 22 * scale) {
                let count = "+\(remaining + 1)" as NSString
                pill(count, width: min(available, ceil(count.size(withAttributes: attrs).width) + 2 * padding), tint: nil)
                break
            }
            if badge.isDot {
                (badge.tint ?? .secondaryLabelColor).setFill()
                NSBezierPath(ovalIn: NSRect(x: x, y: bounds.midY - width / 2, width: width, height: width)).fill()
            } else {
                pill(text, width: width, tint: badge.tint)
            }
            x += width + gap
        }
    }
}

// MARK: - Changing tags

/// What to do with the tags of the selected files.
nonisolated enum TagChange: Sendable {
    /// Add the tag, or remove it when every file already has it.
    case toggle(aliases: [String], name: String)
    case add(aliases: [String], name: String)
    case remove(aliases: [String])
    case removeAll
}

nonisolated struct TagResult: Sendable {
    var before: [URL: [String]]
    var after: [URL: [String]]
    var failed: [String]
}

extension FinderTags {
    // Serialize metadata edits from concurrent windows and deferred disk cleanup.
    private nonisolated static let editLock = NSLock()
    nonisolated private static func has(_ tag: String, _ aliases: [String]) -> Bool {
        aliases.contains { $0.caseInsensitiveCompare(tag) == .orderedSame }
    }

    /// Reads and writes the tags. Runs in the background: on cloud drives (Google Drive) this can take a while.
    nonisolated static func apply(_ change: TagChange, to urls: [URL]) -> TagResult {
        editLock.lock()
        defer { editLock.unlock() }
        var before: [URL: [String]] = [:]
        var failed: [String] = []
        for u in urls {
            do { before[u] = try URL(fileURLWithPath: u.path).resourceValues(forKeys: [.tagNamesKey]).tagNames ?? [] }
            catch { failed.append("\(u.lastPathComponent): \(error.localizedDescription)") }
        }
        var removing = false
        if case .toggle(let aliases, _) = change {
            removing = urls.allSatisfy { u in (before[u] ?? []).contains { has($0, aliases) } }
        }
        var after = before
        for u in urls where before[u] != nil {
            let old = before[u] ?? []
            let new: [String]
            switch change {
            case .remove(let aliases):
                new = old.filter { !has($0, aliases) }
            case .removeAll:
                new = []
            case .toggle(let aliases, let name):
                let kept = old.filter { !has($0, aliases) }
                new = removing ? kept : kept + [name]
            case .add(let aliases, let name):
                new = old.contains { has($0, aliases) } ? old : old + [name]
            }
            guard new != old else { continue }
            if let error = write(new, to: u) { failed.append(error) } else { after[u] = new }
        }
        return TagResult(before: before, after: after, failed: failed)
    }
}

extension AppModel {
    /// Adds the tag to every selected file, or removes it when all of them already have it.
    func toggleTag(_ name: String, on urls: Set<URL>) {
        guard !TagStore.shared.isDeleted(name) else { return }
        applyTags(.toggle(aliases: TagStore.shared.aliases(of: name), name: name), to: urls)
    }

    func removeAllTags(_ urls: Set<URL>) {
        applyTags(.removeAll, to: urls)
    }

    func newTag(for urls: Set<URL>) {
        newTagTargets = urls
    }

    func applyNamedTag(_ name: String, to urls: Set<URL>) {
        guard !TagStore.shared.isDeleted(name) else { return }
        applyTags(.add(aliases: TagStore.shared.aliases(of: name), name: name), to: urls)
    }

    func reloadPanesKeepingSelection() {
        for g in groups { g.current.reloadKeepingSelection() }
    }

    private func applyTags(_ change: TagChange, to urls: Set<URL>) {
        let list = Array(urls)
        Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) { FinderTags.apply(change, to: list) }.value
            guard let self else { return }
            TagStore.shared.recordAssignments(result)
            TagStore.shared.remember(result.after.values.flatMap { $0 })
            if result.before != result.after {
                let restore: ([URL: [String]]) -> String? = { map in
                    var errors: [String] = []
                    for (u, t) in map { if let e = FinderTags.write(t.filter { !TagStore.shared.isDeleted($0) }, to: u) { errors.append(e) } }
                    return errors.first
                }
                let before = result.before
                let after = result.after
                self.pushUndo(L10n.tr("Tags"), paths: list, undo: { restore(before) }, redo: { [weak self] in
                    let error = restore(after)
                    self?.reloadPanesKeepingSelection()
                    return error
                })
            }
            // Update the lists in place instead of re-reading the folders (slow on cloud drives).
            for g in self.groups { for tab in g.tabs { tab.applyTagChanges(result.after) } }
            // A file operation can finish just after another window confirmed deletion.
            let retired = Set(result.after.values.joined().filter(TagStore.shared.isDeleted)
                .map { $0.folding(options: .caseInsensitive, locale: nil) })
            if !retired.isEmpty {
                let cleaned = await TagStore.shared.clean(retired, urls: list)
                Self.updateCleanedTags(cleaned)
                if let error = cleaned.failed.first { self.alert = error }
            }
            if !result.failed.isEmpty { self.alert = result.failed.prefix(3).joined(separator: "\n") }
        }
    }
}
