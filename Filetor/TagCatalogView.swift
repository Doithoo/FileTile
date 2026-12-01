import SwiftUI

/// The catalog contains tag names, not file URLs. Only opening a tag starts a file query.
struct TagCatalogView: View {
    let pane: PaneModel
    let app: AppModel
    let scale: CGFloat

    var body: some View {
        let store = TagStore.shared
        let tags = store.catalog(matching: pane.filter)
        List(tags) { tag in
            Button {
                app.activate(pane)
                pane.showTag(tag.name)
            } label: {
                HStack(spacing: 10 * scale) {
                    Image(systemName: tag.color == nil ? "circle" : "circle.fill")
                        .foregroundStyle(tag.color.map { Color(nsColor: $0) } ?? .secondary)
                        .font(.system(size: 11 * scale))
                    Text(tag.name).lineLimit(1)
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                }
                .font(.system(size: 13 * scale))
                .padding(.vertical, 3 * scale)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .contextMenu {
                if !store.isStandard(tag.name) {
                    if store.custom.contains(tag.name) {
                        Button(L10n.tr("Remove from Sidebar")) { store.remove(tag.name) }
                    } else {
                        Button(L10n.tr("Add to Sidebar")) { store.add(tag.name) }
                    }
                }
            }
        }
        .listStyle(.plain)
        .task { await store.refreshIndexedNames() }
        .overlay {
            if tags.isEmpty { ContentUnavailableView(L10n.tr("No matching tags"), systemImage: "tag") }
        }
    }
}

struct NewSidebarTagSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var input = ""
    @FocusState private var focused: Bool

    var body: some View {
        let store = TagStore.shared
        let name = TagStore.validName(input)
        let exists = name.flatMap(store.existingName) != nil
        VStack(alignment: .leading, spacing: 12) {
            Text(L10n.tr("New Tag")).font(.headline)
            TextField(L10n.tr("Tag name"), text: $input).focused($focused)
            Text(exists ? L10n.tr("This tag already exists in All Tags.")
                        : L10n.tr("Create a tag now and apply it to files later."))
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button(L10n.tr("Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(L10n.tr("Create")) {
                    guard let name, !exists else { return }
                    store.add(name)
                    dismiss()
                }
                .disabled(name == nil || exists)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20).frame(width: 360)
        .onAppear { focused = true }
    }
}
