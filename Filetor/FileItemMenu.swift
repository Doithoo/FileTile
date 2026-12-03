import SwiftUI

/// File actions for the icon view.
struct FileItemMenu: View {
    let item: FileItem
    let pane: PaneModel
    let app: AppModel
    private var targets: Set<URL> { pane.selection.contains(item.url) ? pane.selection : [item.url] }

    var body: some View {
        FileMenuCommand.open.button { app.activate(pane); app.openItems(targets, in: pane) }
        if targets.count == 1 && item.canShowPackageContents {
            FileMenuCommand.package.button { app.activate(pane); pane.showPackageContents(item.url) }
        }
        OpenWithContextMenu(urls: targets, app: app)
        if item.isDirectory && !item.isPackage {
            FileMenuCommand.openTab.button { app.activate(pane); app.activeGroup.newTab(at: item.url) }
            FileMenuCommand.openWindow.button { app.openWindow?(item.url) }
        }
        Divider()
        FileMenuCommand.cut.button { app.activate(pane); FileClipboard.shared.write(targets, cut: true) }
        FileMenuCommand.copy.button { app.activate(pane); FileClipboard.shared.write(targets) }
        FileMenuCommand.paste.button {
            app.activate(pane)
            FileClipboard.shared.paste(into: item.url.deletingLastPathComponent(), app: app)
        }
        .disabled(!FileClipboard.shared.canPaste || !FileCreation.canCreate(in: item.url.deletingLastPathComponent()))
        FileUndoMenuButton(app: app, pane: pane)
        Divider()
        FileMenuCommand.rename.button { app.activate(pane); app.beginRename(targets) }
        FileMenuCommand.duplicate.button { app.activate(pane); app.duplicate(targets) }
        FileMenuCommand.copyTo.button { app.activate(pane); app.chooseFolderAndTransfer(targets, move: false) }
        FileMenuCommand.moveTo.button { app.activate(pane); app.chooseFolderAndTransfer(targets, move: true) }
        Divider()
        FileMenuCommand.preview.button { app.activate(pane); app.quickLook(targets) }
        let images = targets
        if !ImageOutputFormat.choices(for: images).isEmpty {
            FileMenuCommand.convert.menu {
                ImageFormatButtons(urls: images) { format in app.activate(pane); app.convertImages(images, to: format) }
            }
        }
        if let url = ImageCrop.target(images) {
            FileMenuCommand.crop.button { app.activate(pane); app.cropURL = url }
        }
        FileMenuCommand.touch.button { app.activate(pane); app.touch(targets) }
        FileMenuCommand.copyPath.button { app.copyPath(targets) }
        FileMenuCommand.finder.button { NSWorkspace.shared.activateFileViewerSelecting(Array(targets)) }
        FileMenuCommand.terminal.button { app.openTerminal(for: targets) }
        let folders = targets.filter { FileItem(url: $0).isDirectory }
        if !folders.isEmpty {
            FileMenuCommand.favorite.button { app.favorites.insert(Array(folders), before: nil) }
        }
        FileMenuCommand.info.button { app.getInfo(targets) }
        FileMenuCommand.tags.menu {
            ForEach(TagStore.shared.all) { tag in
                Button(tag.name) { app.activate(pane); app.toggleTag(tag.name, on: targets) }
            }
            Divider()
            FileMenuCommand.newTag.button { app.activate(pane); app.newTag(for: targets) }
            FileMenuCommand.removeTags.button { app.activate(pane); app.removeAllTags(targets) }
        }
        ArchiveContextActions(urls: targets, app: app, pane: pane)
        if !targets.allSatisfy({ TrashLocation.contains($0) }) {
            FileMenuCommand.trash.button { app.activate(pane); app.trash(targets, from: pane) }
        }
        FileMenuCommand.deleteNow.button(role: .destructive) { app.activate(pane); app.deleteImmediately(targets) }
    }
}

private struct FileUndoMenuButton: View {
    let app: AppModel
    let pane: PaneModel

    var body: some View {
        let id = app.undoSteps.last?.id
        FileMenuCommand.undo.button(app.undoTitle) {
            app.activate(pane)
            app.undoFileOperation(ifCurrent: id)
        }
        .disabled(!app.canUndoFileOperation)
    }
}

struct FolderBackgroundMenu: View {
    let pane: PaneModel
    let app: AppModel
    let directory: URL
    private var canCreate: Bool {
        !pane.searchActive && pane.tagFilter == nil && FileCreation.canCreate(in: directory)
    }

    var body: some View {
        FileMenuCommand.folder.button { app.newFolder(in: pane, directory: directory) }.disabled(!canCreate)
        FileMenuCommand.file.menu {
            ForEach(NewFileKind.allCases) { kind in
                Button(kind.title) { app.newFile(kind, in: pane, directory: directory) }
            }
        }.disabled(!canCreate)
        Divider()
        FileMenuCommand.paste.button {
            app.activate(pane)
            FileClipboard.shared.paste(into: directory, app: app)
        }.disabled(!canCreate || !FileClipboard.shared.canPaste)
        FileUndoMenuButton(app: app, pane: pane)
        Divider()
        FileMenuCommand.refresh.button { app.activate(pane); pane.reloadKeepingSelection() }
        Divider()
        ForEach(PaneSplitAxis.allCases, id: \.self) { axis in
            axis.menuCommand.button { app.splitPane(pane, axis: axis) }.disabled(!app.canSplitPane)
        }
    }
}
