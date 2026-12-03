import Foundation
import Darwin

/// Shared filesystem rules for list, tree, search and drag selections.
nonisolated enum FileOperationSafety {
    /// Lexical path relative to a standardized enumeration root, including "/" itself.
    struct RelativeRoot {
        private let path: String
        private let prefix: String

        init(_ root: URL) {
            path = root.standardizedFileURL.path
            prefix = path == "/" ? "/" : path + "/"
        }

        func relative(_ url: URL) -> String? {
            let full = url.standardizedFileURL.path
            if full == path { return "" }
            guard let match = full.range(of: prefix, options: [.anchored, .literal]) else { return nil }
            return String(full[match.upperBound...])
        }
    }

    static func validName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.contains("\0")
    }
    static func failure(_ message: String) -> NSError {
        NSError(domain: "Filetile", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }

    static func exists(_ url: URL) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: url.path)) != nil
    }

    static func sameItem(_ a: URL, _ b: URL) -> Bool {
        var sa = stat(), sb = stat()
        return lstat(a.path, &sa) == 0 && lstat(b.path, &sb) == 0
            && sa.st_dev == sb.st_dev && sa.st_ino == sb.st_ino
    }

    /// Includes equality, resolves directory aliases, and respects component boundaries.
    static func contains(_ parent: URL, _ child: URL) -> Bool {
        let root = parent.resolvingSymlinksInPath().standardizedFileURL
        var path = child.resolvingSymlinksInPath().standardizedFileURL.path
        while true {
            if path == root.path || sameItem(root, URL(fileURLWithPath: path)) { return true }
            guard path != "/", !path.isEmpty else { return false }
            let next = (path as NSString).deletingLastPathComponent
            guard next != path else { return false }
            path = next
        }
    }

    /// A selected directory already includes its selected descendants. Symlinks are leaves.
    static func topLevel(_ urls: [URL]) -> [URL] {
        var seen = Set<String>()
        let sorted = urls.filter { seen.insert($0.standardizedFileURL.path).inserted }.sorted {
            if $0.pathComponents.count != $1.pathComponents.count { return $0.pathComponents.count < $1.pathComponents.count }
            return $0.path < $1.path
        }
        guard sorted.count > 1 else { return sorted }
        // Ordinary selections in a single folder contain siblings only. No disk
        // lookups are needed to rule out overlap. Root is its own parent.
        let parent = sorted[0].deletingLastPathComponent().path
        if !parent.isEmpty && sorted.allSatisfy({
            $0.isFileURL && $0.path != "/" && $0.lastPathComponent != "." && $0.lastPathComponent != ".."
                && $0.deletingLastPathComponent().path == parent
        }) { return sorted }
        var result: [URL] = []
        // Only actual directories can cover later selections. A sync made of
        // regular files should not re-read every preceding file for each row.
        var directories: [URL] = []
        for url in sorted {
            if !directories.isEmpty {
                let parent = url.deletingLastPathComponent()
                if directories.contains(where: { contains($0, parent) }) { continue }
            }
            result.append(url)
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            if values?.isDirectory == true && values?.isSymbolicLink != true { directories.append(url) }
        }
        return result
    }
}

/// Once the destination is complete, atomically remove the source name before
/// recursive cleanup. A partial remove must never look like an intact source.
nonisolated enum SourceRetirement {
    static func run(_ source: URL, remove: (URL) throws -> Void = { try FileManager.default.removeItem(at: $0) }) throws -> URL? {
        let staging = source.deletingLastPathComponent().appending(path: ".filetile-moved-\(UUID().uuidString)")
        try FileManager.default.moveItem(at: source, to: staging)
        do { try remove(staging); return nil }
        catch { return staging }
    }
}

/// A reversible two-phase rename. Each failure restores every name already changed.
nonisolated enum RenameTransaction {
    typealias Move = (from: URL, to: URL)

    /// Check the same destinations for preview, execution, undo and redo. Look up
    /// selected entries by directory and name (two hard links are distinct entries).
    static func validate(_ moves: [Move]) throws {
        guard !moves.isEmpty else { return }
        var caseSensitive: [String: Bool] = [:]
        func key(_ url: URL) -> String {
            let parent = url.deletingLastPathComponent().standardizedFileURL
            let path = parent.path
            let sensitive = caseSensitive[path] ?? ((try? parent.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]))?.volumeSupportsCaseSensitiveNames ?? true)
            caseSensitive[path] = sensitive
            return path + "/" + (sensitive ? url.lastPathComponent : url.lastPathComponent.folding(options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX")))
        }
        let sources = Set(moves.map { key($0.from) })
        guard sources.count == moves.count else { throw FileOperationSafety.failure(L10n.tr("A file was selected more than once.")) }
        var destinations = Set<String>()
        for m in moves {
            let name = m.to.lastPathComponent
            guard FileOperationSafety.validName(name), m.from.deletingLastPathComponent().standardizedFileURL.path == m.to.deletingLastPathComponent().standardizedFileURL.path else {
                throw FileOperationSafety.failure(L10n.tr("Invalid file name."))
            }
            let dest = key(m.to)
            guard destinations.insert(dest).inserted else {
                throw FileOperationSafety.failure(L10n.tr("Two files would get the same name."))
            }
            if !sources.contains(dest), FileOperationSafety.exists(m.to) {
                throw FileOperationSafety.failure(L10n.tr("\"\(name)\" already exists."))
            }
        }
        if caseSensitive.count > 1, FileOperationSafety.topLevel(moves.map(\.from)).count != moves.count {
            throw FileOperationSafety.failure(L10n.tr("Rename folders and their contents separately."))
        }
    }

    static func run(_ moves: [Move], move: (URL, URL) throws -> Void = { try FileManager.default.moveItem(at: $0, to: $1) }) throws {
        try validate(moves)
        var staged: [(original: URL, temporary: URL, final: URL)] = []
        var committed = 0
        do {
            for m in moves {
                let tmp = m.from.deletingLastPathComponent().appending(path: ".filetile-rename-\(UUID().uuidString)")
                try move(m.from, tmp)
                staged.append((m.from, tmp, m.to))
            }
            for entry in staged {
                try move(entry.temporary, entry.final)
                committed += 1
            }
        } catch {
            let originalError = error.localizedDescription
            var recovery: [String] = []
            // Move finals back to their temporary names first, so swaps can roll back too.
            for entry in staged.prefix(committed).reversed() {
                do { try move(entry.final, entry.temporary) }
                catch { recovery.append("\(entry.final.path): \(error.localizedDescription)") }
            }
            for entry in staged.reversed() where FileOperationSafety.exists(entry.temporary) {
                do { try move(entry.temporary, entry.original) }
                catch { recovery.append(L10n.tr("Recover \(entry.temporary.path) to \(entry.original.path): \(error.localizedDescription)")) }
            }
            throw FileOperationSafety.failure(originalError + (recovery.isEmpty ? L10n.tr("\nOriginal names restored.") : L10n.tr("\nRecovery needed:\n") + recovery.joined(separator: "\n")))
        }
    }
}
