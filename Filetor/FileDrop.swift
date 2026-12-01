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

/// AppKit asks for cursor updates repeatedly without changing the files.
final class FileDropSession {
    private var key: (board: NSPasteboard.Name, change: Int, target: URL)?
    private var urls = [URL]()
    private var sameVolume = false

    func resolve(board: NSPasteboard, target: URL, allowed: NSDragOperation,
                 flags: NSEvent.ModifierFlags, recheck: Bool = false) -> (urls: [URL], operation: NSDragOperation) {
        guard target.isFileURL, !TrashLocation.isCombined(target) else { return ([], []) }
        if recheck || key?.board != board.name || key?.change != board.changeCount || key?.target != target {
            urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
            sameVolume = FileDrop.sameVolume(urls, target)
            key = (board.name, board.changeCount, target)
        }
        guard !urls.isEmpty else { return ([], []) }
        return (urls, FileDrop.operation(sameVolume: sameVolume, flags: flags, allowed: allowed))
    }
}

struct FolderDropFrames: PreferenceKey {
    static let defaultValue: [URL: Anchor<CGRect>] = [:]
    static func reduce(value: inout [URL: Anchor<CGRect>], nextValue: () -> [URL: Anchor<CGRect>]) {
        value.merge(nextValue()) { _, newer in newer }
    }
}

/// AppKit negotiates the same operation as the list. Normal mouse events pass
/// through to SwiftUI for selection, opening files, starting drags and menus.
struct IconFileDropSurface: NSViewRepresentable {
    let app: AppModel
    let directory: URL
    let folders: [URL: CGRect]

    func makeNSView(context: Context) -> IconFileDropView { IconFileDropView() }
    func updateNSView(_ view: IconFileDropView, context: Context) {
        view.app = app
        view.directory = directory
        view.folders = folders
    }
}

final class IconFileDropView: NSView {
    weak var app: AppModel?
    var directory: URL?
    var folders = [URL: CGRect]()
    private let drag = FileDropSession()
    private var highlight: CGRect? { didSet { if oldValue != highlight { needsDisplay = true } } }
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL])
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func drop(_ info: NSDraggingInfo, perform: Bool = false) -> NSDragOperation {
        let point = convert(info.draggingLocation, from: nil)
        let folder = folders.first { $0.value.contains(point) }
        guard let target = folder?.key ?? directory else { return [] }
        let decision = drag.resolve(board: info.draggingPasteboard, target: target,
                                    allowed: info.draggingSourceOperationMask, flags: NSEvent.modifierFlags,
                                    recheck: perform)
        highlight = decision.operation.isEmpty || perform ? nil : folder?.value
        if perform, !decision.operation.isEmpty {
            app?.transferFiles(decision.urls, into: target, move: decision.operation == .move)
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
