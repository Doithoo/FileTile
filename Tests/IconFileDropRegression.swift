import AppKit
import SwiftUI

private final class FileDragTestSource: NSView, NSDraggingSource {
    var file: URL!
    override func mouseDown(with event: NSEvent) {}
    override func mouseDragged(with event: NSEvent) {
        let item = NSDraggingItem(pasteboardWriter: file as NSURL)
        item.setDraggingFrame(bounds, contents: NSImage(systemSymbolName: "doc", accessibilityDescription: nil)!)
        beginDraggingSession(with: [item], event: event, source: self)
    }
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        [.move, .copy]
    }
}

extension Regression {
    static func iconFileDropTest(_ root: URL) async throws {
        let dir = try folder(root, "icon-target").resolvingSymlinksInPath()
        let images = try folder(dir, "Images")
        let app = AppModel(), pane = app.active
        defer { app.stop() }
        var sounds = 0
        app.transfers.playTransferSound = { sounds += 1 }
        pane.navigate(to: dir)
        try await until("icon drop rows ready") { !pane.loading }
        let frame = NSRect(x: 200, y: 200, width: 500, height: 250)
        let window = NSWindow(contentRect: frame, styleMask: .titled, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let content = NSView(frame: NSRect(origin: .zero, size: frame.size))
        let source = FileDragTestSource(frame: NSRect(x: 10, y: 90, width: 50, height: 50))
        source.file = try file(root, "drag.txt", "grid")
        let host = NSHostingView(rootView: IconGridView(pane: pane, app: app, scale: 1))
        host.frame = NSRect(x: 100, y: 0, width: 400, height: 250)
        content.addSubview(source); content.addSubview(host); window.contentView = content
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil); window.contentView = nil; window.close() }
        func surface(_ view: NSView) -> IconFileDropView? {
            if let view = view as? IconFileDropView { return view }
            return view.subviews.lazy.compactMap(surface).first
        }
        func folderCenter() -> NSPoint? {
            guard let view = surface(host),
                  let rect = view.targets.first(where: { $0.key.url.path == images.path })?.value,
                  !rect.isEmpty else { return nil }
            return view.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
        }
        try await until("icon target laid out") { window.isKeyWindow && folderCenter() != nil }
        let origin = source.convert(NSPoint(x: source.bounds.midX, y: source.bounds.midY), to: nil)
        let target = folderCenter()!
        func event(_ type: NSEvent.EventType, _ point: NSPoint) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                               windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)!
        }
        func warp(_ screen: NSPoint) {
            CGWarpMouseCursorPosition(CGPoint(x: screen.x, y: NSScreen.screens[0].frame.maxY - screen.y))
        }
        let previous = NSEvent.mouseLocation
        defer { warp(previous) }
        let enter = Timer(timeInterval: 0.2, repeats: false) { _ in
            MainActor.assumeIsolated {
                warp(window.convertPoint(toScreen: target))
                NSApp.postEvent(event(.leftMouseDragged, target), atStart: true)
            }
        }
        let drop = Timer(timeInterval: 0.6, repeats: false) { _ in
            MainActor.assumeIsolated { NSApp.postEvent(event(.leftMouseUp, target), atStart: true) }
        }
        RunLoop.main.add(enter, forMode: .common); RunLoop.main.add(drop, forMode: .common)
        defer { enter.invalidate(); drop.invalidate() }
        warp(window.convertPoint(toScreen: origin))
        window.sendEvent(event(.leftMouseDown, origin))
        window.sendEvent(event(.leftMouseDragged, NSPoint(x: origin.x + 10, y: origin.y)))
        try await until("native drop finishes") {
            contents(images.appending(path: "drag.txt")) == "grid" && !app.transfers.hasActive
        }
        try check(sounds == 1, "the native icon drop emits one completion sound")
        try check(!FileOperationSafety.exists(source.file), "native drag onto a folder icon moves the file on the same volume")
    }
}
