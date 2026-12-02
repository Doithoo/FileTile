import AppKit

extension Regression {
    static func archiveDropTests(_ root: URL) async throws {
        let originals = try folder(root, "archive-drop-originals"), output = try folder(root, "archive-drop-target")
        let sources = try folder(root, "archive-drop-sources")
        let old = try file(originals, "保留.txt", "old contents")
        let note = try file(originals, "-晚到.txt", "late contents")
        let nested = try folder(sources, "补充资料")
        let child = try file(nested, "child.txt", "nested contents")
        _ = try folder(nested, "empty")

        try check(FileTools.run("/usr/bin/xattr", ["-w", "com.filetile.test", "metadata", old.path]) == nil, "create a file with Mac metadata")
        for format in ArchiveOutputFormat.allCases {
            let packed = ArchiveOperations.compress([old], in: output, format: format, control: TransferControl())
            guard let archive = packed.outputs.first else { throw FileOperationSafety.failure(packed.failures.joined()) }
            try ArchiveAddition.run([note, nested, child], into: archive, control: TransferControl())
            let result = try folder(root, "unpack-drop-" + format.suffix)
            let unpacked = ArchiveOperations.extract([archive], in: result, control: TransferControl())
            guard !unpacked.outputs.isEmpty else { throw FileOperationSafety.failure(unpacked.failures.joined()) }
            try check(contents(result.appending(path: "保留.txt")) == "old contents"
                      && contents(result.appending(path: "-晚到.txt")) == "late contents"
                      && contents(result.appending(path: "补充资料/child.txt")) == "nested contents"
                      && FileTools.exists(result.appending(path: "补充资料/empty"))
                      && contents(child) == "nested contents" && contents(note) == "late contents",
                      "\(format.rawValue) adds files from separate folders, including an entire tree, and keeps originals")

            if format == .zip {
                let meta = extractedAttribute(result.appending(path: "保留.txt"))
                try check(meta, "adding to a ZIP preserves the original member’s extended metadata")
            }
            let saved = try Data(contentsOf: archive)
            func mustReject(_ items: [URL], _ control: TransferControl = TransferControl()) throws {
                do { try ArchiveAddition.run(items, into: archive, control: control) }
                catch { try check(try Data(contentsOf: archive) == saved, "rejected edit leaves \(format.rawValue) byte-for-byte unchanged"); return }
                throw FileOperationSafety.failure("Unexpected archive change: " + archive.path)
            }
            try mustReject([note]); try mustReject([archive]); try mustReject([output])
            let control = TransferControl(); control.cancelled = true; try mustReject([note], control)
        }
        let encrypted = output.appending(path: "locked.zip")
        try check(FileTools.run("/usr/bin/zip", ["-q", "-P", "fixture", encrypted.path, old.lastPathComponent], cwd: originals) == nil,
                  "create a password-protected archive")
        let originalBytes = try Data(contentsOf: encrypted)
        do { try ArchiveAddition.run([note], into: encrypted, control: TransferControl()); throw UnexpectedArchiveSuccess() }
        catch is UnexpectedArchiveSuccess { throw FileOperationSafety.failure("encrypted archive was edited") }
        catch { try check(try Data(contentsOf: encrypted) == originalBytes, "encrypted ZIP remains unchanged") }

        let app = AppModel(), pane = app.active
        defer { app.stop() }
        let archive = output.appending(path: old.lastPathComponent + ".zip")
        let extra = try file(sources, "extra.txt", "dragged")
        pane.navigate(to: output)
        try await until("archive row loads") { !pane.loading }
        let model = FileTableView(pane: pane, app: app, items: pane.sortedItems, selection: [], sortOrder: pane.sortOrder, scale: 1, striped: false, compact: false)
        let coordinator = model.makeCoordinator(), table = NSTableView()
        coordinator.items = pane.sortedItems
        let row = coordinator.items.firstIndex { $0.url.path == archive.path }!
        let fixture = PaneDraggingFixture()
        defer { fixture.draggingPasteboard.releaseGlobally() }
        fixture.draggingPasteboard.writeObjects([extra as NSURL])
        var sounds = 0
        app.transfers.playTransferSound = { sounds += 1 }
        fixture.draggingSourceOperationMask = .move
        try check(coordinator.tableView(table, validateDrop: fixture, proposedRow: row, proposedDropOperation: .on).isEmpty,
                  "a move-only source cannot lose its original to an archive drop")
        fixture.draggingSourceOperationMask = [.copy, .move]
        try check(coordinator.tableView(table, validateDrop: fixture, proposedRow: row, proposedDropOperation: .on) == .copy
                  && coordinator.tableView(table, acceptDrop: fixture, row: row, dropOperation: .on),
                  "same-volume archive row negotiates a copy and accepts it")
        try await until("archive drop completes") { !app.transfers.hasActive }
        try check(sounds == 1 && contents(extra) == "dragged" && !FileTools.exists(output.appending(path: extra.lastPathComponent))
                  && (try ZipPreviewReader.read(archive).entries.contains { $0.path == extra.lastPathComponent }),
                  "list drop updates the archive, not its parent, and plays the transfer sound once")
        try check(app.undoTitle?.contains(archive.lastPathComponent) == true, "drop undo identifies its archive")
        app.undoFileOperation(ifCurrent: app.undoSteps.last?.id)
        try await until("undo drop completes") { !app.historyBusy }
        try check(!(try ZipPreviewReader.read(archive).entries.contains { $0.path == extra.lastPathComponent }), "context undo reverses the drag")
        app.redo()
        try await until("redo drop completes") { !app.historyBusy }
        let listing = try ArchiveContents.list(archive, control: TransferControl())
        try await app.removeArchiveMembers([extra.lastPathComponent], from: archive, reviewed: listing.stamp)
        try check(app.undoTitle?.contains("Remove") == true && !(try ZipPreviewReader.read(archive).entries.contains { $0.path == extra.lastPathComponent }), "manager records one removal in pane history")
        app.undoFileOperation(ifCurrent: app.undoSteps.last?.id)
        try await until("undo manager completes") { !app.historyBusy }
        let grid = IconFileDropView(frame: CGRect(x: 0, y: 0, width: 200, height: 100))
        grid.app = app; grid.pane = pane
        grid.targets = [.archive(archive): grid.bounds]
        fixture.draggingLocation = CGPoint(x: 20, y: 20)
        let before = try Data(contentsOf: archive)
        try check(grid.draggingEntered(fixture) == .copy && grid.performDragOperation(fixture), "icon hover and drop route to the archive")
        try await until("conflicting icon drop ends") { !app.transfers.hasActive }
        try check(app.alert != nil && sounds == 1 && (try Data(contentsOf: archive)) == before, "a conflicting icon drop shows an error with no extra sound")
    }

    private static func extractedAttribute(_ url: URL) -> Bool {
        FileTools.run("/usr/bin/xattr", ["-p", "com.filetile.test", url.path]) == nil
    }

    private struct UnexpectedArchiveSuccess: Error {}
}
