import SwiftUI
import AppKit

extension Regression {
    static func sidebarToolbarTests(_ root: URL) async throws {
        UserDefaults.standard.set("Favorites,Devices,Cloud,Shared,Searches,Tags", forKey: "sidebarOrder")
        UserDefaults.standard.set("Devices,Cloud,Shared,Searches,Tags", forKey: "sidebarCollapsed")
        let folder = try folder(root, "Sidebar toolbar")
        let trash = try self.folder(folder, "Trash fixture")
        let item = try file(trash, "Recovered document.txt")
        let app = AppModel()
        defer { app.stop() }
        app.groups.forEach { $0.current.navigate(to: folder) }
        app.toolbarModel.entries = ["backfwd", "goTo", "hidden", "info", "trash", "view", "search"].map { ToolbarEntry(kind: $0) }
        app.toolbarModel.showLabels = false
        let toolbar = app.toolbarModel.entries
        let favorites = app.favorites.urls
        let home = FileManager.default.homeDirectoryForCurrentUser
        let specialFolders = [
            "Applications": "square.grid.2x2", "Desktop": "menubar.dock.rectangle",
            "Documents": "doc", "Downloads": "arrow.down.circle", "Library": "books.vertical",
            "Movies": "film", "Music": "music.note", "Pictures": "photo", "Public": "person.2"
        ]
        for (name, symbol) in specialFolders.sorted(by: { $0.key < $1.key }) {
            let url = home.appending(path: name)
            let place = app.favorites.place(for: url)
            try check(place.icon == symbol && place.url == url && NSImage(systemSymbolName: symbol, accessibilityDescription: nil) != nil,
                      "\(name) favorite uses an available dedicated native symbol without changing its destination")
            let ordinary = folder.appending(path: name)
            try check(app.favorites.place(for: ordinary).icon == "folder",
                      "ordinary folders named \(name) retain the regular folder symbol")
        }
        try check(app.favorites.place(for: URL(fileURLWithPath: "/Applications")).icon == "square.grid.2x2"
                  && app.favorites.place(for: home.appending(path: "Pictures/../Music")).icon == "music.note"
                  && app.favorites.urls == favorites,
                  "special icons recognize system Applications and normalized paths without rewriting favorites")
        app.activeIndex = 1
        let left = app.groups[0].current, right = app.groups[1].current
        let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 1200, height: 700),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: HStack(spacing: 0) {
            SidebarView(app: app, trashURL: trash).frame(width: 210)
            VStack(spacing: 0) {
                CustomToolbar(app: app)
                FileListView(pane: right, app: app, isActive: true)
            }
        }.background(Color(nsColor: .windowBackgroundColor)))
        window.contentView = host
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil); window.contentView = nil; window.close() }
        func helpViews(_ view: NSView) -> [ToolbarHelpView] {
            (view as? ToolbarHelpView).map { [$0] } ?? view.subviews.flatMap(helpViews)
        }
        func help(_ prefix: String) -> ToolbarHelpView? {
            helpViews(host).first { $0.toolTip?.hasPrefix(prefix) == true }
        }
        func click(_ view: NSView) {
            guard let window = view.window else { return }
            let point = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                window.sendEvent(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)!)
            }
        }
        try await Task.sleep(for: .milliseconds(500))
        try check(help("Get Info — Select") != nil && help("Move to Trash — Select") != nil,
                  "disabled icon-only toolbar actions expose native tooltips with selection guidance")
        try check(["List View", "Icon View"].allSatisfy { help($0) != nil } && help("Column View") == nil,
                  "toolbar offers only list and icon view controls with native hover descriptions")
        try check(helpViews(host).allSatisfy { $0.hitTest(.zero) == nil },
                  "native tooltip views never intercept toolbar or sidebar clicks")
        guard let row = help("Open Trash from") else { throw FileOperationSafety.failure("Missing sidebar Trash button") }
        click(row)
        try await until("sidebar Trash opens") { right.currentURL == trash && !right.loading }
        try check(right.items.map(\.url) == [item] && left.currentURL == folder,
                  "sidebar Trash mouse click lists its contents in only the active pane")
        try check(app.favorites.urls == favorites && app.toolbarModel.entries == toolbar && !app.toolbarModel.showLabels,
                  "adding Trash and hover help preserves favorites and icon-only toolbar IDs and order")
        right.selection = [item]
        try await Task.sleep(for: .milliseconds(120))
        try check(help("Get Info")?.toolTip == "Get Info" && help("Move to Trash")?.toolTip == "Move to Trash",
                  "hover explanations update when a selection enables actions")
        guard let back = help("Back") else { throw FileOperationSafety.failure("Missing Back button") }
        click(back)
        try await until("Trash back navigation") { right.currentURL == folder }
        try check(right.currentURL == folder && left.currentURL == folder,
                  "leaving Trash through Back restores the previous folder")
        guard let hidden = help("Show Hidden Files") else { throw FileOperationSafety.failure("Missing hidden-files button") }
        click(hidden)
        try await until("dynamic hidden tooltip") { help("Hide Hidden Files") != nil }
        try check(right.showHidden, "a tooltip-bearing toggle remains clickable and describes its next action")
        guard let icons = help("Icon View") else { throw FileOperationSafety.failure("Missing Icon View") }
        click(icons)
        try await until("tooltip view switch") { right.viewMode == 1 }
        try check(right.viewMode == 1, "view-mode hover help does not block switching views")
        guard let list = help("List View") else { throw FileOperationSafety.failure("Missing List View") }
        click(list)
        try await until("return to list view") { right.viewMode == 0 }
        try check(right.treeActive && left.viewMode == 0, "returning to list restores folder expansion in only the active pane")
        try check(TrashLocation.isRoot(TrashLocation.home)
                  && TrashLocation.contains(TrashLocation.home.appending(path: "Nested/file.txt"))
                  && !TrashLocation.contains(TrashLocation.home.deletingLastPathComponent().appending(path: ".Trash-other")),
                  "Trash detection respects folder boundaries and descendants")
        let external = URL(fileURLWithPath: "/Volumes/Fixture/.Trashes/\(getuid())")
        try check(TrashLocation.isRoot(external) && !TrashLocation.isRoot(URL(fileURLWithPath: "/Volumes/Fixture/.Trashes/\(getuid() + 1)")),
                  "external-disk Trash detection is limited to the current user")
        let titled = PaneModel(url: TrashLocation.home)
        defer { titled.stop() }
        try check(titled.title == "Trash", "Trash tabs use a readable title instead of a hidden-folder name")

        let revisited = try self.folder(folder, "revisit")
        RecentItems.shared.record(revisited, directory: true)
        guard let recents = help("Show files and folders recently opened") else { throw FileOperationSafety.failure("Missing Recents button") }
        click(recents)
        try await until("sidebar opens Recents in the pane") { right.isRecents && !right.loading && right.items.contains { $0.url == revisited } }
        try check(!NSApp.windows.contains { $0.isVisible && String(describing: type(of: $0)).contains("Popover") }
                  && left.currentURL == folder && right.title == "Recents", "Recents uses the active pane without opening a popover")
        RecentItems.shared.record(item, directory: false)
        try await until("visible Recents responds to a file open") { right.sortedItems.first?.url == item }
        try check(right.sortedItems.first?.folder.isEmpty == false && right.sortedItems.contains { $0.url == revisited },
                  "files and folders share one table in visit order with real parent paths")
        try check(PaneSnapshot(right).makePane().isRecents && !FileCreation.canCreate(in: right.currentURL),
                  "Recents restores as a virtual location and cannot receive background file creation")
        right.open([revisited])
        try await until("recent folder opens in active pane") { right.currentURL == revisited && !right.loading }
        try check(left.currentURL == folder, "opening a recent folder affects only the active pane")
        right.goBack()
        try await until("return to Recents") { right.isRecents && !right.loading }
        right.goBack()
        try check(right.currentURL == folder, "Back through Recents returns to the original directory")
        right.goForward()
        try await until("forward to Recents") { right.isRecents && !right.loading }
        RecentItems.shared.clear()
        try await until("cleared Recents pane empties") { right.sortedItems.isEmpty && !right.loading }
        try check(fm.fileExists(atPath: revisited.path) && fm.fileExists(atPath: item.path), "clearing the pane preserves real items")
        right.goBack()

        let domain = "Filetile.TagLibraryTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        defaults.set(["项目 alpha": 2], forKey: "tags.colors.v1")
        let store = TagStore(defaults: defaults)
        store.add("  项目 Alpha  ")
        store.add("项目 ALPHA")
        store.add("Red")
        store.add("  ")
        store.remember(["项目 Alpha", "合同"])
        try check(store.custom == ["项目 Alpha", "合同"] && TagStore.validName("a\nb") == nil,
                  "named tags accept Chinese, trim whitespace and reject duplicate or invalid names")
        try check(TagRGB(store.color(for: "项目 ALPHA")!)?.hex == "#34C759", "migrate existing named tag colours from palette indexes")
        store.setColor(TagRGB(hex: "12ABEF"), for: "Red")
        try check(store.sidebar.first { $0.name == "项目 Alpha" }?.color == TagStore.swatch(2)
                  && store.color(for: "Red") == TagStore.swatch(6), "custom colours do not redefine standard labels")
        let badgeView = TagBadgesView(names: ["Red", "项目 Alpha", "合同"], scale: 1, store: store)
        try check(badgeView.badges.map(\.isDot) == [true, false, false]
                  && badgeView.badges[1].tint == TagStore.swatch(2) && badgeView.badges[2].tint == nil,
                  "coloured and neutral custom tags retain their names alongside standard dots")
        // A prior release hid this tag. Upgrading must not turn that choice into a file edit.
        defaults.set(["合同"], forKey: "tags.custom")
        defaults.set(["项目 Alpha"], forKey: "tags.removed")
        let taggedFile = try file(folder, "tagged fixture.txt")
        try check(FinderTags.read(taggedFile).isEmpty, "creating a catalog entry does not tag files")
        let applied = FinderTags.apply(.add(aliases: ["项目 Alpha"], name: "项目 Alpha"), to: [taggedFile])
        try check(applied.failed.isEmpty && FinderTags.read(taggedFile).contains("项目 Alpha"),
                  "custom tag assignments are readable as native Finder metadata")
        let restored = TagStore(defaults: defaults)
        restored.remember(["项目 alpha"])
        try check(restored.sidebar.count == 8 && restored.catalog(matching: "alpha").map(\.name) == ["项目 Alpha"],
                  "hidden tags survive relaunch and remain searchable without reappearing in the sidebar")
        try check(restored.catalog(matching: "alpha").first?.color == TagStore.swatch(2),
                  "colour persists for hidden tags across relaunch")
        let teal = TagRGB(hex: "  #1a9f85  ")
        restored.setColor(teal, for: "项目 ALPHA")
        let reopened = TagStore(defaults: defaults)
        try check(teal?.hex == "#1A9F85" && reopened.catalog(matching: "alpha").first?.color.flatMap(TagRGB.init) == teal
                  && TagRGB(hex: "#000000")?.value == 0 && TagRGB(hex: "FFFFFF")?.value == 0xffffff
                  && ["+", "#1a9", "0x1234", "#zzzzzz", "#12345678"].allSatisfy { TagRGB(hex: $0) == nil },
                  "arbitrary sRGB colours round-trip across launches, validate input and support black and white")
        restored.setColor(nil, for: "项目 alpha")
        try check(TagStore(defaults: defaults).color(for: "项目 Alpha") == nil && FinderTags.read(taggedFile).contains("项目 Alpha"),
                  "clearing a colour leaves the file tag in place")
        restored.add("项目 alpha")
        try check(restored.sidebar.count == 9 && restored.all.count == 9, "a hidden tag can be pinned again without duplication")
        let deleteName = "Filetile-delete-" + UUID().uuidString
        let taggedFolder = try self.folder(folder, "tag deletion fixture")
        let untouched = try file(folder, "other tag only.txt")
        restored.add(deleteName)
        restored.setColor(teal, for: deleteName)
        for url in [taggedFile, taggedFolder, untouched] {
            _ = FinderTags.apply(.add(aliases: ["Keep"], name: "Keep"), to: [url])
        }
        let marked = FinderTags.apply(.add(aliases: [deleteName], name: deleteName), to: [taggedFile, taggedFolder])
        restored.recordAssignments(marked)
        let known = restored.beginDeletion(deleteName.uppercased()) ?? []
        try check(Set(known.map(\.path)) == Set([taggedFile.path, taggedFolder.path]) &&
                  restored.existingName(deleteName) == nil && restored.catalog(matching: deleteName).isEmpty &&
                  restored.color(for: deleteName) == nil && restored.beginDeletion("Red") == nil,
                  "confirming deletion retires only the custom name and includes explicitly tagged non-indexed items")
        let failures = await restored.indexedCleanup(deleteName, known: known + [untouched])
        let afterDelete = TagStore(defaults: defaults)
        afterDelete.remember([deleteName.uppercased()])
        try check(failures.isEmpty && afterDelete.existingName(deleteName) == nil &&
                  FinderTags.read(taggedFile).sorted() == ["Keep", "项目 Alpha"].sorted() &&
                  FinderTags.read(taggedFolder) == ["Keep"] && FinderTags.read(untouched) == ["Keep"],
                  "deleting a tag updates real folder and file metadata without touching unrelated tags or items")
        _ = FinderTags.write(["Keep", deleteName], to: taggedFolder)
        let retry = await afterDelete.clean(afterDelete.deleted, urls: [taggedFolder])
        try check(retry.failed.isEmpty && FinderTags.read(taggedFolder) == ["Keep"],
                  "a previously unavailable item's deleted tag is cleaned after relaunch")
        afterDelete.add(deleteName)
        _ = FinderTags.write([deleteName], to: taggedFolder)
        _ = await afterDelete.clean([deleteName.lowercased()], urls: [taggedFolder])
        try check(afterDelete.existingName(deleteName) == deleteName && FinderTags.read(taggedFolder) == [deleteName],
                  "explicit recreation ends deferred cleanup for the name")
        UserDefaults.standard.set("Tags,Favorites,Devices,Cloud,Shared,Searches", forKey: "sidebarOrder")
        UserDefaults.standard.set("Devices,Cloud,Shared,Searches", forKey: "sidebarCollapsed")
        try await until("sidebar exposes catalog and creation actions") { help("All Tags") != nil && help("New Tag…") != nil }
        click(help("All Tags")!)
        try await until("open tag catalog") { right.isAllTags }
        try check(right.title == "All Tags" && !right.loading && right.items.isEmpty && right.selection.isEmpty
                  && !FileCreation.canCreate(in: right.currentURL) && left.currentURL == folder,
                  "All Tags is a virtual location in the active pane only")
        right.showTag("项目 Alpha")
        let snapshot = PaneSnapshot(right).makePane()
        defer { snapshot.stop() }
        try check(snapshot.tagFilter == "项目 Alpha" && snapshot.currentURL == PaneModel.allTagsURL,
                  "a tag opened from the catalog survives workspace restoration")
        right.goBack()
        try check(right.isAllTags && PaneSnapshot(right).makePane().isAllTags, "Back and session restore preserve the catalog")
        right.goForward()
        try check(right.tagFilter == "项目 Alpha", "Forward restores tag results")
        right.goBack()
        right.goBack()
        try check(right.currentURL == folder && right.tagFilter == nil, "Back leaves the catalog for the original folder")

        // Render the real sidebar with the new symbols using only the test app's preferences.
        app.favorites.insert(specialFolders.keys.sorted().map { home.appending(path: $0) }, before: nil)
        try await Task.sleep(for: .milliseconds(150))
        host.layoutSubtreeIfNeeded()
        if let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().appending(path: "sidebar-trash-toolbar.png"))
        }
    }
}
