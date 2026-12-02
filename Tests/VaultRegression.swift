import AppKit

extension Regression {
    static func vaultTests(_ root: URL) async throws {
        let store = VaultLibrary.shared
        let image = root.appending(path: "私人 files.sparsebundle")
        let entry = store.find(image), pass = UUID().uuidString + "密 碼"
        // Never enumerate, unlock or eject arbitrary user images as part of the test.
        defer {
            try? VaultDisk.lock(image)
            store.forget(entry)
        }
        let first = AppModel(), second = AppModel()
        defer { first.stop(); second.stop() }
        try await store.open(VaultPrompt(entry: entry, create: true, pane: first.active), password: pass, gigabytes: 1)
        let opened = first.active.currentURL
        try check(opened.path == entry.mount.path && store.mounted[entry.id]?.first?.path == opened.path, "a real AES encrypted image opens in the requested pane")
        try check(store.find(image).id == entry.id, "opening an existing image reuses its sidebar identity")
        let folder = opened.appending(path: "vault-test-private-directory")
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        let file = folder.appending(path: "vault-test-private-file")
        let content = Data(UUID().uuidString.utf8)
        try content.write(to: file)
        second.active.navigate(to: folder)
        first.active.expanded.insert(folder)
        RecentItems.shared.record(file, directory: false)
        try check(!RecentItems.shared.items.contains(where: { $0.url.path == file.path }), "vault file paths never reach FileTile Recents")
        let snapshot = PaneSnapshot(second.active)
        try check(snapshot.path == fm.homeDirectoryForCurrentUser.path && PaneSnapshot(first.active).expanded.isEmpty, "session snapshots redact vault directories and expansions")
        try check(VaultTransfer.boundary([(file, root)]) == .exporting && VaultTransfer.boundary([(root, folder)]) == .importing, "both directions across the vault boundary are identified")
        let duplicate = folder.appending(path: "verify-copy")
        try content.write(to: duplicate)
        try VaultVerification.check(file, duplicate, control: TransferControl())
        try Data(repeating: 65, count: content.count).write(to: duplicate)
        try check((try? VaultVerification.check(file, duplicate, control: TransferControl())) == nil, "equal-sized files with different bytes fail verification")
        let link = opened.appending(path: "escape")
        try fm.createSymbolicLink(at: link, withDestinationURL: root)
        try check(VaultTransfer.boundary([(duplicate, link)]) == .unavailable, "an outward symlink is never treated as an encrypted destination")
        let source = root.appending(path: "move-fixture")
        try content.write(to: source)
        let engine = TransferEngine(move: true, control: TransferControl(), verifyMove: true) { _ in .init(choice: .stop, applyToAll: false) }
        let failures = await engine.run(items: [(source, folder)])
        try check(failures.isEmpty && !fm.fileExists(atPath: source.path), "verified move commits into the encrypted volume before retiring its source")
        try check(try Data(contentsOf: folder.appending(path: source.lastPathComponent)) == content, "verified import preserves bytes")
        first.pushUndo("ordinary", paths: [source], undo: { nil }, redo: { nil })
        first.pushUndo("private", paths: [file], undo: { nil }, redo: { nil })
        let held = try FileHandle(forUpdating: file)
        defer { try? held.close() }
        do { try await store.lock(entry); try check(false, "busy lock must report failure") }
        catch {
            try check(store.mounted[entry.id] != nil && fm.fileExists(atPath: file.path), "an open file prevents a false locked state")
        }
        try held.close()
        try await store.lock(entry)
        try check(store.mounted[entry.id] == nil && !fm.fileExists(atPath: file.path), "locking actually detaches the image")
        try check(first.active.currentURL.path != opened.path && second.active.currentURL.path != folder.path, "locking leaves vault tabs in both workspaces")
        try check(first.undoSteps.map(\.title) == ["ordinary"], "locking removes only undo steps involving the vault")
        do { _ = try VaultDisk.unlock(image, at: entry.mount, password: "incorrect"); try check(false, "wrong password must be rejected") }
        catch { try check(VaultDisk.matches(try VaultDisk.attached(), image).isEmpty, "a wrong password leaves the image detached") }
        try await store.open(VaultPrompt(entry: entry, create: false, pane: second.active), password: pass, gigabytes: 1)
        try check(try Data(contentsOf: file) == content, "encrypted data survives lock and reopen with the original password")
        try await store.lock(entry)
        // Mount a different, unencrypted test image at the old image path outside FileTile.
        let originalImage = root.appending(path: "original.sparsebundle")
        try fm.moveItem(at: image, to: originalImage)
        func fixtureCommand(_ args: [String]) throws {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil"); process.arguments = args
            process.standardOutput = FileHandle.nullDevice; process.standardError = FileHandle.nullDevice
            try process.run(); process.waitUntilExit()
            if process.terminationStatus != 0 { throw FileOperationSafety.failure("vault fixture failed") }
        }
        try fixtureCommand(["create", "-size", "64m", "-type", "SPARSEBUNDLE", "-layout", "NONE", "-fs", "HFS+", image.path])
        let otherMount = "/Volumes/FileTile-test-" + UUID().uuidString
        try fixtureCommand(["attach", "-nobrowse", "-noautoopen", "-mountpoint", otherMount, image.path])
        defer { if fm.fileExists(atPath: otherMount) { try? fixtureCommand(["detach", otherMount]) } }
        await store.refresh()
        try check(!store.verified && store.mountedOwner(of: URL(fileURLWithPath: otherMount)) == nil, "unencrypted replacement is never treated as an unlocked vault")
        try check((try? VaultDisk.lock(image)) == nil && fm.fileExists(atPath: otherMount), "locking never detaches an unrelated plaintext replacement")
        try fixtureCommand(["detach", otherMount])
        try fm.removeItem(at: image)
        try fm.moveItem(at: originalImage, to: image)
        await store.refresh()
        store.forget(entry)
        try check(fm.fileExists(atPath: image.path) && !store.entries.contains(entry), "removing a sidebar bookmark preserves the image")
    }
}
