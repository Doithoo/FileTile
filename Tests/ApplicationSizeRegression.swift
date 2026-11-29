import AppKit
import SwiftUI

extension Regression {
    static func applicationSizeTests(_ root: URL) async throws {
        let dir = try folder(root, "Applications.noindex")
        let small = try folder(dir, "Small.app"), big = try folder(dir, "Big.app")
        let normal = try folder(dir, "Utilities")
        let nested = try folder(big, "Helper.bundle")
        let data = try file(nested, "data", String(repeating: "a", count: 9000))
        _ = try file(big, ".hidden", "123")
        _ = try file(small, "data", "12345")
        try fm.createSymbolicLink(at: big.appending(path: "outside"), withDestinationURL: root)
        try check(ApplicationBundleSize.measure(big) == 9003, "bundle total includes hidden and nested files without following links")
        let pane = PaneModel(url: dir)
        pane.items = try PaneModel.readDirectory(dir, hidden: false)
        pane.sortOrder = [KeyPathComparator(\FileItem.size, order: .reverse)]
        await pane.loadApplicationSizes(pane.applicationSizeRequest)
        let apps = pane.sortedItems.filter(\.isApplicationBundle)
        try check(apps.map(\.url) == [big, small] && apps.map(\.size) == [9003, 5] && apps.allSatisfy(\.sizeCalculated),
                  "unindexed apps have logical sizes and sort numerically without enabling folder sizes")
        try check(pane.sortedItems.contains { $0.url == normal && !$0.sizeCalculated },
                  "ordinary folders still respect the folder-size preference")
        try Data(repeating: 0, count: 1).write(to: data)
        await pane.loadApplicationSizes(pane.applicationSizeRequest)
        try check(pane.sortedItems.filter(\.isApplicationBundle).map(\.size) == [5, 4], "refresh replaces bundle sizes and reorders the rows")

        // Use a temporary unindexed volume-like directory so the native list
        // regression does not depend on a developer's Spotlight index.
        let app = AppModel(), live = PaneModel(url: dir)
        defer { app.stop(); live.stop() }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 880, height: 440), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: FileListView(pane: live, app: app))
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil); window.contentView = nil; window.close() }
        func tableIn(_ view: NSView) -> NSTableView? {
            if let table = view as? NSTableView { return table }
            return view.subviews.lazy.compactMap(tableIn).first
        }
        try await until("application size cell") {
            guard let table = tableIn(host), let delegate = table.delegate as? FileTableView.Coordinator,
                  let i = delegate.items.firstIndex(where: { $0.url == small }),
                  delegate.items[i].sizeCalculated, delegate.items[i].size == 5,
                  let col = table.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier("size")),
                  let cell = delegate.tableView(table, viewFor: col, row: i) as? NSTableCellView else { return false }
            let expected = ByteCountFormatter.string(fromByteCount: delegate.items[i].size, countStyle: .file)
            return cell.textField?.stringValue == expected
        }
        try check(true, "the application list shows formatted bundle sizes with folder calculation off")
    }
}
