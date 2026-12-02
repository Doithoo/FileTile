import AppKit

enum VaultTransfer {
    enum Boundary { case same, importing, exporting, mixed, unavailable }

    static func boundary(_ items: [(src: URL, dstDir: URL)]) -> Boundary {
        var importing = false, exporting = false, unchanged = false
        for item in items {
            let library = VaultLibrary.shared
            let source = library.mountedOwner(of: item.src.deletingLastPathComponent())?.id
                ?? library.owner(of: item.src)?.id
            let dest = library.mountedOwner(of: item.dstDir)?.id
            if dest == nil && library.owner(of: item.dstDir) != nil { return .unavailable }
            if source == dest { unchanged = true }
            else if dest != nil { importing = true } else { exporting = true }
        }
        if (importing && exporting) || ((importing || exporting) && unchanged) { return .mixed }
        return importing ? .importing : exporting ? .exporting : .same
    }

    /// nil means cancel. Exports always leave the encrypted original in place.
    static func confirm(_ boundary: Boundary, move: Bool, allowMove: Bool = true) -> Bool? {
        guard boundary != .same else { return move }
        let alert = NSAlert()
        if boundary == .unavailable {
            alert.messageText = L10n.tr("Choose a folder on the unlocked vault itself.")
            alert.runModal(); return nil
        }
        if boundary == .mixed {
            alert.messageText = L10n.tr("Transfer vault items and ordinary items separately.")
            alert.runModal(); return nil
        }
        if boundary == .importing {
            alert.messageText = L10n.tr("Add to vault?")
            alert.informativeText = L10n.tr("Copy keeps the originals. Move verifies the copies before removing the originals. Existing backups and earlier copies are not erased.")
            alert.addButton(withTitle: L10n.tr("Copy and Keep Originals"))
            if allowMove { alert.addButton(withTitle: L10n.tr("Move into Vault")) }
        } else {
            alert.messageText = L10n.tr("Copy outside the vault?")
            alert.informativeText = L10n.tr("The destination copy will not be protected by this vault.")
            alert.addButton(withTitle: L10n.tr("Copy"))
        }
        alert.addButton(withTitle: L10n.tr("Cancel")).keyEquivalent = "\u{1b}"
        let answer = alert.runModal()
        if answer == .alertFirstButtonReturn { return false }
        if boundary == .importing, allowMove, answer == .alertSecondButtonReturn { return true }
        return nil
    }
}

nonisolated enum VaultVerification {
    /// Compare names, link targets and file bytes; never follow symbolic links or load whole files.
    static func check(_ src: URL, _ dst: URL, control: TransferControl) throws {
        func mismatch() -> NSError { FileOperationSafety.failure(L10n.tr("Verification failed. The source was kept.")) }
        if control.cancelled { throw CancellationError() }
        let fm = FileManager.default
        let a = try fm.attributesOfItem(atPath: src.path)[.type] as? FileAttributeType
        let b = try fm.attributesOfItem(atPath: dst.path)[.type] as? FileAttributeType
        guard a == b else { throw mismatch() }
        switch a {
        case .typeSymbolicLink:
            guard try fm.destinationOfSymbolicLink(atPath: src.path) == fm.destinationOfSymbolicLink(atPath: dst.path) else { throw mismatch() }
        case .typeDirectory:
            let names = try fm.contentsOfDirectory(atPath: src.path)
            guard try Set(names) == Set(fm.contentsOfDirectory(atPath: dst.path)) else { throw mismatch() }
            for name in names { try check(src.appending(path: name), dst.appending(path: name), control: control) }
        case .typeRegular:
            let left = try FileHandle(forReadingFrom: src)
            defer { try? left.close() }
            let right = try FileHandle(forReadingFrom: dst)
            defer { try? right.close() }
            while true {
                if control.cancelled { throw CancellationError() }
                let equalAndDone = try autoreleasepool { () throws -> Bool in
                    let part = try left.read(upToCount: 1024 * 1024) ?? Data()
                    guard try part == (right.read(upToCount: 1024 * 1024) ?? Data()) else { throw mismatch() }
                    return part.isEmpty
                }
                if equalAndDone { break }
            }
        default: throw mismatch()
        }
    }
}
