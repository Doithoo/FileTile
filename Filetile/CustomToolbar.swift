import SwiftUI
import AppKit

// MARK: - Window drag area (the window has no title bar, the toolbar moves it)

private final class DragNSView: NSView {
    override var mouseDownCanMoveWindow: Bool { true }
}

struct WindowDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { DragNSView() }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

// MARK: - Button style

private struct ToolButtonBody: View {
    let configuration: ButtonStyle.Configuration
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        configuration.label
            .opacity(isEnabled ? (configuration.isPressed ? 0.6 : 1) : 0.35)
            .contentShape(Rectangle())
    }
}

/// Back and Forward halves: the glyph and half of the capsule turn blue while pressed.
private struct NavHalfStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(configuration.isPressed ? AnyShapeStyle(Color.filetile) : AnyShapeStyle(Color.primary.opacity(0.6)))
            .background(configuration.isPressed ? Color.filetile.opacity(0.18) : Color.clear)
            .opacity(isEnabled ? 1 : 0.35)
    }
}

struct ToolButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        ToolButtonBody(configuration: configuration)
    }
}

// MARK: - Toolbar

struct CustomToolbar: View {
    let app: AppModel
    @AppStorage("textSize") private var textSize = 1

    private var model: ToolbarModel { app.toolbarModel }
    private var s: CGFloat { UIScale.value(textSize) }

    private var buttonWidth: CGFloat { (model.showLabels ? 62 : 44) * s }

    private func width(_ kind: String) -> CGFloat {
        switch kind {
        case "backfwd": return 100 * s
        case "title": return 190 * s
        case "search": return 180 * s
        case "view": return 84 * s
        case "space": return 18 * s
        case "flex": return 0
        default: return buttonWidth
        }
    }

    private func split(available: CGFloat) -> (visible: [ToolbarEntry], hidden: [ToolbarEntry]) {
        let entries = model.entries
        var used: CGFloat = 0
        var visible: [ToolbarEntry] = []
        var index = 0
        for e in entries {
            let w = width(e.kind) + 6
            if used + w > available { break }
            used += w
            visible.append(e)
            index += 1
        }
        return (visible, Array(entries[index...]))
    }

