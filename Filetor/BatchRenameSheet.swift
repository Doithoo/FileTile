import SwiftUI

struct BatchRenameSheet: View {
    let app: AppModel
    let urls: [URL]
    @Environment(\.dismiss) private var dismiss
    @State private var rules = BatchRenameRules()
    @State private var session: RenameSession?
    @State private var preview: BatchRenameRules.Preview?
    @State private var evaluated: BatchRenameRules?
    @State private var showingHelp = false
    @AppStorage("textSize") private var textSize = 1

    private struct Request: Equatable {
        var rules: BatchRenameRules
        var ready: Bool
    }

    var body: some View {
        let request = Request(rules: rules, ready: session != nil)
        let current = evaluated == rules ? preview : nil
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(L10n.tr("Rename \(urls.count) Items")).font(.title2)
                Spacer()
                Button { showingHelp.toggle() } label: { Image(systemName: "questionmark.circle") }
                    .buttonStyle(.borderless).accessibilityLabel(L10n.tr("Template help"))
                    .help(L10n.tr("Template help"))
                    .popover(isPresented: $showingHelp) { help }
            }
            VStack(alignment: .leading, spacing: 7) {
                field(L10n.tr("Name")) {
                    RenameTemplateField(title: L10n.tr("Name"), text: $rules.name)
                        .frame(maxWidth: .infinity)
                }
                field(L10n.tr("Extension")) {
                    RenameTemplateField(title: L10n.tr("Extension"), text: $rules.ext)
                }
                field(L10n.tr("Find")) {
                    TextField(L10n.tr("Text to find; use a|b for alternatives"), text: $rules.find)
                }
                field(L10n.tr("Replace with")) {
                    TextField(L10n.tr("Replacement text"), text: $rules.replacement)
                }
                field("") {
                    Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 4) {
                        GridRow {
                            Toggle(L10n.tr("Match case"), isOn: $rules.matchCase)
                            Toggle(L10n.tr("First match only"), isOn: $rules.firstOnly)
                        }
                        GridRow {
                            Toggle(L10n.tr("Regular expression"), isOn: $rules.regex)
                            Toggle(L10n.tr("Include extension"), isOn: $rules.includeExtension)
                        }
                    }.toggleStyle(.checkbox)
                }
                field(L10n.tr("Letter case")) {
                    Picker(L10n.tr("Letter case"), selection: $rules.letterCase) {
                        ForEach(BatchRenameRules.LetterCase.allCases, id: \.self) { Text($0.label).tag($0) }
                    }.labelsHidden().fixedSize()
                }
                field(L10n.tr("Counter")) {
                    HStack(spacing: 8) {
                        Text(L10n.tr("Start at")).fixedSize()
                        TextField(L10n.tr("Start at"), text: $rules.start).frame(width: 63)
                        Text(L10n.tr("Step")).fixedSize()
                        TextField(L10n.tr("Step"), text: $rules.step).frame(width: 50)
                        Picker(L10n.tr("Digits"), selection: $rules.digits) {
                            ForEach(1...18, id: \.self) { Text(verbatim: String($0)).tag($0) }
                        }.fixedSize()
                    }
                }
            }
            Table(preview?.rows ?? []) {
                TableColumn(L10n.tr("Old name")) { row in
                    Text(verbatim: row.url.lastPathComponent).lineLimit(1).help(row.url.path)
                }
                TableColumn(L10n.tr("New name")) { row in
                    Text(verbatim: row.name).lineLimit(1)
                        .foregroundStyle(row.changed ? .primary : .secondary).help(row.name)
                }
            }.opacity(current == nil ? 0.6 : 1).frame(minHeight: 130, idealHeight: 205, maxHeight: 340)
            HStack(spacing: 12) {
                if let issue = current?.problem {
                    Label(issue, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                        .lineLimit(2).help(issue)
                } else if let current {
                    Text(L10n.tr("\(current.rows.filter(\.changed).count) names will change")).foregroundStyle(.secondary)
                } else { ProgressView().controlSize(.small) }
                Spacer()
                Button(L10n.tr("Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(L10n.tr("Rename")) {
                    guard evaluated == rules, let preview, preview.canApply else { return }
                    let pairs = preview.rows.map { ($0.url, $0.name) }
                    Task { await app.applyBatchRename(pairs) }
                    dismiss()
                }.keyboardShortcut(.defaultAction).disabled(current?.canApply != true)
            }
        }
        .font(.system(size: 13 * UIScale.value(textSize)))
        .padding(20)
        .frame(minWidth: 590, idealWidth: 650, maxWidth: 840)
        .task {
            session = await Task.detached(priority: .userInitiated) { [urls] in RenameSession(urls) }.value
        }
        .task(id: request) {
            guard let session else { return }
            do {
                // Coalesce keystrokes; cancellation also stops older work between files.
                try await Task.sleep(for: .milliseconds(75))
                let result = try await withThrowingTaskGroup(of: BatchRenameRules.Preview.self) { group in
                    group.addTask { try request.rules.preview(session) }
                    return try await group.next()!
                }
                try Task.checkCancellation()
                preview = result; evaluated = request.rules
            } catch {
                guard !Task.isCancelled else { return }
                preview = .init(rows: session.sources.map { .init(url: $0.url, name: $0.url.lastPathComponent) },
                                problem: error.localizedDescription)
                evaluated = request.rules
            }
        }
    }

    private func field<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 12) {
            Text(title).foregroundStyle(.secondary)
                .frame(width: 90 * UIScale.value(textSize), alignment: .trailing)
            content().frame(maxWidth: .infinity, alignment: .leading)
        }
    }
    private var help: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L10n.tr("Template help")).font(.headline)
            Text(L10n.tr("Use + to insert a marker. [N1-3] takes the first three characters. Type [[ for a literal [."))
            Text(L10n.tr("Example: Photo-[C] with three digits produces Photo-001, Photo-002… Keep [E] to preserve extensions."))
            Text(L10n.tr("Dates and times use the local time when this window opened. [YMD] is YYYYMMDD and [hms] is HHMMSS."))
            Text(L10n.tr("Templates run first, then replacement, then letter case. Include extension applies both text operations to the full name. In a regular expression, use $1 for the first capture."))
        }.padding().frame(width: 365)
    }
}

