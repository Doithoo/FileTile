import Foundation

/// Trash is browsed as a real folder, so selection, previews, tabs and back/forward
/// use the existing pane model. Other disks have their own per-user Trash folders.
enum TrashLocation {
    nonisolated static var home: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash", isDirectory: true)
    }

    nonisolated static func isRoot(_ url: URL) -> Bool {
        let path = url.standardizedFileURL.path
        if path == home.standardizedFileURL.path { return true }
        let parts = url.standardizedFileURL.pathComponents
        return parts.count == 5 && parts[1] == "Volumes" && parts[3] == ".Trashes"
            && parts[4] == String(getuid())
    }

    nonisolated static func contains(_ url: URL) -> Bool { root(containing: url) != nil }

    nonisolated static func root(containing url: URL) -> URL? {
        var current = url.standardizedFileURL
        while current.path != "/" {
            if isRoot(current) { return current }
            current.deleteLastPathComponent()
        }
        return nil
    }

    nonisolated static func isCombined(_ url: URL) -> Bool { url.standardizedFileURL.path == home.path }

    /// Only mounted local volumes and only the current user's directory. Discovery
    /// must not create .Trashes on a disk just because the sidebar was opened.
    nonisolated static func mountedRoots() -> [URL] {
        let volumes = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: [.volumeIsLocalKey],
                                                             options: [.skipHiddenVolumes]) ?? []
        let external = volumes.filter {
            $0.deletingLastPathComponent().path == "/Volumes" &&
            $0.resolvingSymlinksInPath().path == $0.path &&
            (try? $0.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal) == true
        }.map { $0.appendingPathComponent(".Trashes/\(getuid())", isDirectory: true) }
        return [home] + external
    }

    nonisolated static func diskName(_ root: URL) -> String {
        if isCombined(root) { return FileManager.default.displayName(atPath: "/") }
        return root.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent
    }

    nonisolated struct Listing {
        var items: [FileItem] = []
        var roots: [URL] = []
        var issues: [String] = []
        var denied = false
    }

    nonisolated static func read(roots: [URL], hidden: Bool) throws -> Listing {
        var result = Listing(), seen = Set<String>()
        for url in roots {
            try Task.checkCancellation()
            let root = url.standardizedFileURL
            guard seen.insert(root.path).inserted else { continue }
            result.roots.append(root)
            do {
                guard root.resolvingSymlinksInPath().path == root.path else {
                    throw FileOperationSafety.failure(L10n.tr("The Trash path is a symbolic link and cannot be browsed."))
                }
                let name = diskName(root)
                result.items += try PaneModel.readDirectory(root, hidden: hidden).map {
                    var item = $0; item.folder = name; return item
                }
            } catch is CancellationError { throw CancellationError() }
            catch {
                let ns = error as NSError
                if (error as? CocoaError)?.code == .fileReadNoSuchFile || (ns.domain == NSPOSIXErrorDomain && ns.code == Int(ENOENT)) { continue }
                result.issues.append("\(diskName(root)): \(error.localizedDescription)")
                result.denied = result.denied || (error as? CocoaError)?.code == .fileReadNoPermission ||
                    (ns.domain == NSPOSIXErrorDomain && [Int(EPERM), Int(EACCES)].contains(ns.code))
            }
        }
        return result
    }

    nonisolated static func url(on volume: URL) throws -> URL {
        try FileManager.default.url(for: .trashDirectory, in: .userDomainMask,
                                    appropriateFor: volume, create: false)
    }
}

extension AppModel {
    func openTrash(at url: URL = TrashLocation.home) {
        showGoToFolder = false
        showSearchPopup = false
        active.clearSearch(); active.clearTag()
        if active.currentURL.standardizedFileURL == url.standardizedFileURL { active.load() }
        else { active.navigate(to: url) }
    }

    func openTrash(on volume: URL) {
        let pane = active
        showGoToFolder = false
        showSearchPopup = false
        let origin = pane.currentURL
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                Result { try TrashLocation.url(on: volume) }
            }.value
            guard active === pane, pane.currentURL == origin else { return }
            switch result {
            case .success(let url): openTrash(at: url)
            case .failure(let error): alert = L10n.tr("Cannot open Trash on this disk: \(error.localizedDescription)")
            }
        }
    }
}
