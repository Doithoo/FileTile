import SwiftUI
import AppKit

struct CropCanvas: NSViewRepresentable {
    let preview: ImageCrop.Preview
    @Binding var crop: CGRect
    let ratio: CGFloat?

    func makeNSView(context: Context) -> CropCanvasView { CropCanvasView() }
    func updateNSView(_ view: CropCanvasView, context: Context) {
        view.preview = preview
        view.crop = crop
        view.ratio = ratio
        view.onChange = { crop = $0 }
        view.needsDisplay = true
        view.window?.invalidateCursorRects(for: view)
    }
}

final class CropCanvasView: NSView {
    var preview: ImageCrop.Preview?
    var crop = CGRect.zero
    var ratio: CGFloat?
    var onChange: (CGRect) -> Void = { _ in }
    private typealias Handle = CropGeometry.Handle
    private enum Drag { case move, corner(Handle), draw }
    private var drag: (mode: Drag, start: CGPoint, box: CGRect)?
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    private var pixels: CGRect { CGRect(origin: .zero, size: preview?.source.size ?? .zero) }
    private var scale: CGFloat {
        guard !pixels.isEmpty else { return 1 }
        return max(0.001, min((bounds.width-24)/pixels.width, (bounds.height-24)/pixels.height))
    }
    private var frameInView: CGRect {
        CGRect(x: bounds.midX - pixels.width*scale/2, y: bounds.midY - pixels.height*scale/2,
               width: pixels.width*scale, height: pixels.height*scale)
    }
    private var selectionBox: CGRect {
        CGRect(x: frameInView.minX + crop.minX*scale, y: frameInView.minY + crop.minY*scale,
               width: crop.width*scale, height: crop.height*scale)
    }
    private func pixel(_ p: CGPoint) -> CGPoint {
        CGPoint(x: min(max(0, (p.x-frameInView.minX)/scale), pixels.width),
                y: min(max(0, (p.y-frameInView.minY)/scale), pixels.height))
    }
    private func hit(_ p: CGPoint) -> Handle? {
        Handle.allCases.min { a, b in
            let a = a.point(in: selectionBox), b = b.point(in: selectionBox)
            return hypot(a.x-p.x, a.y-p.y) < hypot(b.x-p.x, b.y-p.y)
        }.flatMap { h in
            let c = h.point(in: selectionBox)
            return hypot(c.x-p.x, c.y-p.y) <= 12 ? h : nil
        }
    }
    override func draw(_ dirtyRect: NSRect) {
        NSColor(white: 0.12, alpha: 1).setFill(); bounds.fill()
        guard let preview else { return }
        let area = frameInView, box = selectionBox
        NSImage(cgImage: preview.image, size: .zero).draw(in: area, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        let mask = NSBezierPath(rect: area); mask.appendRect(box); mask.windingRule = .evenOdd
        NSColor.black.withAlphaComponent(0.55).setFill(); mask.fill()
        let grid = NSBezierPath()
        for n in [1.0/3, 2.0/3] {
            let x = box.minX + n*box.width, y = box.minY + n*box.height
            grid.move(to: CGPoint(x: x, y: box.minY)); grid.line(to: CGPoint(x: x, y: box.maxY))
            grid.move(to: CGPoint(x: box.minX, y: y)); grid.line(to: CGPoint(x: box.maxX, y: y))
        }
        NSColor.white.withAlphaComponent(0.48).setStroke(); grid.lineWidth = 0.75; grid.stroke()
        NSColor.white.setStroke(); NSBezierPath(rect: box).stroke()
        for handle in Handle.allCases {
            let p = handle.point(in: box)
            let dot = NSBezierPath(ovalIn: CGRect(x: p.x-4.5, y: p.y-4.5, width: 9, height: 9))
            NSColor.white.setFill(); dot.fill(); NSColor.black.withAlphaComponent(0.35).setStroke(); dot.stroke()
        }
    }
    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(frameInView, cursor: .crosshair)
        if crop != pixels { addCursorRect(selectionBox, cursor: .openHand) }
        for handle in Handle.allCases {
            let p = handle.point(in: selectionBox)
            addCursorRect(CGRect(x: p.x-9, y: p.y-9, width: 18, height: 18), cursor: .crosshair)
        }
    }
    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        guard frameInView.contains(p) || hit(p) != nil else { return }
        window?.makeFirstResponder(self)
        let canMove = crop != pixels && selectionBox.contains(p) && !event.modifierFlags.contains(.option)
        let mode: Drag = hit(p).map { .corner($0) } ?? (canMove ? .move : .draw)
        drag = (mode, pixel(p), crop)
    }
    override func mouseDragged(with event: NSEvent) {
        guard let drag else { return }
        let p = pixel(convert(event.locationInWindow, from: nil))
        switch drag.mode {
        case .move:
            change(CropGeometry.moved(drag.box, delta: CGSize(width: p.x-drag.start.x, height: p.y-drag.start.y), in: pixels))
        case .corner(let h):
            let anchor = CGPoint(x: h.left ? drag.box.maxX : drag.box.minX, y: h.top ? drag.box.maxY : drag.box.minY)
            change(CropGeometry.resized(anchor: anchor, toward: p, handle: h, ratio: ratio, in: pixels))
        case .draw:
            let h: Handle = p.x < drag.start.x ? (p.y < drag.start.y ? .topLeft : .bottomLeft) : (p.y < drag.start.y ? .topRight : .bottomRight)
            change(CropGeometry.resized(anchor: drag.start, toward: p, handle: h, ratio: ratio, in: pixels))
        }
    }
    override func mouseUp(with event: NSEvent) { drag = nil }
    private func change(_ rect: CGRect) {
        guard rect != crop else { return }
        crop = rect; onChange(rect); needsDisplay = true; window?.invalidateCursorRects(for: self)
    }
}
