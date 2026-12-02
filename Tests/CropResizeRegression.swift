import SwiftUI
import ImageIO

extension Regression {
    static func cropResizeTests(_ root: URL) async throws {
        let dir = try folder(root, "Crop resize")
        let src = dir.appending(path: "测试.jpg")
        let ctx = CGContext(data: nil, width: 80, height: 40, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 40, height: 40))
        ctx.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 40, y: 0, width: 40, height: 40))
        let dst = CGImageDestinationCreateWithURL(src as CFURL, "public.jpeg" as CFString, 1, nil)!
        CGImageDestinationAddImage(dst, ctx.makeImage()!, [kCGImagePropertyOrientation: 6] as CFDictionary)
        try check(CGImageDestinationFinalize(dst), "write portrait crop fixture")
        let bytes = try Data(contentsOf: src)
        let preview = try ImageCrop.preview(src)
        try check(preview.source.size == CGSize(width: 40, height: 80) && preview.image.width == 40 && preview.image.height == 80,
                  "editor uses upright dimensions for an EXIF-rotated image")
        let bounds = CGRect(origin: .zero, size: preview.source.size)
        let square = CropGeometry.centered(in: bounds, ratio: 1)
        try check(square == CGRect(x: 0, y: 20, width: 40, height: 40), "square preset centers within the upright image")
        let top = CropGeometry.moved(square, delta: CGSize(width: -7, height: -100), in: bounds)
        try check(top == CGRect(x: 0, y: 0, width: 40, height: 40), "moving a selection clamps both coordinates")
        let locked = CropGeometry.resized(anchor: CGPoint(x: 40, y: 80), toward: .zero, handle: .topLeft, ratio: 2, in: bounds)
        try check(locked == CGRect(x: 0, y: 60, width: 40, height: 20), "fixed-ratio corner drag preserves its opposite anchor")
        let collision = try file(dir, "测试-cropped.jpg", "keep")
        let app = AppModel(); defer { app.stop() }
        try await app.saveCrop(src, source: preview.source, crop: top, width: 12, height: 17)
        let copy = dir.appending(path: "测试-cropped 2.jpg")
        let out = try ImageCrop.preview(copy)
        let color = NSBitmapImageRep(cgImage: out.image).colorAt(x: 6, y: 8)!.usingColorSpace(.sRGB)!
        try check(out.image.width == 12 && out.image.height == 17 && color.redComponent > 0.9 && color.blueComponent < 0.1,
                  "export crops the top of the oriented photo and resizes to the exact output pixels")
        try check(try Data(contentsOf: src) == bytes && contents(collision) == "keep" && app.undoTitle == "Undo Crop and Resize",
                  "export preserves the source and existing copies and registers one undo step")
        app.undoFileOperation(ifCurrent: app.undoSteps.last?.id)
        try await until("undo crop copy") { !app.historyBusy && !FileTools.exists(copy) }
        app.redo()
        try await until("redo crop copy") { !app.historyBusy && FileTools.exists(copy) }
        try check(!ImageCrop.validOutput(Int.max, Int.max) && !ImageCrop.validOutput(0, 20) && !ImageCrop.validOutput(20000, 20000),
                  "invalid export dimensions are rejected before allocation")
        // Exercise the actual AppKit canvas, including its aspect-fit margins and flipped coordinates.
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 264, height: 264), styleMask: .titled, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let canvas = CropCanvasView(frame: CGRect(x: 0, y: 0, width: 264, height: 264))
        window.contentView = canvas; defer { window.close() }
        canvas.preview = preview; canvas.crop = bounds
        func event(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: canvas.convert(CGPoint(x: x, y: y), to: nil), modifierFlags: [],
                               timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        canvas.mouseDown(with: event(.leftMouseDown, 72, 12))
        canvas.mouseDragged(with: event(.leftMouseDragged, 102, 72))
        canvas.mouseUp(with: event(.leftMouseUp, 102, 72))
        try check(canvas.crop == CGRect(x: 10, y: 20, width: 30, height: 60), "dragging the displayed corner maps precisely to source pixels")
        let host = NSHostingView(rootView: CropResizeSheet(url: src, app: app))
        window.contentView = host; window.setContentSize(host.fittingSize)
        window.orderFront(nil)
        func findCanvas(_ view: NSView) -> CropCanvasView? {
            if let canvas = view as? CropCanvasView { return canvas }
            return view.subviews.lazy.compactMap(findCanvas).first
        }
        try await until("editor mounts its preview") { findCanvas(host)?.preview != nil }
        host.layoutSubtreeIfNeeded()
        try check((findCanvas(host)?.bounds.height ?? 0) > 180, "editor reserves usable space for the interactive image")
        if let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().appending(path: "crop-editor.png"))
        }
    }
}