    var body: some View {
        GeometryReader { geo in
            let transfersWidth: CGFloat = app.transfers.hasActive ? 70 * s : 0
            // Reserve the trailing panel control before fitting movable items.
            let base = geo.size.width - 28 - transfersWidth - 41 * s - 6
            let first = split(available: base)
            let parts = first.hidden.isEmpty ? first : split(available: base - 40 * s)
            let hiddenButtons = parts.hidden.filter { !["flex", "space", "title"].contains($0.kind) }

            HStack(alignment: .center, spacing: 6) {
                if model.entries.isEmpty {
                    Spacer(minLength: 0)
                    Button(L10n.tr("Customize Toolbar…")) { app.showCustomize = true }
                    Button(L10n.tr("Restore Defaults")) { model.restoreDefaults() }
                }
                ForEach(parts.visible) { entry in
                    entryView(entry)
                }
                if !parts.visible.contains(where: { $0.kind == "flex" }) { Spacer(minLength: 0) }
                if !hiddenButtons.isEmpty {
                    Menu {
                        ForEach(hiddenButtons) { entry in
                            overflowItem(entry)
                        }
                    } label: {
                        Image(systemName: "chevron.right.2")
                            .font(.system(size: 16 * s, weight: .light))
                            .foregroundStyle(Color.primary.opacity(0.6))
                            .frame(width: 32 * s, height: 30 * s)
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .frame(width: 36 * s)
                    .toolbarHelp(L10n.tr("More Toolbar Actions"))
                    .modifier(FolderNavigationPopover(app: app,
                        enabled: model.contains("goTo") && !parts.visible.contains { $0.kind == "goTo" }))
                }
                if app.transfers.hasActive {
                    TransferButton(app: app, showLabel: model.showLabels)
                }
                HStack(spacing: 8 * s) {
                    Divider().frame(height: 24 * s)
                    Button { app.showInfo.toggle() } label: {
                        VStack(spacing: 3) {
                            Image(systemName: "sidebar.right")
                                .font(.system(size: 16 * s, weight: .regular))
                                .frame(width: 32 * s, height: 30 * s)
                                .background(app.showInfo ? Color.filetile.opacity(0.12) : .clear,
                                            in: RoundedRectangle(cornerRadius: 6))
                            if model.showLabels {
                                Text(" ").font(.system(size: 10.5 * s)).hidden()
                            }
                        }
                        .foregroundStyle(app.showInfo ? Color.filetile : Color.primary.opacity(0.6))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(ToolButtonStyle())
                    .toolbarHelp(app.showInfo ? L10n.tr("Hide Info Panel") : L10n.tr("Show Info Panel"))
                    .accessibilityLabel(L10n.tr("Info Panel"))
                    .accessibilityValue(app.showInfo ? L10n.tr("Shown") : L10n.tr("Hidden"))
                    .accessibilityIdentifier("toolbar-info-panel")
                }
            }
            .padding(.horizontal, 14)
            .frame(width: geo.size.width, height: geo.size.height, alignment: .center)
        }
        .frame(height: 64 * s)
        .focusEffectDisabled()
        .background(WindowDragArea())
        .background(Color(nsColor: .windowBackgroundColor))
        .modifier(FolderNavigationPopover(app: app, enabled: !model.contains("goTo")))
        .contextMenu {
            Button(L10n.tr("Customize Toolbar…")) { app.showCustomize = true }
            Button(model.showLabels ? L10n.tr("Icon Only") : L10n.tr("Icon and Text")) {
                model.showLabels.toggle()
                model.save()
            }
        }
    }

    @ViewBuilder
    private func overflowItem(_ entry: ToolbarEntry) -> some View {
        if entry.kind == "backfwd" {
            Button(L10n.tr("Back")) { app.active.goBack() }.disabled(!app.active.canGoBack)
            Button(L10n.tr("Forward")) { app.active.goForward() }.disabled(!app.active.canGoForward)
        } else if entry.kind == "convert" {
            Menu(L10n.tr("Convert To")) { conversionButtons }
                .disabled(ImageOutputFormat.choices(for: app.active.selection).isEmpty)
        } else if entry.kind == "search" {
            Button(L10n.tr("Search…")) { app.activateSearch() }
        } else if entry.kind == "view" {
            Menu(L10n.tr("View")) {
                Button(L10n.tr("As List")) { app.active.viewMode = 0 }
                Button(L10n.tr("As Icons")) { app.active.viewMode = 1 }
            }
        } else if let def = ToolCatalog.def(entry.kind) {
            Button(actionTitle(def)) { def.run(app) }
                .disabled(isDisabled(def))
        }
    }

    private var conversionButtons: some View {
        ImageFormatButtons(urls: app.active.selection) { app.convertImages(app.active.selection, to: $0) }
    }

    private func actionTitle(_ def: ToolDef) -> String {
        def.id == "expandAll" && app.active.expandingAll ? L10n.tr("Stop Expanding") : def.title
    }

    private func isDisabled(_ def: ToolDef) -> Bool {
        (def.needsSelection && app.active.selection.isEmpty) || (def.needsDual && !app.dual) || !(def.isEnabled?(app) ?? true)
    }

    @ViewBuilder
    private func entryView(_ entry: ToolbarEntry) -> some View {
        switch entry.kind {
        case "convert":
            Menu { conversionButtons } label: {
                VStack(spacing: 3) {
                    Image(systemName: ToolCatalog.symbol("convert")).font(.system(size: 16 * s))
                        .frame(width: 42 * s, height: 30 * s)
                    if model.showLabels { Text(L10n.tr("Convert")).font(.system(size: 10.5 * s)) }
                }.frame(width: buttonWidth - 4)
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden)
            .disabled(ImageOutputFormat.choices(for: app.active.selection).isEmpty)
            .toolbarHelp(L10n.tr("Convert To")).accessibilityLabel(L10n.tr("Convert To"))
        case "goTo":
            Button { app.activateGoToFolder(focusPath: false) } label: {
                VStack(spacing: 3) {
                    HStack(spacing: 3) {
                        Image(systemName: "folder").font(.system(size: 16 * s, weight: .regular))
                        Image(systemName: "chevron.down").font(.system(size: 8 * s, weight: .semibold))
                    }.frame(width: 42 * s, height: 30 * s)
                    if model.showLabels { Text(L10n.tr("Go To")).font(.system(size: 10.5 * s)) }
                }
                .foregroundStyle(app.showGoToFolder ? Color.filetile : Color.primary.opacity(0.7))
                .frame(width: buttonWidth - 4)
            }
            .buttonStyle(ToolButtonStyle()).toolbarHelp(L10n.tr("Go to Folder"))
            .accessibilityLabel(L10n.tr("Go to Folder")).accessibilityIdentifier("toolbar-go-to")
            .modifier(FolderNavigationPopover(app: app, enabled: true))
        case "flex":
            Spacer(minLength: 0)
        case "space":
            Spacer().frame(width: 18 * s)
        case "backfwd":
            VStack(spacing: 3) {
                HStack(spacing: 0) {
                    Button { app.active.goBack() } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 15 * s, weight: .regular))
                            .frame(width: 34 * s, height: 28 * s)
                            .contentShape(Rectangle())
                    }
                    .disabled(!app.active.canGoBack)
                    .toolbarHelp(app.active.canGoBack ? L10n.tr("Back") : L10n.tr("Back — No previous folder"))
                    .accessibilityLabel(L10n.tr("Back"))
                    Button { app.active.goForward() } label: {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 15 * s, weight: .regular))
                            .frame(width: 34 * s, height: 28 * s)
                            .contentShape(Rectangle())
                    }
                    .disabled(!app.active.canGoForward)
                    .toolbarHelp(app.active.canGoForward ? L10n.tr("Forward") : L10n.tr("Forward — No next folder"))
                    .accessibilityLabel(L10n.tr("Forward"))
                }
                .buttonStyle(NavHalfStyle())
                .clipShape(Capsule())
                .background(Capsule().fill(Color.primary.opacity(0.07)))
                if model.showLabels {
                    Text(L10n.tr("Back/Forward")).font(.system(size: 10.5 * s)).foregroundStyle(.secondary)
                }
            }
            .frame(width: 100 * s, alignment: .leading)
        case "title":
            Text(app.active.title)
                .font(.system(size: 18 * s, weight: .semibold))
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(width: 190 * s, alignment: .leading)
                .toolbarHelp(!app.active.currentURL.isFileURL ? app.active.title : app.active.currentURL.path)
        case "view":
            @Bindable var pane = app.active
            VStack(spacing: 3) {
                HStack(spacing: 2) {
                    ForEach(Array(["list.bullet", "square.grid.2x2"].enumerated()), id: \.offset) { i, name in
                        Image(systemName: name)
                            .font(.system(size: 13 * s))
                            .foregroundStyle(pane.viewMode == i ? AnyShapeStyle(Color.filetile) : AnyShapeStyle(Color.primary.opacity(0.6)))
                            .frame(width: 34 * s, height: 24 * s)
                            .background {
                                if pane.viewMode == i {
                                    RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .controlBackgroundColor))
                                        .shadow(color: .black.opacity(0.12), radius: 0.8, y: 0.5)
                                }
                            }
                            .contentShape(Rectangle())
                            .onTapGesture { pane.viewMode = i }
                            .toolbarHelp(L10n.key(["List View", "Icon View"][i]))
                            .accessibilityLabel(L10n.key(["List View", "Icon View"][i]))
                            .accessibilityAddTraits(.isButton)
                    }
                }
                .padding(2)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.07)))
                .frame(height: 30 * s)
                if model.showLabels {
                    Text(L10n.tr("View")).font(.system(size: 10.5 * s)).foregroundStyle(Color.primary.opacity(0.6))
                }
            }
            .frame(width: 82 * s)
        case "search":
            @Bindable var pane = app.active
            VStack(spacing: 3) {
                FilterField(text: $pane.filter, subfolders: $pane.searchSubfolders, focusTrigger: app.focusSearch)
                    .onAppear { app.searchFieldVisible = true; app.showFilterBar = false }
                    .onDisappear { app.searchFieldVisible = false }
                if model.showLabels {
                    Text(L10n.tr("Search")).font(.system(size: 10.5 * s)).foregroundStyle(.secondary)
                }
            }
            .frame(width: 180 * s)
        default:
            if let def = ToolCatalog.def(entry.kind) {
                Button { def.run(app) } label: {
                    VStack(spacing: 3) {
                        Image(systemName: def.id == "expandAll" && app.active.expandingAll ? "stop.circle" : def.symbol)
                            .font(.system(size: 16 * s, weight: .light))
                            .foregroundStyle((def.isOn?(app) ?? false) ? AnyShapeStyle(Color.filetile) : AnyShapeStyle(Color.primary.opacity(0.6)))
                            .frame(width: 42 * s, height: 30 * s)
                            .overlay(alignment: .topTrailing) {
                                if entry.kind == "customize" && app.updater.isAvailable {
                                    Circle().fill(Color.filetile)
                                        .frame(width: 9 * s, height: 9 * s)
                                        .overlay(Circle().stroke(Color(nsColor: .windowBackgroundColor), lineWidth: 1.5))
                                        .offset(x: -5 * s, y: 1 * s)
                                }
                            }
                        if model.showLabels {
                            Text(actionTitle(def)).font(.system(size: 10.5 * s)).foregroundStyle(Color.primary.opacity(0.6)).lineLimit(1)
                        }
                    }
                    .frame(width: buttonWidth - 4)
                }
                .buttonStyle(ToolButtonStyle())
                .disabled(isDisabled(def))
                .toolbarHelp(ToolCatalog.help(def, app: app))
                .accessibilityLabel(actionTitle(def))
            }
        }
    }
}

