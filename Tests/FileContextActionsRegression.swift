import AppKit
import SwiftUI

extension Regression {
    /// Optional visual smoke test: capture only the test process's actual popup, not the desktop.
    static func snapshotFileMenu(_ menu: NSMenu, from view: NSView, destination: URL) {
        guard let window = view.window else { return }
        let timer = Timer(timeInterval: 0.7, repeats: false) { _ in
            MainActor.assumeIsolated {
                defer { menu.cancelTracking() }
                let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
                guard let popup = windows.first(where: {
                    ($0[kCGWindowOwnerPID as String] as? Int32) == getpid()
                        && ($0[kCGWindowLayer as String] as? Int ?? 0) >= Int(CGWindowLevelForKey(.popUpMenuWindow))
                }), let id = popup[kCGWindowNumber as String] as? Int else { return }
                let capture = Process()
                capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                capture.arguments = ["-x", "-o", "-l", String(id), destination.path]
                if (try? capture.run()) != nil { capture.waitUntilExit() }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        let event = NSEvent.mouseEvent(with: .rightMouseDown, location: NSPoint(x: 110, y: 330),
                                       modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                       context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        NSMenu.popUpContextMenu(menu, with: event, for: view)
        timer.invalidate()
    }

    static func fileContextActionsTests(_ root: URL) async throws {
        try imageConversionTests(root)
        try await cropResizeTests(root)
        let scratch = try folder(root, "Context Actions")
        let source = try folder(scratch, "Source"), destination = try folder(scratch, "Destination")
        let original = try file(source, "中文 笔记.txt", "keep me")
        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }
        let clipboard = FileClipboard(pasteboard: pb)
        let app = AppModel()
        let left = PaneModel(url: source), right = PaneModel(url: destination)
        app.groups[0].tabs = [left]; app.groups[1].tabs = [right]
        defer { app.stop() }
        try await until("clipboard panes ready") { !left.loading && !right.loading }

        let originalSubfolders = right.searchSubfolders
        let marker = try file(source, "never-paste-from-results.txt")
        clipboard.write([marker], cut: true)
        right.searchSubfolders = true
        right.filter = "never-paste"
        try check(right.creationDirectory == nil, "a recursive search has no implicit file destination")
        clipboard.paste(in: right, app: app)
        app.newFolder(in: right)
        app.newFile(.empty, in: right)
        app.createProject(name: "Should not exist", folders: [])
        let writes = try fm.contentsOfDirectory(atPath: destination.path)
        try check(writes.isEmpty && FileTools.exists(marker) && clipboard.isCut && !app.transfers.hasActive,
                  "pasting or creating from recursive results cannot write into the underlying folder")
        right.searchSubfolders = false
        try check(right.creationDirectory == destination, "filtering the current directory retains an unambiguous destination")
        right.clearSearch()
        right.searchSubfolders = originalSubfolders
        right.showTag("Test destination")
        try check(right.displayedDirectory == nil, "tag results cannot use the previously visited directory for writes")
        right.clearTag()
        for url in [PaneModel.recentsURL, PaneModel.allTagsURL, TrashLocation.home] {
            try check(PaneModel(url: url).creationDirectory == nil, "no create or paste destination in \(url.lastPathComponent)")
        }
        let resultsPane = PaneModel(url: PaneModel.recentsURL)
        let resultsMenu = FileMenuImages.hosted { FileItemMenu(item: FileItem(url: marker), pane: resultsPane, app: app, clipboard: clipboard) }
        try check(resultsMenu.item(withTitle: FileMenuCommand.paste.title)?.isEnabled == false,
                  "icon results do not offer Paste into a clicked file's real parent")
        try check(!app.canUndoFileOperation, "file undo is unavailable without history")

        clipboard.write([original], cut: true)
        try check(contents(original) == "keep me" && clipboard.isCut, "Cut records intent without modifying the source")
        pb.clearContents(); pb.setString("plain text", forType: .string)
        try check(!clipboard.isCut && !clipboard.canPaste, "external text replaces stale cut intent and disables file paste")
        clipboard.write([original], cut: true)
        pb.clearContents(); pb.writeObjects([original as NSURL])
        try check(!clipboard.isCut && clipboard.canPaste, "external file copy is never interpreted as an old cut")
        clipboard.paste(into: destination, app: app)
        try await until("clipboard copy") { !app.transfers.hasActive }
        try check(contents(original) == "keep me" && contents(destination.appendingPathComponent(original.lastPathComponent)) == "keep me",
                  "file URL paste copies contents and preserves the original")
        try check(clipboard.canPaste && !clipboard.isCut && app.undoTitle?.hasPrefix("Undo Copy") == true, "copy paste stays reusable and enters undo history")

        let moveTarget = try folder(scratch, "Move Target")
        clipboard.write([original], cut: true)
        clipboard.paste(into: source, app: app)
        try check(!app.transfers.hasActive && clipboard.isCut && FileTools.exists(original), "same-folder cut paste is a harmless no-op")
        clipboard.paste(into: moveTarget, app: app)
        let activeCount = app.transfers.jobs.count
        clipboard.paste(into: destination, app: app)
        try check(app.transfers.jobs.count == activeCount && !clipboard.canPaste, "a pending cut cannot be pasted twice")
        try await until("clipboard move") { !app.transfers.hasActive }
        let moved = moveTarget.appendingPathComponent(original.lastPathComponent)
        try check(!FileTools.exists(original) && contents(moved) == "keep me" && !clipboard.canPaste,
                  "successful cut paste moves the item and consumes the cut clipboard")
        app.undo()
        try await until("clipboard move undo") { !app.historyBusy }
        try check(contents(original) == "keep me" && !FileTools.exists(moved), "cut paste can be undone without losing contents")

        clipboard.write([original], cut: true)
        clipboard.paste(into: destination, app: app)
        try await until("cut paste conflict") { app.transfers.pending != nil }
        try check(!app.canUndoFileOperation, "file undo is unavailable while a transfer is waiting for a conflict decision")
        app.transfers.cancel(app.transfers.jobs.first { !$0.isFinished }!)
        try await until("cancelled cut paste") { !app.transfers.hasActive }
        try check(clipboard.canPaste && clipboard.isCut && contents(original) == "keep me", "cancelled cut paste retains files and retryable cut intent")

        let second = try file(source, "other.txt", "second")
        clipboard.write([original, second], cut: true)
        clipboard.paste(into: destination, app: app)
        try await until("partial cut conflict") { app.transfers.pending != nil }
        app.transfers.answer(.skip, applyToAll: true)
        try await until("partial cut completion") { !app.transfers.hasActive }
        try check(clipboard.urls == [original] && clipboard.isCut && !FileTools.exists(second),
                  "partial cut paste leaves only skipped source files on the clipboard")

        clipboard.paste(into: destination, app: app)
        try await until("replacement clipboard conflict") { app.transfers.pending != nil }
        clipboard.write([destination.appendingPathComponent("other.txt")])
        app.transfers.answer(.skip, applyToAll: true)
        try await until("replacement clipboard completion") { !app.transfers.hasActive }
        try check(!clipboard.isCut && clipboard.urls == [destination.appendingPathComponent("other.txt")],
                  "finishing an old paste never overwrites a newer clipboard")

        let parent = try folder(source, "Parent"), child = try file(parent, "child.txt")
        clipboard.write([parent, child])
        try check(clipboard.urls == [parent], "copying a tree selection includes each subtree only once")
        clipboard.write([parent], cut: true)
        clipboard.paste(into: parent, app: app)
        try await until("invalid cut destination") { !app.transfers.hasActive }
        try check(clipboard.isCut && FileTools.exists(child) && app.alert != nil, "recursive cut paste reports failure and retains the original")
        app.alert = nil

        for kind in NewFileKind.allCases {
            let created = try FileCreation.create(kind, in: destination)
            try check(try Data(contentsOf: created) == kind.contents, "new \(kind.rawValue) document has appropriate initial contents")
        }
        let existing = destination.appendingPathComponent("untitled.txt")
        try Data("existing text".utf8).write(to: existing)
        let unique = try FileCreation.create(.text, in: destination)
        try check(unique.lastPathComponent == "untitled 2.txt" && contents(existing) == "existing text", "new documents use a unique name without overwriting existing files")
        let json = destination.appendingPathComponent("untitled.json")
        try check((try JSONSerialization.jsonObject(with: Data(contentsOf: json))) is [String: Any], "new JSON is valid rather than a misleading empty file")
        let alias = try folder(scratch, "Symlink Names")
        let broken = alias.appendingPathComponent("untitled.txt")
        try fm.createSymbolicLink(at: broken, withDestinationURL: alias.appendingPathComponent("missing.txt"))
        let besideLink = try FileCreation.create(.text, in: alias)
        try check(besideLink.lastPathComponent == "untitled 2.txt" && !FileTools.exists(alias.appendingPathComponent("missing.txt")),
                  "new files do not overwrite or follow an existing broken symlink")

        app.activeIndex = 0
        app.newFile(.markdown, in: right)
        let created = app.renameTarget!
        try check(created.deletingLastPathComponent() == destination && app.activeIndex == 1 && app.undoTitle == "Undo New File",
                  "new document targets the clicked pane and offers renaming plus undo")
        app.renameTarget = nil
        let step = app.undoSteps.last!
        let undoError = await step.undo()
        try check(undoError == nil && !FileTools.exists(created), "new document undo removes the created file")
        let redoError = await step.redo()
        try check(redoError == nil && FileTools.exists(created), "new document redo restores the same file")

        let package = try folder(destination, "Example.app")
        let packageContents = try folder(package, "Contents")
        let info = try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": "com.filetile.fixture", "CFBundlePackageType": "APPL"], format: .xml, options: 0)
        try info.write(to: packageContents.appendingPathComponent("Info.plist"))
        right.reloadKeepingSelection()
        try await until("package fixture appears") { !right.loading && right.items.contains { $0.url == package } }

        let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 700, height: 420), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: PaneContainer(app: app, index: 1))
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil); window.contentView = nil; window.close() }
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        try await until("context menu table") { !right.loading && descendants(host).contains { $0 is QLTableView } }
        let table = descendants(host).compactMap { $0 as? QLTableView }.first!
        let coordinator = table.qlSource!
        let menu = NSMenu()
        app.activeIndex = 0
        coordinator.populateContextMenu(menu, row: -1)
        try check(app.activeIndex == 1 && ["New Folder", "New File", "Paste", "Select All", "Refresh"].allSatisfy { menu.item(withTitle: $0) != nil },
                  "blank-area context menu activates its pane and includes basic actions")
        guard let staleUndo = menu.item(withTitle: "Undo New File") else { throw FileOperationSafety.failure("Missing background Undo") }
        let textItem = menu.item(withTitle: "New File")!.submenu!.item(withTitle: NewFileKind.text.title)!
        NSApp.sendAction(textItem.action!, to: textItem.target, from: textItem)
        let newest = app.renameTarget!
        try check(app.renameTarget?.deletingLastPathComponent() == destination, "native New File submenu creates in the right-clicked pane")
        app.renameTarget = nil
        try await until("new document table refresh") { !right.loading && table.numberOfRows > 0 }
        coordinator.populateContextMenu(menu, row: 0)
        try check(["Cut", "Copy", "Paste", "Rename…"].allSatisfy { menu.item(withTitle: $0) != nil }, "file context menu exposes Cut Copy Paste alongside Rename")
        try check(menu.item(withTitle: "Expand Folder") == nil && menu.item(withTitle: "Collapse Folder") == nil, "context menu keeps redundant expansion actions removed")

        let regressionTag = "Filetile-menu-" + UUID().uuidString
        TagStore.shared.add(regressionTag)
        func hasTagChoices(_ expected: Bool) -> Bool {
            let list = NSMenu()
            coordinator.populateContextMenu(list, row: 0)
            let icons = FileMenuImages.hosted { FileItemMenu(item: FileItem(url: newest), pane: right, app: app) }
            return [list, icons].allSatisfy { menu in
                guard let tags = menu.item(withTitle: FileMenuCommand.tags.title)?.submenu else { print("Missing Tags:", menu.items.map(\.title)); return false }
                tags.update()
                let decorated = FinderTags.menuTitle(regressionTag, color: nil).string
                let found = tags.items.contains { $0.title == regressionTag || $0.attributedTitle?.string == decorated }
                let valid = tags.item(withTitle: FileMenuCommand.newTag.title) != nil && found == expected
                if !valid { print("Tag menu:", tags.items.map(\.title)) }
                return valid
            }
        }
        try check(hasTagChoices(true), "both file menus offer a newly created custom tag")
        app.deleteTag(regressionTag)
        try check(hasTagChoices(false), "both file menus drop the deleted custom tag on the next open")
        try await until("tag deletion completes") { app.backgroundWrites == 0 }

        func presentation(_ menu: NSMenu, _ command: FileMenuCommand, key: String, modifiers: NSEvent.ModifierFlags = []) -> Bool {
            guard let item = menu.item(withTitle: command.title), item.image != nil, item.keyEquivalent == key else { return false }
            return key.isEmpty || item.keyEquivalentModifierMask == modifiers
        }
        let iconMenu = FileMenuImages.hosted { FileItemMenu(item: FileItem(url: newest), pane: right, app: app) }
        for (context, rendered) in [("list", menu), ("icon", iconMenu as NSMenu)] {
            if #available(macOS 27, *) {
                try check(rendered.items.filter { $0.image != nil }.allSatisfy { ($0.value(forKey: "preferredImageVisibility") as? NSNumber)?.intValue == 1 },
                          "\(context) requests visible symbols instead of system-automatic hiding")
            }
            try check(presentation(rendered, .copyPath, key: "c", modifiers: [.command, .option])
                      && presentation(rendered, .moveTo, key: "m", modifiers: [.command, .control])
                      && presentation(rendered, .open, key: "o", modifiers: .command),
                      "\(context) exposes real shortcuts for path copy, move and open")
            if let directory = ProcessInfo.processInfo.environment["FILETILE_CAPTURE_FILE_MENUS"] {
                snapshotFileMenu(rendered, from: table, destination: URL(fileURLWithPath: directory).appending(path: context + ".png"))
            }
            try check(presentation(rendered, .copy, key: "c", modifiers: .command)
                      && presentation(rendered, .info, key: "i", modifiers: .command),
                      "\(context) menu exposes native images and Command shortcuts")
            try check(presentation(rendered, .preview, key: " ")
                      && presentation(rendered, .rename, key: String(KeyEquivalent.f2.character)),
                      "\(context) preview and rename carry unmodified Space and F2")
            try check(presentation(rendered, .openWith, key: "") && rendered.item(withTitle: FileMenuCommand.openWith.title)?.submenu != nil,
                      "\(context) Open With keeps its submenu and has no invented shortcut")
        }
        try check(menu.items.filter { !$0.isSeparatorItem }.allSatisfy { $0.image != nil }, "every native file action including dynamic Undo has a symbol")
        NSApp.sendAction(staleUndo.action!, to: staleUndo.target, from: staleUndo)
        try check(!app.historyBusy && FileTools.exists(newest), "a stale menu never undoes a newer step even when both titles match")
        guard let rowUndo = menu.item(withTitle: "Undo New File"), rowUndo.isEnabled else {
            throw FileOperationSafety.failure("Missing enabled file-row Undo")
        }
        let field = NSTextField(string: "Keep my typing")
        host.addSubview(field)
        window.makeFirstResponder(field)
        try check(window.firstResponder is NSTextView, "text editing has focus before invoking file Undo")
        NSApp.sendAction(rowUndo.action!, to: rowUndo.target, from: rowUndo)
        try await until("context menu undo removes the new file") { !app.historyBusy && !right.loading && !FileTools.exists(newest) }
        try check(field.stringValue == "Keep my typing" && FileTools.exists(created) && app.redoTitle == "Redo New File",
                  "file menu undoes exactly its displayed file operation, leaving focused text and earlier files intact")
        window.makeFirstResponder(table); field.removeFromSuperview()
        app.redo()
        try await until("redo after context undo") { !app.historyBusy && !right.loading && FileTools.exists(newest) }
        coordinator.populateContextMenu(menu, row: -1)
        guard let backgroundUndo = menu.item(withTitle: "Undo New File"), backgroundUndo.isEnabled else {
            throw FileOperationSafety.failure("Missing enabled blank-area Undo")
        }
        NSApp.sendAction(backgroundUndo.action!, to: backgroundUndo.target, from: backgroundUndo)
        try await until("blank-area undo works with no selection") { !app.historyBusy && !right.loading && !FileTools.exists(newest) }

        guard let regularRow = coordinator.items.firstIndex(where: { $0.url == existing }) else {
            throw FileOperationSafety.failure("Missing regular file row")
        }
        coordinator.populateContextMenu(menu, row: regularRow)
        try check(menu.item(withTitle: "Show Package Contents") == nil, "ordinary file context menus do not offer package browsing")
        guard let moveItem = menu.item(withTitle: "Move to…") else { throw FileOperationSafety.failure("Missing Move to menu item") }
        var chooserVerified = false
        var ticks = 0
        let timer = Timer(timeInterval: 0.1, repeats: true) { timer in
            MainActor.assumeIsolated {
                ticks += 1
                if let panel = NSApp.modalWindow as? NSOpenPanel {
                    chooserVerified = panel.prompt == "Move" && panel.canChooseDirectories && !panel.canChooseFiles
                        && !panel.allowsMultipleSelection && !panel.treatsFilePackagesAsDirectories
                        && panel.directoryURL.map { FileOperationSafety.sameItem($0, destination) } == true
                        && app.activeIndex == 1
                    panel.cancel(nil)
                    timer.invalidate()
                } else if ticks > 50 {
                    NSApp.abortModal()
                    timer.invalidate()
                }
            }
        }
        RunLoop.main.add(timer, forMode: .modalPanel)
        app.activeIndex = 0
        NSApp.sendAction(moveItem.action!, to: moveItem.target, from: moveItem)
        timer.invalidate()
        try check(chooserVerified && contents(existing) == "existing text" && !app.transfers.hasActive,
                  "native Move to opens the clicked pane's folder chooser and cancellation leaves files untouched")

        guard let packageRow = coordinator.items.firstIndex(where: { $0.url == package }) else {
            throw FileOperationSafety.failure("Missing package row")
        }
        table.selectRowIndexes(IndexSet([regularRow, packageRow]), byExtendingSelection: false)
        coordinator.populateContextMenu(menu, row: packageRow)
        try check(menu.item(withTitle: "Show Package Contents") == nil, "mixed multiselection does not ambiguously open one package")
        table.selectRowIndexes(IndexSet(integer: packageRow), byExtendingSelection: false)
        coordinator.populateContextMenu(menu, row: packageRow)
        guard let show = menu.item(withTitle: "Show Package Contents") else { throw FileOperationSafety.failure("Missing Show Package Contents") }
        app.activeIndex = 0
        NSApp.sendAction(show.action!, to: show.target, from: show)
        try await until("show package contents") { right.currentURL == package && !right.loading }
        try check(right.items.contains { $0.url == packageContents } && left.currentURL == source && app.activeIndex == 1,
                  "Show Package Contents browses the bundle inside only the clicked pane")
        right.goBack()
        try await until("return from package") { right.currentURL == destination && !right.loading }
        try check(right.currentURL == destination && !FileItem(url: package).expandable,
                  "package browsing supports Back while packages remain atomic in ordinary lists")
        let imageA = try conversionFixture(in: destination, name: "one.png")
        let imageB = try conversionFixture(in: destination, name: "two.png")
        right.reloadKeepingSelection()
        try await until("image rows loaded") { coordinator.items.contains { $0.url == imageB } && !right.loading }
        let imageRows = IndexSet(coordinator.items.indices.filter { [imageA, imageB].contains(coordinator.items[$0].url) })
        table.selectRowIndexes(imageRows, byExtendingSelection: false)
        coordinator.populateContextMenu(menu, row: imageRows.first!)
        guard let compression = menu.item(withTitle: ArchiveMenuAction.compress.title)?.submenu,
              let sevenZip = compression.item(withTitle: "7z") else { throw FileOperationSafety.failure("Missing compression submenu") }
        try check(compression.items.map(\.title) == ArchiveOutputFormat.allCases.map(\.rawValue),
                  "native list menu exposes all archive formats in order")
        NSApp.sendAction(sevenZip.action!, to: sevenZip.target, from: sevenZip)
        let archiveJob = app.transfers.jobs.last!
        try await until("format submenu archives the selected rows") { archiveJob.isFinished }
        let archive = destination.appending(path: "Archive.7z")
        try check(try Data(contentsOf: archive).starts(with: [0x37, 0x7a, 0xbc, 0xaf, 0x27, 0x1c]),
                  "choosing 7z from the menu creates a real 7z archive")
        try check(menu.item(withTitle: "Crop and Resize…") == nil, "multi-image selection has no single-image editor")
        guard let formats = menu.item(withTitle: "Convert To")?.submenu, let gif = formats.item(withTitle: "GIF") else {
            throw FileOperationSafety.failure("Missing direct conversion submenu")
        }
        try check(formats.item(withTitle: "PNG") == nil && formats.item(withTitle: "JPEG") != nil,
                  "conversion submenu omits the common input format")
        NSApp.sendAction(gif.action!, to: gif.target, from: gif)
        let results = [imageA, imageB].map { $0.deletingPathExtension().appendingPathExtension("gif") }
        try await until("submenu directly converts both images") { app.backgroundWrites == 0 && results.allSatisfy(FileTools.exists) }
        app.undoFileOperation(ifCurrent: app.undoSteps.last?.id)
        try await until("one undo removes both converted copies") { !app.historyBusy && results.allSatisfy { !FileTools.exists($0) } }
        try check([imageA, imageB].allSatisfy(FileTools.exists), "batch conversion undo preserves original files")
        app.redo()
        try await until("redo restores both converted copies") { !app.historyBusy && results.allSatisfy(FileTools.exists) }
        let single = coordinator.items.firstIndex { $0.url == imageA }!
        table.selectRowIndexes(IndexSet(integer: single), byExtendingSelection: false)
        coordinator.populateContextMenu(menu, row: single)
        guard let crop = menu.item(withTitle: "Crop and Resize…") else { throw FileOperationSafety.failure("Missing crop action") }
        NSApp.sendAction(crop.action!, to: crop.target, from: crop)
        try check(app.cropURL == imageA && menu.item(withTitle: "Rotate Left") == nil && menu.item(withTitle: "Rotate Right") == nil,
                  "single-image menu opens the selected image editor and omits both rotation commands")
        app.cropURL = nil
        app.activate(right)
        right.selection = [imageA]
        let workspaceMenu = NSHostingMenu(rootView: FileSelectionCommands(app: app))
        workspaceMenu.update()
        let cropKey = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.control, .command], timestamp: 0,
                                       windowNumber: window.windowNumber, context: nil, characters: "c", charactersIgnoringModifiers: "c",
                                       isARepeat: false, keyCode: 8)!
        try check(workspaceMenu.performKeyEquivalent(with: cropKey) && app.cropURL == imageA,
                  "Control-Command-C opens Crop for the active pane with no context menu showing")
        app.cropURL = nil
        try await until("archive row is available for extraction") { coordinator.items.contains { $0.url.path == archive.path } }
        let archiveRow = coordinator.items.firstIndex { $0.url.path == archive.path }!
        table.selectRowIndexes(IndexSet(integer: archiveRow), byExtendingSelection: false)
        coordinator.populateContextMenu(menu, row: archiveRow)
        guard let extract = menu.item(withTitle: "Extract")?.submenu, let here = extract.items.first else {
            throw FileOperationSafety.failure("Missing extraction submenu")
        }
        try check(extract.items.map(\.title) == ["Extract Here", "Extract to Folder…"], "native Extract submenu offers both destinations")
        NSApp.sendAction(here.action!, to: here.target, from: here)
        let unpackJob = app.transfers.jobs.last!
        try await until("extract here finishes") { unpackJob.isFinished }
        try check(try Data(contentsOf: destination.appending(path: "one 2.png")) == Data(contentsOf: imageA)
                  && !FileTools.exists(destination.appending(path: "Archive")), "native Extract Here publishes beside the archive without replacing the original")
        right.showPackageContents(existing)
        try check(right.currentURL == destination, "package action ignores a target that is not a package directory")
    }
}
