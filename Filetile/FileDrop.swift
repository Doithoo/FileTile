import AppKit
import SwiftUI

/// One drag advertises one operation. An unknown or mixed source volume never
/// implicitly authorizes removing originals.
enum FileDrop {
    static func device(_ url: URL, followLink: Bool) -> dev_t? {
        var value = stat()
        let status = url.withUnsafeFileSystemRepresentation { path in
            guard let path else { return Int32(-1) }
            return followLink ? stat(path, &value) : lstat(path, &value)
        }
        return status == 0 ? value.st_dev : nil
    }

    static func sameVolume(_ sources: [URL], _ destination: URL) -> Bool {
        guard let volume = device(destination, followLink: true), !sources.isEmpty else { return false }
        return sources.allSatisfy { device($0, followLink: false) == volume }
    }

    static func operation(sameVolume: Bool, flags: NSEvent.ModifierFlags,
                          allowed: NSDragOperation) -> NSDragOperation {
        if flags.contains(.option) { return allowed.intersection(.copy) }
        if flags.contains(.command) { return allowed.intersection(.move) }
        if sameVolume && allowed.contains(.move) { return .move }
        return allowed.intersection(.copy)
    }
}

enum FileDropTarget: Hashable {
    case folder(URL), archive(URL), unsupported(URL)

    init?(_ item: FileItem) {
        if item.isDirectory && !item.isPackage { self = .folder(item.url) }
        else if !item.isDirectory, ArchiveAddition.format(item.url) != nil {
            self = item.isSymbolicLink ? .unsupported(item.url) : .archive(item.url)
        } else if !item.isDirectory, ArchiveOperations.format(item.url) != nil ||
                    ["rar", "xz", "001"].contains(item.url.pathExtension.lowercased()) {
            self = .unsupported(item.url)
        } else { return nil }
    }

    var url: URL {
        switch self { case .folder(let url), .archive(let url), .unsupported(let url): url }
    }
    func perform(_ urls: [URL], operation: NSDragOperation, sourceAllowsMove: Bool, app: AppModel, pane: PaneModel) {
        switch self {
        case .folder(let url): app.transferFiles(urls, into: url, move: operation == .move, offerMove: sourceAllowsMove)
        case .archive(let url):
            let boundary = VaultTransfer.boundary(urls.map { ($0, url.deletingLastPathComponent()) })
            if VaultTransfer.confirm(boundary, move: false, allowMove: false) != nil {
                app.addFiles(urls, toArchive: url, in: pane)
            }
        case .unsupported: break
        }
    }
}

/// AppKit asks for cursor updates repeatedly without changing the files.
final class FileDropSession {
    private var key: (board: NSPasteboard.Name, change: Int, target: FileDropTarget)?
    private var urls = [URL]()
    private var sameVolume = false
    private var acceptsArchive = false

    func resolve(board: NSPasteboard, target: FileDropTarget, allowed: NSDragOperation,
                 flags: NSEvent.ModifierFlags, recheck: Bool = false) -> (urls: [URL], operation: NSDragOperation) {
        guard target.url.isFileURL, !TrashLocation.isCombined(target.url) else { return ([], []) }
        if recheck || key?.board != board.name || key?.change != board.changeCount || key?.target != target {
            urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
            switch target {
            case .folder(let folder): sameVolume = FileDrop.sameVolume(urls, folder)
            case .archive(let archive):
                acceptsArchive = !urls.contains { $0.standardizedFileURL.path == archive.standardizedFileURL.path }
            case .unsupported: break
            }
            key = (board.name, board.changeCount, target)
        }
        guard !urls.isEmpty else { return ([], []) }
        if case .unsupported = target { return ([], []) }
        if case .archive = target { return (urls, acceptsArchive ? allowed.intersection(.copy) : []) }
        return (urls, FileDrop.operation(sameVolume: sameVolume, flags: flags, allowed: allowed))
    }
}

struct FileDropFrames: PreferenceKey {
    static let defaultValue: [FileItem: Anchor<CGRect>] = [:]
    static func reduce(value: inout [FileItem: Anchor<CGRect>], nextValue: () -> [FileItem: Anchor<CGRect>]) {
        value.merge(nextValue()) { _, newer in newer }
    }
}

/// AppKit negotiates the same operation as the list. Normal mouse events pass
/// through to SwiftUI for selection, opening files, starting drags and menus.
struct IconFileDropSurface: NSViewRepresentable {
    let app: AppModel
    let pane: PaneModel
    let frames: [FileItem: CGRect]

    func makeNSView(context: Context) -> IconFileDropView { IconFileDropView() }
    func updateNSView(_ view: IconFileDropView, context: Context) {
        view.app = app
        view.pane = pane
        view.menuFrames = frames
        view.targets = Dictionary(uniqueKeysWithValues: frames.compactMap { item, frame in
            FileDropTarget(item).map { ($0, frame) }
        })
    }
}

final class IconFileDropView: NSView {
    weak var app: AppModel?
    weak var pane: PaneModel?
    var targets = [FileDropTarget: CGRect]()
    private let drag = FileDropSession()
    private var highlight: CGRect? { didSet { if oldValue != highlight { needsDisplay = true } } }
    override var isFlipped: Bool { true }
    var menuFrames = [FileItem: CGRect]()
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let event = NSApp.currentEvent, event.type == .rightMouseDown ||
                (event.type == .leftMouseDown && event.modifierFlags.contains(.control)) else { return nil }
        return super.hitTest(point)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let app, let pane else { return nil }
        let location = convert(event.locationInWindow, from: nil)
        app.activate(pane)
        if let item = menuFrames.first(where: { $0.value.contains(location) })?.key {
            if !pane.selection.contains(item.url) { pane.selection = [item.url] }
            return FileMenuImages.hosted { FileItemMenu(item: item, pane: pane, app: app) }
        }
        pane.selection.removeAll()
        return FileMenuImages.hosted { FolderBackgroundMenu(pane: pane, app: app) }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL])
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func drop(_ info: NSDraggingInfo, perform: Bool = false) -> NSDragOperation {
        let point = convert(info.draggingLocation, from: nil)
        let hit = targets.first { $0.value.contains(point) }
        guard let pane, let app else { return [] }
        guard let target = hit?.key ?? pane.displayedDirectory.map(FileDropTarget.folder) else { highlight = nil; return [] }
        let decision = drag.resolve(board: info.draggingPasteboard, target: target,
                                    allowed: info.draggingSourceOperationMask, flags: NSEvent.modifierFlags,
                                    recheck: perform)
        highlight = decision.operation.isEmpty || perform ? nil : hit?.value
        if perform, !decision.operation.isEmpty {
            target.perform(decision.urls, operation: decision.operation, sourceAllowsMove: info.draggingSourceOperationMask.contains(.move), app: app, pane: pane)
        }
        return decision.operation
    }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { drop(sender) }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { drop(sender) }
    override func draggingExited(_ sender: NSDraggingInfo?) { highlight = nil }
    override func draggingEnded(_ sender: NSDraggingInfo) { highlight = nil }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool { !drop(sender, perform: true).isEmpty }
    override func draw(_ dirtyRect: NSRect) {
        guard let highlight else { return }
        NSColor.controlAccentColor.setStroke()
        NSBezierPath(roundedRect: highlight.insetBy(dx: 1, dy: 1), xRadius: 8, yRadius: 8).stroke()
    }
}