struct TransferButton: View {
    let app: AppModel
    let showLabel: Bool
    @AppStorage("textSize") private var textSize = 1
    @State private var show = false

    var body: some View {
        let s = UIScale.value(textSize)
        Button { show.toggle() } label: {
            VStack(spacing: 3) {
                ZStack {
                    Circle().stroke(Color.primary.opacity(0.18), lineWidth: 1.2 * s)
                    Circle()
                        .trim(from: 0, to: max(0.04, min(1, app.transfers.overall)))
                        .stroke(Color.filetile, style: StrokeStyle(lineWidth: 1.6 * s, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .animation(.linear(duration: 0.25), value: app.transfers.overall)
                    Image(systemName: "arrow.left.arrow.right")
                        .font(.system(size: 8.5 * s, weight: .regular))
                        .foregroundStyle(Color.primary.opacity(0.6))
                }
                .frame(width: 21 * s, height: 21 * s)
                .frame(width: 42 * s, height: 30 * s)
                if showLabel {
                    Text("\(Int(app.transfers.overall * 100))%").font(.system(size: 10.5 * s)).foregroundStyle(Color.primary.opacity(0.6))
                }
            }
            .frame(width: 58 * s)
        }
        .buttonStyle(ToolButtonStyle())
        .toolbarHelp(L10n.tr("Show File Transfers"))
        .popover(isPresented: $show) { TransferList(manager: app.transfers) }
    }
}

// MARK: - Filter field

struct FilterField: View {
    @Binding var text: String
    var subfolders: Binding<Bool>?
    var focusTrigger = 0
    @AppStorage("textSize") private var textSize = 1
    @FocusState private var focused: Bool

    var body: some View {
        let s = UIScale.value(textSize)
        HStack(spacing: 4) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField(L10n.tr("Filter selected pane"), text: $text).textFieldStyle(.plain)
                .focused($focused)
                .onChange(of: focusTrigger) { _, _ in focused = true }
                .toolbarHelp(L10n.tr("Filter files by name in the selected pane"))
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .toolbarHelp(L10n.tr("Clear Filter"))
                    .accessibilityLabel(L10n.tr("Clear Filter"))
            }
            if let subfolders {
                Button { subfolders.wrappedValue.toggle() } label: {
                    Image(systemName: subfolders.wrappedValue ? "folder.fill" : "folder")
                }
                .buttonStyle(.plain)
                .foregroundStyle(subfolders.wrappedValue ? Color.filetile : Color.secondary)
                .toolbarHelp(subfolders.wrappedValue ? L10n.tr("Search Only This Folder") : L10n.tr("Include Subfolders in Search"))
            }
        }
        .font(.system(size: 12.5 * s))
        .padding(.horizontal, 8)
        .padding(.vertical, 4 * s)
        .frame(width: 174 * s)
        .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
    }
}

