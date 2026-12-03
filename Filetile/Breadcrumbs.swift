import SwiftUI

/// Clickable path above each pane. Tab creation lives in the tab strip.
struct BreadcrumbBar: View {
    let pane: PaneModel
    let app: AppModel
    @AppStorage("textSize") private var textSize = 1
    @State private var contentWidth: CGFloat = 0
    @State private var viewWidth: CGFloat = 0
    @State private var editing = false

    private var s: CGFloat { UIScale.value(textSize) }

    /// Shows the end of a long path, or the start when everything fits. Runs again whenever the pane is resized,
    /// so an offset from an earlier, narrower layout never sticks.
    private func align(_ proxy: ScrollViewProxy) {
        DispatchQueue.main.async {
            if contentWidth <= viewWidth + 0.5 {
                proxy.scrollTo("start", anchor: .leading)
            } else {
                proxy.scrollTo("end", anchor: .trailing)
            }
        }
    }

    /// Mounted volume (under /Volumes) the pane is in, if any. Its crumbs start at the volume, not at the boot disk.
    private var volumeRoot: URL? {
        if let entry = VaultLibrary.shared.owner(of: pane.currentURL) {
            return VaultLibrary.shared.mounted[entry.id]?.first { FileOperationSafety.RelativeRoot($0).relative(pane.currentURL) != nil } ?? entry.mount
        }
        let parts = pane.currentURL.standardizedFileURL.pathComponents
        guard parts.count >= 3, parts[1] == "Volumes" else { return nil }
        let v = URL(filePath: "/Volumes/" + parts[2])
        // The boot disk shows up as a symlink in /Volumes; treat it as the normal root.
        if (try? v.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true { return nil }
        return v
    }

    /// Cloud provider folder (iCloud Drive, Google Drive, ...) the pane is in, if any. Its crumbs start at the provider.
    private var cloudRoot: CloudLocation? { CloudLocation.containing(pane.currentURL) }

    private var rootIcon: String {
        if VaultLibrary.shared.owner(of: pane.currentURL) != nil { return "lock.open" }
        if let c = cloudRoot { return c.icon }
        guard let v = volumeRoot else { return "internaldrive" }
        let local = (try? v.resourceValues(forKeys: [.volumeIsLocalKey]))?.volumeIsLocal ?? true
        return local ? "externaldrive" : "externaldrive.connected.to.line.below"
    }

    private var rootName: String {
        if let entry = VaultLibrary.shared.owner(of: pane.currentURL) { return entry.name }
        if let c = cloudRoot { return c.name }
        return volumeRoot?.lastPathComponent ?? FileManager.default.displayName(atPath: "/")
    }

    private var crumbs: [URL] {
        let base = cloudRoot?.url ?? volumeRoot ?? URL(filePath: "/")
        var list: [URL] = [base]
        var cur = base
        let skip = base.standardizedFileURL.pathComponents.count
        for part in pane.currentURL.standardizedFileURL.pathComponents.dropFirst(skip) {
            cur = cur.appending(path: part)
            list.append(cur)
        }
        return list
    }

    /// Right-click menu of a crumb (folder or disk in the path).
    @ViewBuilder private func crumbMenu(_ url: URL, isRoot: Bool) -> some View {
        let ownGroup = app.groups.first { g in g.tabs.contains { $0 === pane } }
        Button(L10n.tr("Open")) { pane.navigate(to: url) }
        if app.dual {
            Button(L10n.tr("Open in Other Pane")) {
                app.chooseOtherPane(from: pane, title: L10n.tr("Open in Other Pane")) { target in
                    app.groups.first { $0.id == target.id }?.current.navigate(to: url)
                }
            }
        }
        if let ownGroup {
            Button(L10n.tr("Open in New Tab")) { ownGroup.newTab(at: url) }
        }
        Button(L10n.tr("Open in New Window")) { app.openWindow?(url) }
        Divider()
        Button(L10n.tr("Copy Path")) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(url.path, forType: .string)
        }
        Button(L10n.tr("Get Info")) { app.getInfo([url]) }
        Button(L10n.tr("Reveal in Finder")) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        Button(L10n.tr("Open in Terminal")) {
            NSWorkspace.shared.open([url],
                                    withApplicationAt: URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app"),
                                    configuration: NSWorkspace.OpenConfiguration())
        }
        Divider()
        Button(L10n.tr("Add to Favorites")) { app.favorites.insert([url], before: nil) }
        if isRoot, let v = volumeRoot {
            Divider()
            Button(L10n.tr("Eject")) { app.eject(v) }
                .disabled(VolumeEjection.shared.isPending(v))
        }
    }