private struct RenameTemplateField: View {
    let title: String
    @Binding var text: String
    @State private var selection: TextSelection?
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 6) {
            TextField(title, text: $text, selection: $selection).focused($focused)
            Menu {
                token("[N]", L10n.tr("Original name"))
                token("[N1-3]", L10n.tr("Part of the name"))
                token("[E]", L10n.tr("Extension"))
                token("[C]", L10n.tr("Counter"))
                Divider()
                token("[YMD]", L10n.tr("Date"))
                token("[hms]", L10n.tr("Time"))
                token("[Y]", L10n.tr("Year"))
                token("[M]", L10n.tr("Month"))
                token("[D]", L10n.tr("Day"))
                Divider()
                token("[P]", L10n.tr("Parent folder"))
            } label: { Image(systemName: "plus.circle") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel(L10n.tr("Insert marker: \(title)")).help(L10n.tr("Insert marker: \(title)"))
        }
    }
    private func token(_ marker: String, _ label: String) -> some View {
        Button("\(label)   \(marker)") {
            let range: Range<String.Index>
            if let selection, case .selection(let selected) = selection.indices { range = selected }
            else { range = text.endIndex..<text.endIndex }
            let prefix = String(text[..<range.lowerBound]) + marker
            text = prefix + text[range.upperBound...]
            self.selection = TextSelection(insertionPoint: String.Index(utf16Offset: prefix.utf16.count, in: text))
            focused = true
        }
    }
}