// MARK: - Customize sheet

struct CustomizeSheet: View {
    let app: AppModel
    @Environment(\.closePanel) private var dismiss
    @AppStorage("textSize") private var textSize = 1

    private var model: ToolbarModel { app.toolbarModel }

    var body: some View {
        @Bindable var tb = app.toolbarModel
        let s = UIScale.value(textSize)

        VStack(alignment: .leading, spacing: 16) {
            Text(L10n.tr("Customize Toolbar")).font(.system(size: 22 * s))
            Text(L10n.tr("Click an item to add or remove it, or drag it into the toolbar below. Drag items in the toolbar to reorder them, or out of it to remove them."))
                .foregroundStyle(.secondary)

            WrapGrid(cellWidth: 118 * s, rowSpacing: 14 * s) {
                ForEach(ToolCatalog.palette, id: \.self) { kind in
                    paletteCell(kind, s)
                }
            }
            .dropDestination(for: String.self) { items, _ in
                if let p = items.first { model.removeDropped(p) }
                return true
            }

            Text(L10n.tr("Toolbar")).foregroundStyle(.secondary)
            Text(L10n.tr("The Info Panel button always stays at the right edge of the toolbar."))
                .font(.caption).foregroundStyle(.secondary)
            WrapGrid(cellWidth: 118 * s, rowSpacing: 14 * s) {
                ForEach(model.entries) { entry in
                    stripCell(entry, s)
                }
            }
            .frame(height: stripHeight(s))
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color.primary.opacity(0.025)))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.15)))
            .dropDestination(for: String.self) { items, _ in
                if let p = items.first { model.drop(p, before: nil) }
                return true
            }

            HStack(spacing: 12) {
                Text(L10n.tr("Show"))
                SegmentedChoice(
                    options: [L10n.tr("Icon and Text"), L10n.tr("Icon Only")],
                    selection: Binding(
                        get: { tb.showLabels ? 0 : 1 },
                        set: { tb.showLabels = ($0 == 0); model.save() }
                    ),
                    scale: s
                )
                Button(L10n.tr("Restore Defaults")) { model.restoreDefaults() }
                    .buttonStyle(PathsButtonStyle(scale: s))
                Spacer()
                Button(L10n.tr("Done")) { dismiss() }
                    .buttonStyle(PathsButtonStyle(scale: s, prominent: true))
                    .keyboardShortcut(.defaultAction)
                    .background { Button("") { dismiss() }.keyboardShortcut(.cancelAction).opacity(0).frame(width: 0, height: 0) }
            }
        }
        .font(.system(size: 13 * s))
        .padding(24)
        .frame(width: min(780 * s, 1180))
    }

    /// Height of the toolbar strip for the current entry count (computed, so the grey box always fits every row).
    private func stripHeight(_ s: CGFloat) -> CGFloat {
        let inner = min(780 * s, 1180) - 48 - 28
        let cols = max(1, Int(inner / (118 * s)))
        let rows = max(1, (model.entries.count + cols - 1) / cols)
        let cellH = 38 * s + 6 * s + 19 * s
        return CGFloat(rows) * cellH + CGFloat(rows - 1) * 14 * s
    }

    private func bubble(_ kind: String, _ s: CGFloat) -> some View {
        let line = Color.primary.opacity(0.18)
        let h = 38 * s
        return ZStack {
            switch kind {
            case "backfwd":
                Capsule().fill(Color(nsColor: .controlBackgroundColor)).overlay(Capsule().strokeBorder(line))
                    .frame(width: 58 * s, height: h * 0.8)
                HStack(spacing: 8 * s) {
                    Image(systemName: "chevron.left"); Image(systemName: "chevron.right")
                }
                .font(.system(size: 12 * s, weight: .medium))
            case "title":
                Circle().fill(Color(nsColor: .controlBackgroundColor))
                    .overlay(Circle().strokeBorder(line))
                    .frame(width: h, height: h)
                Image(systemName: "folder").font(.system(size: 14 * s))
            case "flex":
                RoundedRectangle(cornerRadius: 7).fill(Color(nsColor: .controlBackgroundColor))
                    .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(line))
                    .frame(width: 50 * s, height: h * 0.75)
                Rectangle().fill(Color.primary.opacity(0.45)).frame(width: 30 * s, height: 1)
            case "space":
                RoundedRectangle(cornerRadius: 7).fill(Color(nsColor: .controlBackgroundColor))
                    .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(line))
                    .frame(width: 30 * s, height: 30 * s)
            case "search":
                Capsule().fill(Color.primary.opacity(0.07)).frame(width: 60 * s, height: h * 0.7)
                HStack {
                    Image(systemName: "magnifyingglass").font(.system(size: 12 * s))
                        .foregroundStyle(Color.primary.opacity(0.6))
                    Spacer(minLength: 0)
                }
                .padding(.leading, 12 * s)
                .frame(width: 60 * s)
            default:
                Circle().fill(Color(nsColor: .controlBackgroundColor))
                    .overlay(Circle().strokeBorder(line))
                    .frame(width: h, height: h)
                Image(systemName: ToolCatalog.symbol(kind))
                    .font(.system(size: 14 * s, weight: .regular))
            }
        }
        .frame(height: h)
    }

    private func cell(_ kind: String, _ s: CGFloat) -> some View {
        VStack(spacing: 6 * s) {
            bubble(kind, s)
            Text(ToolCatalog.title(kind))
                .font(.system(size: 13 * s))
                .foregroundStyle(Color.primary.opacity(0.6))
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
    }

    private func paletteCell(_ kind: String, _ s: CGFloat) -> some View {
        let present = model.contains(kind) && kind != "space" && kind != "flex"
        return cell(kind, s)
            .opacity(present ? 0.35 : 1)
            .onTapGesture { model.toggle(kind) }
            .draggable("new:" + kind)
    }

    private func stripCell(_ entry: ToolbarEntry, _ s: CGFloat) -> some View {
        cell(entry.kind, s)
            .draggable("move:" + entry.id.uuidString)
            .dropDestination(for: String.self) { items, _ in
                if let p = items.first { model.drop(p, before: entry.id) }
                return true
            }
    }
}
