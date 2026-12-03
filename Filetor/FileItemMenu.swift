import SwiftUI

/// File actions for the icon view.
struct FileItemMenu: View {
    let item: FileItem
    let pane: PaneModel
    let app: AppModel
    private var targets: Set<URL> { pane.selection.contains(item.url) ? pane.selection : [item.url] }

    var body: some View {
        Button(L10n.tr("Open")) { app.activate(pane); app.openItems(targets, in: pane) }
        if targets.count == 1 && item.canShowPackageContents {
            Button(L10n.tr("Show Package Contents")) { app.activate(pane); pane.showPackageContents(item.url) }
        }
        OpenWithContextMenu(urls: targets, app: app)
        if item.isDirectory && !item.isPackage {
            Button(L10n.tr("Open in New Tab")) { app.activate(pane); app.activeGroup.newTab(at: item.url) }
            Button(L10n.tr("Open in New Window")) { app.openWindow?(item.url) }
        }
        Divider()
        Button(L10n.tr("Cut")) { app.activate(pane); FileClipboard.shared.write(targets, cut: true) }
        Button(L10n.tr("Copy")) { app.activate(pane); FileClipboard.shared.write(targets) }
        Button(L10n.tr("Paste")) {
            app.activate(pane)
            FileClipboard.shared.paste(into: item.url.deletingLastPathComponent(), app: app)
        }
        .disabled(!FileClipboard.shared.canPaste || !FileCreation.canCreate(in: item.url.deletingLastPathComponent()))
        FileUndoMenuButton(app: app, pane: pane)
        Divider()
        Button(L10n.tr("Rename…")) { app.activate(pane); app.beginRename(targets) }
        Button(L10n.tr("Duplicate")) { app.activate(pane); app.duplicate(targets) }
        Button(L10n.tr("Copy to…")) { app.activate(pane); app.chooseFolderAndTransfer(targets, move: false) }
        Button(L10n.tr("Move to…")) { app.activate(pane); app.chooseFolderAndTransfer(targets, move: true) }
        Divider()
        Button(L10n.tr("Quick Look")) { app.activate(pane); app.quickLook(targets) }
        let images = targets
        if !ImageOutputFormat.choices(for: images).isEmpty {
            Menu(L10n.tr("Convert To")) {
                ImageFormatButtons(urls: images) { format in app.activate(pane); app.convertImages(images, to: format) }
            }
        }
        if let url = ImageCrop.target(images) {
            Button(L10n.tr("Crop and Resize…")) { app.activate(pane); app.cropURL = url }
        }
        Button(L10n.tr("Touch — Set Modified Date to Now")) { app.activate(pane); app.touch(targets) }
        Button(L10n.tr("Get Info")) { app.getInfo(targets) }
        Menu(L10n.tr("Tags")) {
            ForEach(TagStore.shared.all) { tag in
                Button(tag.name) { app.activate(pane); app.toggleTag(tag.name, on: targets) }
            }
            Divider()
            Button(L10n.tr("New Tag…")) { app.activate(pane); app.newTag(for: targets) }
            Button(L10n.tr("Remove All Tags")) { app.activate(pane); app.removeAllTags(targets) }
        }
        ArchiveContextActions(urls: targets, app: app, pane: pane)
        if !targets.allSatisfy({ TrashLocation.contains($0) }) {
            Button(L10n.tr("Move to Trash")) { app.activate(pane); app.trash(targets, from: pane) }
        }
        Button(L10n.tr("Delete Immediately…"), role: .destructive) { app.activate(pane); app.deleteImmediately(targets) }
    }
}

private struct FileUndoMenuButton: View {
    let app: AppModel
    let pane: PaneModel

    var body: some View {
        let id = app.undoSteps.last?.id
        Button(app.undoTitle ?? L10n.tr("Undo")) {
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
        Button(L10n.tr("New Folder")) { app.newFolder(in: pane, directory: directory) }.disabled(!canCreate)
        Menu(L10n.tr("New File")) {
            ForEach(NewFileKind.allCases) { kind in
                Button(kind.title) { app.newFile(kind, in: pane, directory: directory) }
            }
        }.disabled(!canCreate)
        Divider()
        Button(L10n.tr("Paste")) {
            app.activate(pane)
            FileClipboard.shared.paste(into: directory, app: app)
        }.disabled(!canCreate || !FileClipboard.shared.canPaste)
        FileUndoMenuButton(app: app, pane: pane)
        Divider()
        Button(L10n.tr("Refresh")) { app.activate(pane); pane.reloadKeepingSelection() }
        Divider()
        ForEach(PaneSplitAxis.allCases, id: \.self) { axis in
            Button(axis.title) { app.splitPane(pane, axis: axis) }.disabled(!app.canSplitPane)
        }
    }
}