    private func editPath() {
        app.showGoToFolder = false
        app.showSearchPopup = false
        app.activate(pane)
        DispatchQueue.main.async {
            guard app.active === pane else { return }
            editing = true
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            if pane.currentURL == PaneModel.allTagsURL {
                Button { app.activate(pane); pane.navigate(to: PaneModel.allTagsURL) } label: {
                    Label(L10n.tr("All Tags"), systemImage: "tag")
                }.buttonStyle(.borderless).padding(.leading, 14)
                if let name = pane.tagFilter {
                    Image(systemName: "chevron.right").foregroundStyle(.secondary)
                    Text(name).lineLimit(1)
                }
                Spacer()
            } else if pane.isRecents {
                Label(L10n.tr("Recents"), systemImage: "clock").padding(.leading, 14)
                Spacer()
                Button(L10n.tr("Clear History")) { RecentItems.shared.clear() }
                    .buttonStyle(.borderless).disabled(RecentItems.shared.items.isEmpty)
            } else if pane.combinedTrash {
                Label(L10n.tr("Trash"), systemImage: "trash").padding(.leading, 14)
                Spacer()
            } else if editing {
                AddressBarEditor(pane: pane, app: app, scale: s) { editing = false }
                    .id(pane.currentURL)
            } else {
                breadcrumbs
                // Keep an editing target even when a long path fills the scroll view.
                pathEditingArea(width: 28 * s)
            }
            if let vault = VaultLibrary.shared.owner(of: pane.currentURL) {
                Button { app.lockVault(vault) } label: {
                    Image(systemName: "lock.fill").frame(width: 30 * s, height: 30 * s)
                }.buttonStyle(.borderless).help(L10n.tr("Lock Vault")).accessibilityLabel(L10n.tr("Lock Vault"))
                    .disabled(VaultLibrary.shared.busy)
            }
            Button {
                editing = false
                app.activate(pane)
                DispatchQueue.main.async {
                    guard app.active === pane else { return }
                    app.activateSearch()
                }
            } label: {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(pane.hasSearchFilters ? Color.filetile : Color.secondary)
                    .frame(width: 30 * s, height: 30 * s)
            }
            .buttonStyle(.borderless)
            .help(L10n.tr("Search this folder…"))
            .accessibilityLabel(L10n.tr("Search this folder"))
            .padding(.trailing, 6 * s)
        }
        .font(.system(size: 13 * s))
        .frame(height: 44 * s)
        .onChange(of: pane.currentURL) { _, _ in editing = false }
        .onChange(of: app.active.id) { _, _ in if app.active !== pane { editing = false } }
        .onChange(of: app.showGoToFolder) { _, open in if open { editing = false } }
        .onChange(of: app.showSearchPopup) { _, open in if open { editing = false } }
    }

    private func pathEditingArea(width: CGFloat) -> some View {
        Button(action: editPath) {
            Color.clear
                .frame(width: width, height: 44 * s)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(L10n.tr("Click to edit the full path"))
        .accessibilityLabel(L10n.tr("Edit path"))
    }

    private var breadcrumbs: some View {
            ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 0) {
                Color.clear.frame(width: 0, height: 1).id("start")
                HStack(spacing: 6 * s) {
                    ForEach(Array(crumbs.enumerated()), id: \.offset) { i, url in
                        HStack(spacing: 1) {
                        Button { app.activate(pane); pane.navigate(to: url) } label: {
                            HStack(spacing: 5 * s) {
                                if i == 0 {
                                    Image(systemName: rootIcon)
                                        .font(.system(size: 12 * s))
                                        .foregroundStyle(Color.primary.opacity(0.55))
                                } else {
                                    Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                                        .resizable()
                                        .frame(width: 15 * s, height: 15 * s)
                                }
                                Text(i == 0 ? rootName : url.lastPathComponent)
                                    .font(.system(size: 14 * s))
                                    .lineLimit(1)
                            }
                        }
                        .buttonStyle(.plain)
                        .contextMenu { crumbMenu(url, isRoot: i == 0) }
                        BreadcrumbFoldersButton(app: app, pane: pane, url: url, scale: s)
                        }
                        .id(i)
                    }
                }
                .padding(.horizontal, 14)
                Color.clear.frame(width: 0, height: 1).id("end")
                }
                .background(GeometryReader { g in
                    Color.clear.onChange(of: g.size.width, initial: true) { _, w in contentWidth = w; align(proxy) }
                })
            }
            .background(GeometryReader { g in
                Color.clear.onChange(of: g.size.width, initial: true) { _, w in viewWidth = w; align(proxy) }
            })
            // Soft fade at the left edge, so a long path that scrolls under it never ends hard against the border.
            .mask(
                HStack(spacing: 0) {
                    LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing)
                        .frame(width: 24 * s)
                    Rectangle()
                }
            )
            .onChange(of: pane.currentURL) { _, _ in align(proxy) }
            .overlay(alignment: .trailing) {
                // Only unused space edits the address; folder buttons keep their own actions.
                pathEditingArea(width: max(0, viewWidth - contentWidth))
            }
        }
    }
}

