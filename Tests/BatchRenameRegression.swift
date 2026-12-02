import SwiftUI
import AppKit

extension Regression {
    static func batchRenameTests(_ root: URL) async throws {
        let dir = try folder(root, "Album")
        let a = try file(dir, "Elian 2.PNG", "two"), b = try file(dir, "Elian 10.jpg", "ten")
        let app = AppModel()
        defer { app.stop() }
        app.beginRename([b, a])
        let session = RenameSession(app.batchRename ?? [], date: Date(timeIntervalSince1970: 0), timeZone: .gmt)
        try check(session.sources.map(\.url) == [a, b], "counter follows visible natural filename order")
        var r = BatchRenameRules()
        try check(!r.preview(session).canApply, "initial templates preserve every filename")
        r.name = "[P]-[N1-3]-[YMD]-[hms]-[C]"; r.digits = 3; r.start = "4"; r.step = "2"
        r.find = "eli|unused"; r.replacement = "raw"; r.letterCase = .upper
        let plan = try r.preview(session)
        try check(plan.canApply && plan.rows.map(\.name) == ["ALBUM-RAW-19700101-000000-004.PNG", "ALBUM-RAW-19700101-000000-006.jpg"],
                  "templates, replacements, case and padded counters compose in order")
        await app.applyBatchRename(plan.rows.map { ($0.url, $0.name) })
        let newA = dir.appending(path: plan.rows[0].name), newB = dir.appending(path: plan.rows[1].name)
        try check(contents(newA) == "two" && contents(newB) == "ten" && app.undoSteps.count == 1,
                  "app applies the exact preview and records a single undo")
        app.undoFileOperation(ifCurrent: app.undoSteps.last?.id)
        try await until("undo restores both names") { !app.historyBusy && contents(a) == "two" && contents(b) == "ten" }
        app.redo()
        try await until("redo preserves both files") { !app.historyBusy && contents(newA) == "two" && contents(newB) == "ten" }

        let plain = try file(dir, ".gitignore"), dotFolder = try folder(dir, "Project.v2")
        let photo = try file(dir, "猫👩🏽‍💻猫.TxT"), other = try file(dir, "猫.TxT"), hash = try file(dir, "img.004.tif")
        let more = RenameSession([plain, dotFolder, photo, hash])
        r = BatchRenameRules(); r.name = "[N]-[C]"
        try check(r.preview(more).rows.map(\.name) == [".gitignore-1", "Project.v2-2", "猫👩🏽‍💻猫-3.TxT", "img.004-4.tif"],
                  "hidden names, dotted folders, Unicode and multi-dot filenames keep the correct extension")
        let one = RenameSession([photo]); r.name = "[N1-2]"; r.ext = ""; r.start = "invalid"
        try check(r.preview(one).rows.first?.name == "猫👩🏽‍💻", "slicing preserves entire graphemes and an unused counter cannot block changes")
        r = BatchRenameRules(); r.find = "猫|txt"; r.replacement = "$1"; r.firstOnly = true
        try check(r.preview(one).rows.first?.name == "$1👩🏽‍💻猫.TxT", "literal alternatives, literal dollars and first-match mode")
        r.firstOnly = false; r.includeExtension = true
        try check(r.preview(one).rows.first?.name == "$1👩🏽‍💻$1.$1", "full-name replacement can include the extension")
        r.matchCase = true
        try check(r.preview(one).rows.first?.name.hasSuffix(".TxT") == true, "case-sensitive replacement respects the original suffix")
        r = BatchRenameRules(); r.regex = true; r.find = "(img)\\.(\\d+)"; r.replacement = "$2-$1"
        try check(r.preview(more).rows.last?.name == "004-img.tif", "regular expressions substitute capture groups")
        func invalid(_ rules: BatchRenameRules, _ files: RenameSession) -> Bool {
            do { return try !rules.preview(files).canApply } catch { return true }
        }
        r.find = "("; try check(invalid(r, more), "invalid regex cannot be applied")
        r = BatchRenameRules(); r.name = "[N3-1]"
        try check(invalid(r, more), "invalid character range cannot be applied")
        r.name = "[C]"; r.start = String(Int.max)
        try check(invalid(r, more), "overflowing counters are rejected")
        r.name = "bad/name"; try check(invalid(r, more), "path separators cannot escape the target directory")
        r.name = "猫"; try check(invalid(r, one) && contents(other) == "fixture", "an unselected destination blocks the entire plan")
        r.name = "same"; r.ext = "txt"; try check(invalid(r, more), "duplicate proposed names are rejected")
        let child = try file(dotFolder, "child")
        r.name = "[N]-changed"; r.ext = "[E]"
        try check(invalid(r, RenameSession([dotFolder, child])), "changing a parent and its child is rejected before applying")
        r.name = "same"; r.ext = ""
        try check(r.preview(RenameSession([plain, child])).canApply, "identical names are allowed in separate directories")
        let caseSources = RenameSession([try file(dir, "zONE"), try file(dir, "zone2")])
        r.name = "[N1-4]"
        let sensitive = try dir.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]).volumeSupportsCaseSensitiveNames
        try check(r.preview(caseSources).canApply == (sensitive == true), "case-colliding names follow the actual volume's rules")
        r.name = "late"; let pending = try r.preview(one)
        let late = try file(dir, "late", "untouched")
        await app.applyBatchRename(pending.rows.map { ($0.url, $0.name) })
        try check(pending.canApply && app.alert != nil && contents(late) == "untouched" && contents(photo) == "fixture",
                  "a destination created after preview is never overwritten")

        let host = NSHostingView(rootView: BatchRenameSheet(app: app, urls: [photo, other]))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = host; window.orderFront(nil)
        defer { window.close() }
        func table(in view: NSView) -> NSTableView? {
            if let t = view as? NSTableView { return t }
            return view.subviews.lazy.compactMap { table(in: $0) }.first
        }
        try await until("two-column rename preview loads both selected items") { table(in: host)?.numberOfRows == 2 }
        try check((table(in: host)?.numberOfColumns ?? 0) >= 2, "native preview has separate old and new name columns")
        if let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().appending(path: "batch-rename.png"))
        }
    }
}
