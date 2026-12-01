import SwiftUI
import QuickLookThumbnailing

/// Right-hand info panel: details of the selected item, or of the current folder when nothing is selected.
struct InfoPanel: View {
    let app: AppModel
    @AppStorage("textSize") private var textSize = 1
    @State private var totalSize: Int64?
    @State private var thumbnail: NSImage?

    private var s: CGFloat { UIScale.value(textSize) }

    var body: some View {
        let pane = app.active
        let urls = pane.selection.sorted { $0.path < $1.path }
        ScrollView {
            VStack(alignment: .leading, spacing: 14 * s) {
                if !pane.currentURL.isFileURL && urls.isEmpty { Label(pane.title, systemImage: pane.isRecents ? "clock" : "tag") }
                else if urls.count > 1 {
                    multiple(urls)
                } else {
                    single(urls.first ?? pane.currentURL, isFolderView: urls.isEmpty)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(width: 270 * s)
        .background(Color.primary.opacity(0.025))
        .task(id: urls) {
            thumbnail = nil
            if urls.count == 1, let url = urls.first {
                let request = QLThumbnailGenerator.Request(
                    fileAt: url,
                    size: CGSize(width: 240 * s, height: 220 * s),
                    scale: NSScreen.main?.backingScaleFactor ?? 2,
                    representationTypes: .thumbnail
                )
                let cancel: @MainActor @Sendable () -> Void = { QLThumbnailGenerator.shared.cancel(request) }
                let rep = await withTaskCancellationHandler {
                    try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request)
                } onCancel: { Task { @MainActor in cancel() } }
                if !Task.isCancelled, let rep {
                    thumbnail = rep.nsImage
                }
            }
        }
        .task(id: urls + [pane.currentURL]) {
            totalSize = nil
            guard pane.currentURL.isFileURL || !urls.isEmpty else { return }
            let list = urls.isEmpty ? [pane.currentURL] : urls
            if let size = await Self.selectionSize(list), !Task.isCancelled { totalSize = size }
        }
    }

    nonisolated static func selectionSize(_ urls: [URL], measure: @escaping @Sendable (URL) -> Int64 = { FileTools.size(of: $0) }) async -> Int64? {
        let worker = Task.detached(priority: .userInitiated) {
            var size: Int64 = 0
            for url in urls {
                if Task.isCancelled { break }
                size += measure(url)
            }
            return size
        }
        let size = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
        return Task.isCancelled ? nil : size
    }

    private func single(_ url: URL, isFolderView: Bool) -> some View {
        let item = FileItem(url: url)
        return VStack(alignment: .leading, spacing: 14 * s) {
            HStack {
                Spacer()
                if let thumbnail, !isFolderView {
                    Image(nsImage: thumbnail)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: 238 * s, maxHeight: 220 * s)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .shadow(color: .black.opacity(0.15), radius: 2, y: 1)
                } else {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                        .resizable()
                        .frame(width: 84 * s, height: 84 * s)
                }
                Spacer()
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(url.lastPathComponent.isEmpty ? "/" : url.lastPathComponent)
                    .font(.system(size: 15 * s, weight: .semibold))
                    .textSelection(.enabled)
                if isFolderView {
                    Text(L10n.tr("Current folder")).foregroundStyle(.secondary)
                }
            }
            Divider()
            row(L10n.tr("Kind"), item.kind)
            row(L10n.tr("Size"), sizeText)
            row(L10n.tr("Where"), url.deletingLastPathComponent().path)
            Divider()
            row(L10n.tr("Created"), date(item.created))
            row(L10n.tr("Modified"), date(item.modified))
            row(L10n.tr("Last opened"), date(item.lastOpened))
        }
        .font(.system(size: 12.5 * s))
    }

    private func multiple(_ urls: [URL]) -> some View {
        VStack(alignment: .leading, spacing: 14 * s) {
            Text(L10n.tr("\(urls.count) items selected"))
                .font(.system(size: 15 * s, weight: .semibold))
            Divider()
            row(L10n.tr("Total size"), sizeText)
        }
        .font(.system(size: 12.5 * s))
    }

    private var sizeText: String {
        guard let totalSize else { return L10n.tr("Calculating…") }
        return ByteCountFormatter.string(fromByteCount: totalSize, countStyle: .file)
    }

    private func date(_ d: Date) -> String {
        d == .distantPast ? "--" : d.formatted(date: .abbreviated, time: .shortened)
    }

    private func row(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label).font(.system(size: 11 * s)).foregroundStyle(Color.primary.opacity(0.45))
            Text(value).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
    }
}
