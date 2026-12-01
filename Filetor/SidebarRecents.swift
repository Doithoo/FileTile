import SwiftUI

struct SidebarRecents: View {
    let app: AppModel
    let scale: CGFloat
    @State private var presented = false

    var body: some View {
        Button { presented.toggle() } label: {
            HStack(spacing: 8 * scale) {
                Image(systemName: "clock").font(.system(size: 12.5 * scale))
                    .foregroundStyle(Color.filetor).frame(width: 20 * scale)
                Text(L10n.tr("Recents")).font(.system(size: 13 * scale))
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8).padding(.vertical, 5 * scale)
            .background(RoundedRectangle(cornerRadius: 7).fill(presented ? Color.primary.opacity(0.09) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("sidebar-recents")
        .toolbarHelp(L10n.tr("Show files and folders recently opened in FileTile"))
        .popover(isPresented: $presented, arrowEdge: .trailing) {
            RecentItemsPopup(app: app, dismiss: { presented = false })
        }
    }
}

private struct RecentItemsPopup: View {
    let app: AppModel
    let dismiss: () -> Void
    private let history = RecentItems.shared
    @State private var error: String?
    @State private var opening: RecentItem?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(L10n.tr("Recents")).font(.headline)
                Spacer()
                if !history.items.isEmpty {
                    Button(L10n.tr("Clear History")) { opening = nil; history.clear(); error = nil }
                        .buttonStyle(.borderless)
                }
            }
            Divider()
            if history.items.isEmpty {
                Text(L10n.tr("Files and folders you open in FileTile appear here."))
                    .foregroundStyle(.secondary).padding(.vertical, 12)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(history.items) { item in
                            Button { error = nil; opening = item } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: item.directory ? "folder" : "doc")
                                        .foregroundStyle(item.directory ? Color.filetor : .secondary)
                                        .frame(width: 20)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.url.lastPathComponent).lineLimit(1)
                                        Text((item.url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath)
                                            .font(.caption).foregroundStyle(.secondary)
                                            .lineLimit(1).truncationMode(.middle)
                                    }
                                    Spacer(minLength: 0)
                                }
                                .padding(.horizontal, 4).frame(height: 38).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain).toolbarHelp(item.path)
                        }
                    }
                }
                .frame(height: CGFloat(min(8, history.items.count)) * 40)
            }
            if let error { Text(error).font(.caption).foregroundStyle(.secondary) }
        }
        .padding(12).frame(width: 335)
        .task(id: opening) {
            guard let item = opening else { return }
            let pane = app.active
            let result = await Task.detached(priority: .userInitiated) {
                Result {
                    let url = item.url
                    let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
                    guard let isDirectory = values.isDirectory else { throw CocoaError(.fileNoSuchFile) }
                    // Preserve explicit Show Package Contents visits; normal package opens launch the app.
                    return isDirectory && (values.isPackage != true || item.directory)
                }
            }.value
            guard !Task.isCancelled else { return }
            opening = nil
            guard app.active === pane else { return }
            switch result {
            case .failure:
                error = unavailable(item)
            case .success(let isDirectory):
                if isDirectory {
                    pane.clearSearch(); pane.clearTag()
                    if pane.currentURL.standardizedFileURL.path == item.path {
                        history.record(item.url, directory: true)
                        pane.load()
                    } else { pane.navigate(to: item.url) }
                    dismiss()
                } else if NSWorkspace.shared.open(item.url) {
                    history.record(item.url, directory: false)
                    dismiss()
                } else { error = unavailable(item) }
            }
        }
    }

    private func unavailable(_ item: RecentItem) -> String {
        L10n.tr("Could not open “\(item.url.lastPathComponent)”. It may have moved or its disk may be disconnected.")
    }
}
