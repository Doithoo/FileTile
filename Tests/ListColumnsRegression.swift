import AppKit
import SwiftUI

extension Regression {
    static func independentColumnTests(_ root: URL) async throws {
        let suite = "Filetile.Columns." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(["kind"], forKey: "fileColumns")
        defaults.set(["size", "name", "size", "obsolete"], forKey: "columnOrder")
        defaults.set(["size": 123.0], forKey: "columnWidths")
        let legacy = ListColumnLayout.initial(from: defaults)
        try check(legacy.visible == ["kind"] && legacy.order.prefix(2) == ["name", "size"] && legacy.widths["size"] == 123,
                  "old column settings seed new tabs without turning hidden Tags back on")

        let a = try folder(root, "Column settings A"), b = try folder(root, "Column settings B")
        let left = PaneModel(url: a), right = PaneModel(url: a), app = AppModel()
        defer { left.stop(); right.stop(); app.stop() }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 860, height: 340), styleMask: [.titled], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: HStack { FileListView(pane: left, app: app); FileListView(pane: right, app: app) })
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFront(nil)
        defer { window.orderOut(nil); window.contentView = nil; window.close() }
        func table(_ p: PaneModel, in v: NSView) -> QLTableView? {
            if let t = v as? QLTableView, t.qlSource?.parent.pane === p { return t }
            return v.subviews.lazy.compactMap { table(p, in: $0) }.first
        }
        try await until("both independent tables rendered") { table(left, in: host) != nil && table(right, in: host) != nil }
        let t = table(left, in: host)!, peer = table(right, in: host)!
        let tags = NSUserInterfaceItemIdentifier("tags"), size = NSUserInterfaceItemIdentifier("size")
        let initiallyHidden = t.tableColumn(withIdentifier: tags)!.isHidden
        let before = right.columnLayout(at: right.columnLocation)
        let menu = t.headerView!.menu!
        t.qlSource!.menuNeedsUpdate(menu)
        guard let item = menu.items.first(where: { $0.representedObject as? String == "tags" }),
              NSApp.sendAction(item.action!, to: item.target, from: item) else { throw FileOperationSafety.failure("Missing Tags header action") }
        try check(t.tableColumn(withIdentifier: tags)!.isHidden != initiallyHidden && peer.tableColumn(withIdentifier: tags)!.isHidden == initiallyHidden,
                  "the real Tags header action leaves the other pane on the same folder unchanged")
        let col = t.tableColumn(withIdentifier: size)!
        let oldWidth = col.width
        col.width = oldWidth + 35
        // AppKit sends its completion notification when the user finishes dragging the divider.
        NotificationCenter.default.post(name: NSTableView.columnDidResizeNotification, object: t, userInfo: ["NSTableColumn": col])
        t.moveColumn(t.column(withIdentifier: size), toColumn: 1)
        try await until("local header drag saved") {
            let layout = left.columnLayout(at: left.columnLocation)
            return layout.order[1] == "size" && layout.widths["size"] == oldWidth + 35
        }
        try check(right.columnLayout(at: right.columnLocation) == before && peer.tableColumn(withIdentifier: size)!.width == oldWidth,
                  "resizing and reordering only affect the edited pane")
        let expected = left.columnLayout(at: left.columnLocation)
        left.navigate(to: b)
        try await until("navigating resets the actual columns to this folder's defaults") {
            t.tableColumn(withIdentifier: tags)!.isHidden == initiallyHidden && t.tableColumn(withIdentifier: size)!.width == oldWidth && t.tableColumns.map(\.identifier.rawValue) == before.order
        }
        left.goBack()
        try await until("returning to a folder restores its actual columns") {
            t.tableColumn(withIdentifier: tags)!.isHidden != initiallyHidden && t.column(withIdentifier: size) == 1 && t.tableColumn(withIdentifier: size)!.width == oldWidth + 35
        }
        t.qlSource!.menuNeedsUpdate(menu)
        try check(menu.items.first { $0.representedObject as? String == "tags" }?.state == (initiallyHidden ? .on : .off),
                  "the header menu checkmark matches the restored table")
        let restored = try JSONDecoder().decode(PaneSnapshot.self, from: JSONEncoder().encode(PaneSnapshot(left))).makePane()
        defer { restored.stop() }
        try check(restored.columnLayout(at: restored.columnLocation) == expected && PaneSnapshot(right).columnLayouts == nil,
                  "workspace restoration preserves per-folder overrides only for the tab that changed them")
    }
}
