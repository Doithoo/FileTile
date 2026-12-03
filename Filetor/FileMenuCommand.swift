import SwiftUI

/// The file panes use different menu renderers. Both use the same command identity,
/// including when a title is translated or changes to name the undoable operation.
enum FileMenuCommand: String, CaseIterable {
    case open = "Open"
    case openTab = "Open in New Tab"
    case openWindow = "Open in New Window"
    case package = "Show Package Contents"
    case preview = "Quick Look"
    case openWith = "Open With"
    case other = "Other…"
    case cut = "Cut"
    case copy = "Copy"
    case paste = "Paste"
    case undo = "Undo"
    case rename = "Rename…"
    case duplicate = "Duplicate"
    case copyTo = "Copy to…"
    case moveTo = "Move to…"
    case copyPane = "Copy to Other Pane"
    case movePane = "Move to Other Pane"
    case tags = "Tags"
    case newTag = "New Tag…"
    case removeTags = "Remove All Tags"
    case compress = "Compress To"
    case extract = "Extract"
    case manage = "Manage Archive Contents…"
    case encrypt = "Create Encrypted Copy…"
    case decrypt = "Decrypt Archive…"
    case archiveProject = "Archive Project…"
    case convert = "Convert To"
    case crop = "Crop and Resize…"
    case optimize = "Optimize…"
    case strip = "Strip Metadata"
    case copyPath = "Copy Path"
    case touch = "Touch — Set Modified Date to Now"
    case info = "Get Info"
    case share = "Share"
    case finder = "Reveal in Finder"
    case terminal = "Open in Terminal"
    case favorite = "Add to Favorites"
    case showFolder = "Show in Folder"
    case trash = "Move to Trash"
    case deleteNow = "Delete Immediately…"
    case folder = "New Folder"
    case file = "New File"
    case project = "New Project Folder…"
    case selectAll = "Select All"
    case refresh = "Refresh"
    case horizontal = "Split Horizontally (Top / Bottom)"
    case vertical = "Split Vertically (Left / Right)"

    var title: String { L10n.key(rawValue) }
    var symbol: String {
        switch self {
        case .open: "arrow.up.forward.square"
        case .openTab: "plus.square.on.square"
        case .openWindow: "macwindow.badge.plus"
        case .package: "shippingbox"
        case .preview: "eye"
        case .openWith: "square.and.arrow.up.on.square"
        case .other: "ellipsis.circle"
        case .cut: "scissors"
        case .copy: "document.on.document"
        case .paste: "document.on.clipboard"
        case .undo: "arrow.uturn.backward"
        case .rename: "pencil"
        case .duplicate: "plus.square.on.square"
        case .copyTo: "document.on.document"
        case .moveTo: "folder"
        case .copyPane: "rectangle.on.rectangle"
        case .movePane: "rectangle.portrait.and.arrow.right"
        case .tags: "tag"
        case .newTag: "plus.circle"
        case .removeTags: "tag.slash"
        case .compress: "archivebox"
        case .extract: "arrow.down.to.line"
        case .manage: "list.bullet.rectangle"
        case .encrypt: "lock"
        case .decrypt: "lock.open"
        case .archiveProject: "archivebox"
        case .convert: "photo.on.rectangle"
        case .crop: "crop"
        case .optimize: "slider.horizontal.3"
        case .strip: "eraser"
        case .copyPath: "link"
        case .touch: "clock.arrow.circlepath"
        case .info: "info.circle"
        case .share: "square.and.arrow.up"
        case .finder: "magnifyingglass"
        case .terminal: "terminal"
        case .favorite: "star"
        case .showFolder: "folder"
        case .trash: "trash"
        case .deleteNow: "trash.slash"
        case .folder: "folder.badge.plus"
        case .file: "document.badge.plus"
        case .project: "folder.badge.gearshape"
        case .selectAll: "selection.pin.in.out"
        case .refresh: "arrow.clockwise"
        case .horizontal: "rectangle.split.1x2"
        case .vertical: "rectangle.split.2x1"
        }
    }

    var shortcut: KeyboardShortcut? {
        switch self {
        case .cut: .init("x")
        case .copy: .init("c")
        case .paste: .init("v")
        case .undo: .init("z")
        case .duplicate: .init("d")
        case .info: .init("i")
        case .selectAll: .init("a")
        case .folder: .init("n", modifiers: [.command, .shift])
        case .refresh: .init("r", modifiers: [.command, .option])
        case .trash: .init(.delete)
        case .deleteNow: .init(.delete, modifiers: [.command, .option])
        case .preview: .init(.space, modifiers: [])
        case .rename: .init(.f2, modifiers: [])
        case .copyPane: .init(.f5, modifiers: [])
        case .movePane: .init(.f6, modifiers: [])
        default: nil
        }
    }

    func decorate(_ item: NSMenuItem) {
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        guard let shortcut else { return }
        item.keyEquivalent = String(shortcut.key.character)
        var flags: NSEvent.ModifierFlags = []
        if shortcut.modifiers.contains(.command) { flags.insert(.command) }
        if shortcut.modifiers.contains(.option) { flags.insert(.option) }
        if shortcut.modifiers.contains(.shift) { flags.insert(.shift) }
        item.keyEquivalentModifierMask = flags
    }

    func button(_ customTitle: String? = nil, role: ButtonRole? = nil, action: @escaping () -> Void) -> some View {
        Button(role: role, action: action) { Label(customTitle ?? title, systemImage: symbol) }
            .keyboardShortcut(shortcut)
    }

    func menu<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        Menu(content: content) { Label(title, systemImage: symbol) }
    }
}

extension PaneSplitAxis {
    var menuCommand: FileMenuCommand { self == .horizontal ? .horizontal : .vertical }
}
