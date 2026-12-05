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
                    TagColorMenu(name: tag.name)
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

struct TagColorMenu: View {
    let name: String

    var body: some View {
        let store = TagStore.shared
        Menu(L10n.tr("Tag Color")) {
            Picker(L10n.tr("Tag Color"), selection: Binding(get: { store.colorIndex(for: name) },
                                                            set: { store.setColor($0, for: name) })) {
                TagColorOptions()
            }.pickerStyle(.inline)
        }
    }
}

private struct TagColorOptions: View {
    var body: some View {
        ForEach([0] + TagStore.order, id: \.self) { index in
            Label {
                Text(TagStore.colorTitle(index))
            } icon: {
                Image(systemName: index == 0 ? "circle" : "circle.fill")
                    .foregroundStyle(TagStore.swatch(index).map { Color(nsColor: $0) } ?? .secondary)
            }.tag(index)
        }
    }
}

struct NewSidebarTagSheet: View {
    var onApply: ((String) -> Void)? = nil
    @State private var colorIndex = 0
    @Environment(\.dismiss) private var dismiss
    @State private var input = ""
    @FocusState private var focused: Bool

    var body: some View {
        let store = TagStore.shared
        let name = TagStore.validName(input)
        let existing = name.flatMap(store.existingName)
        let exists = existing != nil
        VStack(alignment: .leading, spacing: 12) {
            Text(L10n.tr("New Tag")).font(.headline)
            TextField(L10n.tr("Tag name"), text: $input).focused($focused)
            Picker(L10n.tr("Tag Color"), selection: exists ? .constant(store.colorIndex(for: existing!)) : $colorIndex) {
                TagColorOptions()
            }.disabled(exists)
            Text(exists ? (onApply == nil ? L10n.tr("This tag already exists in All Tags.") : L10n.tr("Apply the existing tag to the selection."))
                        : (onApply == nil ? L10n.tr("Create a tag now and apply it to files later.") : L10n.tr("Create and apply this tag to the selection.")))
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button(L10n.tr("Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(onApply == nil ? L10n.tr("Create") : L10n.tr("Add")) {
                    guard let name else { return }
                    let canonical = existing ?? name
                    store.add(canonical)
                    if !exists { store.setColor(colorIndex, for: canonical) }
                    onApply?(canonical)
                    dismiss()
                }
                .disabled(name == nil || (exists && onApply == nil))
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20).frame(width: 360)
        .onAppear { focused = true }
    }
}
