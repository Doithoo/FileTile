import SwiftUI

/// The catalog contains tag names, not file URLs. Only opening a tag starts a file query.
struct TagCatalogView: View {
    let pane: PaneModel
    let app: AppModel
    let scale: CGFloat

    @State private var editingTag: TagInfo?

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
                    Button(L10n.tr("Tag Color…")) { editingTag = tag }
                    if !store.custom.contains(tag.name) {
                        Button(L10n.tr("Add to Sidebar")) { store.add(tag.name) }
                    }
                    Button(L10n.tr("Delete Tag…"), role: .destructive) { app.pendingTagDeletion = tag.name }
                }
            }
        }
        .sheet(item: $editingTag) { EditTagColorSheet(tag: $0) }
        .listStyle(.plain)
        .task { await store.refreshIndexedNames() }
        .overlay {
            if tags.isEmpty { ContentUnavailableView(L10n.tr("No matching tags"), systemImage: "tag") }
        }
    }
}

/// The text is the edit buffer: incomplete hex values never overwrite a saved colour.
private struct TagColorEditor: View {
    @Binding var hex: String
    private var rgb: TagRGB? { TagRGB(hex: hex) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L10n.tr("Tag Color"))
            HStack(spacing: 5) {
                ForEach([0] + TagStore.order, id: \.self) { index in
                    let color = TagStore.swatch(index)
                    let choice = color.flatMap(TagRGB.init)
                    let selected = rgb == choice && (choice != nil || hex.isEmpty)
                    Button { hex = choice?.hex ?? "" } label: {
                        ZStack {
                            Circle().strokeBorder(selected ? Color.primary : .clear, lineWidth: 1.5)
                            Circle().fill(color.map(Color.init(nsColor:)) ?? .clear)
                                .overlay(Circle().strokeBorder(.secondary.opacity(0.5), lineWidth: 1)).padding(3)
                            if index == 0 { Image(systemName: "line.diagonal").font(.caption2) }
                        }.frame(width: 24, height: 24).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).help(TagStore.colorTitle(index))
                    .accessibilityLabel(TagStore.colorTitle(index))
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            HStack {
                ColorPicker(L10n.tr("Custom Color"), selection: Binding(
                    get: { Color(nsColor: rgb?.color ?? .systemBlue) },
                    set: { if let choice = TagRGB(NSColor($0)) { hex = choice.hex } }
                ), supportsOpacity: false)
                Spacer()
                TextField("#RRGGBB", text: $hex).font(.system(.body, design: .monospaced))
                    .frame(width: 98).accessibilityLabel(L10n.tr("Hex color"))
            }
            if !hex.isEmpty && rgb == nil {
                Text(L10n.tr("Enter six hex digits, for example #28A58D."))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

struct EditTagColorSheet: View {
    let tag: TagInfo
    @State private var hex: String
    @Environment(\.dismiss) private var dismiss

    init(tag: TagInfo) {
        self.tag = tag
        _hex = State(initialValue: tag.color.flatMap(TagRGB.init)?.hex ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(tag.name).font(.headline).lineLimit(2)
            TagColorEditor(hex: $hex)
            HStack {
                Spacer()
                Button(L10n.tr("Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(L10n.tr("Save")) {
                    TagStore.shared.setColor(TagRGB(hex: hex), for: tag.name)
                    dismiss()
                }.keyboardShortcut(.defaultAction).disabled(!hex.isEmpty && TagRGB(hex: hex) == nil)
            }
        }.padding(20).frame(width: 360)
    }
}

struct NewSidebarTagSheet: View {
    var onApply: ((String) -> Void)? = nil
    @State private var hex = ""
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
            if let existing {
                TagColorEditor(hex: .constant(store.color(for: existing).flatMap(TagRGB.init)?.hex ?? "")).disabled(true)
            } else {
                TagColorEditor(hex: $hex)
            }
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
                    if !exists { store.setColor(TagRGB(hex: hex), for: canonical) }
                    onApply?(canonical)
                    dismiss()
                }
                .disabled(name == nil || (name.map(store.isCleaning) ?? false) || (exists && onApply == nil) || (!exists && !hex.isEmpty && TagRGB(hex: hex) == nil))
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20).frame(width: 360)
        .onAppear { focused = true }
    }
}
