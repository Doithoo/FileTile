import Foundation

extension Regression {
    static func trashFeedbackTests(_ base: URL) async throws {
        let dir = try folder(base, "trash-feedback").resolvingSymlinksInPath()
        let a = try file(dir, "a.txt"), b = try file(dir, "b.txt"), c = try file(dir, "c.txt")
        let app = AppModel(), pane = app.active
        defer { app.stop() }
        pane.navigate(to: dir)
        try await until("fixture rows loaded") { pane.sortedItems.count == 3 && !pane.loading }
        var sounds = 0
        app.playTrashSound = { if $0 == .moveToTrash { sounds += 1 } }
        guard let trash = ToolCatalog.buttons.first(where: { $0.id == "trash" }) else {
            throw FileOperationSafety.failure("Missing Trash toolbar button")
        }
        func remove(_ selected: Set<URL>, expect: Set<URL>, count: Int) async throws {
            pane.selection = selected
            trash.run(app)
            try await until("toolbar Trash and directory refresh") { app.backgroundWrites == 0 && !pane.loading }
            try check(pane.selection == expect && selected.allSatisfy { !FileOperationSafety.exists($0) },
                      "toolbar Trash selects the visible neighbor for \(selected.map(\.lastPathComponent).sorted())")
            try check(sounds == count, "successful Trash operation plays exactly one sound")
        }

        try await remove([b], expect: [c], count: 1)
        try await remove([c], expect: [a], count: 2)
        try await remove([a], expect: [], count: 3)
        for _ in 0..<3 {
            app.undo()
            try await until("restore Trash fixture") { !app.historyBusy && !pane.loading }
        }
        try check(pane.items.count == 3 && sounds == 3, "undo restores fixtures without playing Trash feedback")

        pane.sortOrder = [KeyPathComparator(\FileItem.name, order: .reverse)]
        try await remove([c, b], expect: [a], count: 4)
        app.undo()
        try await until("restore batch") { !app.historyBusy && !pane.loading }

        let folderURL = try folder(dir, "branch")
        _ = try file(folderURL, "child")
        pane.reloadKeepingSelection()
        try await until("parent listed") { !pane.loading }
        let branch = pane.sortedItems.first { $0.name == "branch" }!.url
        pane.expand(branch)
        try await until("expanded rows") { pane.sortedItems.contains { $0.name == "child" } }
        pane.selection = [branch]
        let snapshot = TrashSelection(pane, targets: [branch])
        pane.selection = [] // A watcher removed the old selection before the operation completed.
        snapshot?.apply(to: pane, moved: [branch])
        try check(pane.selection == [c], "removing an expanded folder skips its descendants in reverse display order")
        pane.selection = [a]
        snapshot?.apply(to: pane, moved: [branch])
        try check(pane.selection == [a], "a slow Trash operation preserves a newer selection")

        app.trash([dir.appending(path: "nonexistent")], from: pane)
        try await until("failed Trash finishes") { app.backgroundWrites == 0 && !pane.loading }
        try check(app.alert != nil && sounds == 4 && pane.selection == [a],
                  "a failed Trash operation leaves selection and sound unchanged")
    }
}