private struct BreadcrumbFoldersButton: View {
    let app: AppModel
    let pane: PaneModel
    let url: URL
    let scale: CGFloat
    @State private var presented = false

    var body: some View {
        Button {
            app.showGoToFolder = false
            app.activate(pane)
            // Let the active-pane update settle before attaching the popover.
            DispatchQueue.main.async {
                guard app.active === pane else { return }
                presented.toggle()
            }
        } label: {
            Image(systemName: "chevron.down")
                .font(.system(size: 9 * scale, weight: .semibold))
                .foregroundStyle(presented ? Color.filetile : Color.secondary)
                .frame(width: 23 * scale, height: 28 * scale)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .help(L10n.tr("Browse subfolders of ") + (url.path == "/" ? "/" : url.lastPathComponent))
        .accessibilityLabel(L10n.tr("Browse subfolders of ") + url.lastPathComponent)
        .accessibilityIdentifier("breadcrumb-folders:" + url.path)
        .popover(isPresented: $presented, arrowEdge: .bottom) {
            GoToFolderPopup(app: app, pane: pane, initialURL: url, showsPlaces: false).id(url)
        }
        .onChange(of: pane.currentURL) { _, _ in presented = false }
        .onChange(of: app.showGoToFolder) { _, open in if open { presented = false } }
    }
}


/// iCloud Drive and cloud provider folders with friendly names. One provider with one account is just "Google Drive";
/// with several accounts the account is added, e.g. "Google Drive (name@example.com)".
struct CloudLocation {
    let name: String
    let icon: String
    let url: URL

    static func all() -> [CloudLocation] {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        var out: [CloudLocation] = []
        let icloud = home.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs")
        if fm.fileExists(atPath: icloud.path) { out.append(CloudLocation(name: "iCloud Drive", icon: "icloud", url: icloud)) }
        let storage = home.appendingPathComponent("Library/CloudStorage")
        let dirs = (try? fm.contentsOfDirectory(at: storage, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        for url in dirs.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let n = url.lastPathComponent
            let (provider, account): (String, String) = {
                if n.hasPrefix("GoogleDrive-") { return ("Google Drive", String(n.dropFirst("GoogleDrive-".count))) }
                if n.hasPrefix("OneDrive-") { return ("OneDrive", String(n.dropFirst("OneDrive-".count))) }
                if n.hasPrefix("Dropbox") { return ("Dropbox", "") }
                return (n, "")
            }()
            let same = dirs.filter { $0.lastPathComponent.hasPrefix(n.split(separator: "-").first.map(String.init) ?? n) }.count
            let name = (same > 1 && !account.isEmpty) ? "\(provider) (\(account))" : provider
            out.append(CloudLocation(name: name, icon: "cloud", url: url))
        }
        return out
    }

    /// The provider folder that contains the given location, if any.
    static func containing(_ location: URL) -> CloudLocation? {
        let path = location.standardizedFileURL.path
        guard path.contains("/Library/CloudStorage/") || path.contains("/Library/Mobile Documents/com~apple~CloudDocs") else { return nil }
        return all().first { path == $0.url.standardizedFileURL.path || path.hasPrefix($0.url.standardizedFileURL.path + "/") }
    }

    /// Title of a folder: the provider name for a cloud provider's own folder, otherwise the folder name.
    static func title(for url: URL) -> String {
        let last = url.lastPathComponent
        guard last.hasPrefix("GoogleDrive-") || last.hasPrefix("OneDrive-") || last.hasPrefix("Dropbox") || last == "com~apple~CloudDocs",
              let c = containing(url), c.url.standardizedFileURL.path == url.standardizedFileURL.path else {
            return (last.isEmpty || last == "/") ? FileManager.default.displayName(atPath: "/") : last
        }
        return c.name
    }
}
