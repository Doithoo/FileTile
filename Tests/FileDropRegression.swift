import AppKit

extension Regression {
    static func fileDropTests(_ root: URL) async throws {
        let dir = try folder(root, "file-drop").resolvingSymlinksInPath()
        let destination = try folder(dir, "Images")
        let photo = try file(dir, "photo.webp", "original")
        let app = AppModel(), pane = app.active
        defer { app.stop() }
        var thuds = 0
        app.transfers.playTransferSound = { thuds += 1 }
        pane.navigate(to: dir)
        try await until("drop folder loads") { !pane.loading }
        let model = FileTableView(pane: pane, app: app, items: pane.sortedItems, selection: [],
                                  sortOrder: pane.sortOrder, scale: 1, striped: false, compact: false)
        let coordinator = model.makeCoordinator(), table = NSTableView()
        coordinator.items = pane.sortedItems
        let row = coordinator.items.firstIndex { $0.name == "Images" }!
        let fixture = PaneDraggingFixture()
        defer { fixture.draggingPasteboard.releaseGlobally() }
        fixture.draggingSourceOperationMask = [.move, .copy]
        func stage(_ url: URL) {
            fixture.draggingPasteboard.clearContents()
            fixture.draggingPasteboard.writeObjects([url as NSURL])
        }
        stage(photo)
        try check(coordinator.tableView(table, validateDrop: fixture, proposedRow: row, proposedDropOperation: .on) == .move,
                  "folder-row hover proposes a same-volume move")
        try check(coordinator.tableView(table, acceptDrop: fixture, row: row, dropOperation: .on), "folder row accepts the drop")
        try await until("file drop finishes") { !app.transfers.hasActive }
        let nested = destination.appending(path: photo.lastPathComponent)
        try check(contents(nested) == "original" && !FileOperationSafety.exists(photo), "drag into Images moves the original")
        try check(thuds == 1, "a successful file drop plays one move sound")
        stage(nested)
        fixture.draggingSourceOperationMask = .copy
        try check(coordinator.tableView(table, validateDrop: fixture, proposedRow: -1, proposedDropOperation: .on) == .copy,
                  "copy-only drag sources never offer a move")
        try check(coordinator.tableView(table, acceptDrop: fixture, row: -1, dropOperation: .on), "pane background accepts a copy-only file")
        try await until("copy-only drop finishes") { !app.transfers.hasActive }
        try check(contents(photo) == "original" && contents(nested) == "original", "copy-only drop preserves the source")

        try check(thuds == 2, "a copy-only drop plays exactly one completion sound")
        let a = try file(dir, "a.txt"), b = try file(dir, "b.txt")
        app.transferFiles([a, b], into: destination, move: true, fromDrop: true)
        try await until("batch move finishes") { !app.transfers.hasActive }
        try check(thuds == 3 && !FileOperationSafety.exists(a) && !FileOperationSafety.exists(b),
                  "a batch move plays once for the whole transfer")
        app.transfers.start(items: [(nested, destination)], move: true)
        try await until("no-op finishes") { !app.transfers.hasActive }
        app.transfers.start(items: [(photo, destination)], move: true, conflict: .skip)
        try await until("skipped move finishes") { !app.transfers.hasActive }
        app.transfers.start(items: [(photo, destination)], move: true, conflict: .stop)
        try await until("cancelled move finishes") { !app.transfers.hasActive }
        let good = try file(dir, "valid.txt")
        app.transfers.start(items: [(good, destination), (dir.appending(path: "missing"), destination)], move: true)
        try await until("partially failed move finishes") { !app.transfers.hasActive }
        try check(thuds == 3 && app.alert != nil && !FileOperationSafety.exists(good) && FileOperationSafety.exists(photo),
                  "no-op, skipped, cancelled and partially failed moves stay silent")

        let plain = try file(dir, "menu-copy.txt")
        app.transferFiles([plain], into: destination, move: false)
        try await until("ordinary copy finishes") { !app.transfers.hasActive }
        try check(thuds == 3 && contents(destination.appending(path: plain.lastPathComponent)) == "fixture",
                  "a non-drag copy stays silent")
        app.transfers.start(items: [(photo, destination)], move: false, fromDrop: true, conflict: .skip)
        try await until("skipped copy drop finishes") { !app.transfers.hasActive }
        try check(thuds == 3, "a drop with no copied items stays silent")

        let systemFile = URL(fileURLWithPath: "/System/Library/CoreServices/SystemVersion.plist")
        if FileDrop.device(systemFile, followLink: false) != FileDrop.device(dir, followLink: true) {
            try check(!FileDrop.sameVolume([systemFile], dir) && !FileDrop.sameVolume([photo, systemFile], dir),
                      "real distinct mounted volumes and mixed sources default to copying")
            let link = dir.appending(path: "system-link")
            try fm.createSymbolicLink(at: link, withDestinationURL: systemFile)
            try check(FileDrop.sameVolume([link], dir), "a dragged symlink belongs to its own volume")
        }
        try check(!FileDrop.sameVolume([dir.appending(path: "missing")], dir), "unknown source volume is not assumed local")
        try check(FileDrop.operation(sameVolume: true, flags: .option, allowed: [.move,.copy]) == .copy &&
                  FileDrop.operation(sameVolume: false, flags: [], allowed: [.move,.copy]) == .copy &&
                  FileDrop.operation(sameVolume: false, flags: .command, allowed: [.move,.copy]) == .move &&
                  FileDrop.operation(sameVolume: false, flags: [], allowed: .move).isEmpty,
                  "volume defaults and modifier overrides honor the drag source's permissions")

        try await iconFileDropTest(root)

        // Optional integration fixture on a disposable mounted volume.
        if let path = ProcessInfo.processInfo.environment["FILETILE_DROP_FIXTURE_VOLUME"] {
            let external = try folder(URL(fileURLWithPath: path), "drop-fixture-" + UUID().uuidString)
            defer { try? fm.removeItem(at: external) }
            let fileURL = try file(external, "other-volume.txt", "keep")
            try check(!FileDrop.sameVolume([fileURL], dir), "integration fixture is on a different volume")
            stage(fileURL)
            fixture.draggingSourceOperationMask = [.move,.copy]
            try check(coordinator.tableView(table, validateDrop: fixture, proposedRow: row, proposedDropOperation: .on) == .copy &&
                      coordinator.tableView(table, acceptDrop: fixture, row: row, dropOperation: .on), "cross-volume folder drop proposes and accepts copy")
            try await until("cross-volume drop finishes") { !app.transfers.hasActive }
            try check(thuds == 4, "cross-volume drag emits one completion sound")
            try check(contents(fileURL) == "keep" && contents(destination.appending(path: fileURL.lastPathComponent)) == "keep",
                      "cross-volume drag copies contents and preserves the original on the other volume")
        }
    }
}
