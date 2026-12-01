import SwiftUI
import AppKit
import CryptoKit

// MARK: - Report model (Find Duplicates, Compare Folders)

nonisolated struct ReportRow: Identifiable, Sendable {
    let id = UUID()
    var text: String
    var url: URL?
    var trashable = false
}

nonisolated struct ReportSection: Identifiable, Sendable {
    let id = UUID()
    var title: String
    var rows: [ReportRow]
    var copySize: Int64?
    var trashPending = false

    mutating func updateDuplicateTitle() {
        guard let size = copySize, let name = rows.first?.url?.lastPathComponent else { return }
        let sizeText = ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
        title = L10n.tr("\(name) · \(sizeText) · \(rows.count) copies")
    }
}

nonisolated struct Report: Sendable {
    enum Kind: Equatable { case duplicates(URL), comparison }
    var id = UUID()
    let kind: Kind
    var title: String
    var summary: String
    var sections: [ReportSection]

    mutating func updateDuplicateSummary() {
        guard case .duplicates(let root) = kind else { return }
        let name = root.lastPathComponent.isEmpty ? "/" : root.lastPathComponent
        let bytes = sections.reduce(Int64(0)) { $0 + ($1.copySize ?? 0) * Int64($1.rows.count - 1) }
        let w = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        summary = sections.isEmpty ? L10n.tr("No duplicate files found in \(name).")
            : L10n.tr("\(sections.count) groups of identical files in \(name). Removing the extra copies frees \(w).")
    }

    mutating func finishTrash(row: UUID, section: UUID, moved: Bool) {
        guard let i = sections.firstIndex(where: { $0.id == section }) else { return }
        sections[i].trashPending = false
        guard moved else { return }
        sections[i].rows.removeAll { $0.id == row }
        if sections[i].rows.count < 2 { sections.remove(at: i) }
        else { sections[i].updateDuplicateTitle() }
        updateDuplicateSummary()
    }
}

// MARK: - Folder analysis (runs off the main thread)

nonisolated enum FolderAnalysis {
    struct Entry { let url: URL; let size: Int64; let date: Date }

    static let rowLimit = 300

    static func scan(_ root: URL) -> [String: Entry] {
        var out: [String: Entry] = [:]
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        guard let en = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys,
                                                      options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return out }
        let base = FileOperationSafety.RelativeRoot(root)
        for case let url as URL in en {
            if Task.isCancelled { break }
            guard let v = try? url.resourceValues(forKeys: Set(keys)), v.isRegularFile == true else { continue }
            guard let rel = base.relative(url), !rel.isEmpty else { continue }
            out[rel] = Entry(url: url, size: Int64(v.fileSize ?? 0), date: v.contentModificationDate ?? .distantPast)
        }
        return out
    }

    static func hash(_ url: URL) -> String? {
        guard let f = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? f.close() }
        var h = SHA256()
        do {
            while let data = try f.read(upToCount: 1 << 20), !data.isEmpty {
                if Task.isCancelled { return nil }
                h.update(data: data)
            }
        } catch { return nil }
        return h.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func rows(_ items: [(String, URL)], trashable: Bool = false) -> [ReportRow] {
        var list = items.prefix(rowLimit).map { ReportRow(text: $0.0, url: $0.1, trashable: trashable) }
        if items.count > rowLimit { list.append(ReportRow(text: L10n.tr("… and \(items.count - rowLimit) more"))) }
        return list
    }

    static func duplicates(_ root: URL) -> Report {
        let files = scan(root)
        var bySize: [Int64: [String]] = [:]
        for (rel, e) in files {
            if Task.isCancelled { break }
            if e.size > 0 { bySize[e.size, default: []].append(rel) }
        }

        var sections: [ReportSection] = []
        for (size, rels) in bySize where rels.count > 1 {
            if Task.isCancelled { break }
            var byHash: [String: [String]] = [:]
            for rel in rels {
                if Task.isCancelled { break }
                if let h = hash(files[rel]!.url) { byHash[h, default: []].append(rel) }
            }
            for (_, group) in byHash where group.count > 1 {
                let sorted = group.sorted()
                var section = ReportSection(title: "", rows: sorted.map {
                    ReportRow(text: $0, url: files[$0]!.url, trashable: true)
                }, copySize: size)
                section.updateDuplicateTitle()
                sections.append(section)
            }
        }
        sections.sort { $0.title < $1.title }
        var report = Report(kind: .duplicates(root), title: L10n.tr("Find Duplicates"), summary: "", sections: sections)
        report.updateDuplicateSummary()
        return report
    }

    static func compare(_ left: URL, _ right: URL) -> Report {
        let l = scan(left), r = scan(right)
        var leftOnly: [(String, URL)] = [], rightOnly: [(String, URL)] = [], different: [(String, URL)] = []
        var same = 0
        for (rel, e) in l {
            if Task.isCancelled { break }
            if let o = r[rel] {
                if e.size != o.size || abs(e.date.timeIntervalSince(o.date)) > 2 { different.append((rel, e.url)) } else { same += 1 }
            } else {
                leftOnly.append((rel, e.url))
            }
        }
        for (rel, e) in r {
            if Task.isCancelled { break }
            if l[rel] == nil { rightOnly.append((rel, e.url)) }
        }
        let sort: ((String, URL), (String, URL)) -> Bool = { $0.0 < $1.0 }
        var sections: [ReportSection] = []
        if !leftOnly.isEmpty { sections.append(ReportSection(title: L10n.tr("Only in left pane (\(leftOnly.count))"), rows: rows(leftOnly.sorted(by: sort)))) }
        if !rightOnly.isEmpty { sections.append(ReportSection(title: L10n.tr("Only in right pane (\(rightOnly.count))"), rows: rows(rightOnly.sorted(by: sort)))) }
        if !different.isEmpty { sections.append(ReportSection(title: L10n.tr("Different size or date (\(different.count))"), rows: rows(different.sorted(by: sort)))) }
        let summary = sections.isEmpty
            ? L10n.tr("\(same) visible regular files match by size and date. Hidden files, packages and empty folders are excluded. Contents were not verified.")
            : L10n.tr("\(same) visible regular files match by size and date. Contents were not verified.")
        return Report(kind: .comparison, title: L10n.tr("Compare Folders"), summary: summary, sections: sections)
    }
}

// MARK: - Commands

extension AppModel {
    func chooseFolderAndTransfer(_ urls: Set<URL>, move: Bool) {
        guard !urls.isEmpty else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.treatsFilePackagesAsDirectories = false
        panel.prompt = move ? L10n.tr("Move") : L10n.tr("Copy")
        panel.message = move ? L10n.tr("Choose the folder to move the selection to") : L10n.tr("Choose the folder to copy the selection to")
        panel.directoryURL = active.currentURL
        guard panel.runModal() == .OK, let dir = panel.url else { return }
        transferFiles(Array(urls), into: dir, move: move)
    }

    func openApps(for urls: Set<URL>) -> [URL] {
        OpenWithApplications.candidates(for: urls)
    }

    func open(_ urls: Set<URL>, with appURL: URL) {
        NSWorkspace.shared.open(Array(urls), withApplicationAt: appURL, configuration: NSWorkspace.OpenConfiguration()) { [weak self] _, error in
            Task { @MainActor in
                if let error { self?.alert = error.localizedDescription }
                else {
                    for url in urls.sorted(by: { $0.path < $1.path }) {
                        let item = FileItem(url: url)
                        RecentItems.shared.record(url, directory: item.isDirectory && !item.isPackage)
                    }
                }
            }
        }
    }

    func findDuplicates() {
        guard requireFolder() else { return }
        let root = active.currentURL
        startReport(Report(kind: .duplicates(root), title: L10n.tr("Find Duplicates"), summary: L10n.tr("Scanning…"), sections: [])) {
            FolderAnalysis.duplicates(root)
        }
    }

    func compareFolders() {
        guard requireFolder() else { return }
        let left = active.currentURL
        chooseOtherPane(from: active, title: L10n.tr("Compare Folders")) { [weak self] target in
            self?.compareFolders(left: left, right: target.directory)
        }
    }

    private func compareFolders(left: URL, right: URL) {
        startReport(Report(kind: .comparison, title: L10n.tr("Compare Folders"), summary: L10n.tr("Comparing…"), sections: [])) {
            FolderAnalysis.compare(left, right)
        }
    }

    func startReport(_ initial: Report, scan: @escaping @Sendable () -> Report) {
        report = initial
        let worker = Task.detached(priority: .userInitiated, operation: scan)
        reportWorker = worker
        Task { [weak self] in
            var result = await worker.value
            guard let self, self.report?.id == initial.id else { return }
            result.id = initial.id
            self.report = result
            self.reportWorker = nil
        }
    }

    func trashFromReport(_ row: ReportRow) {
        guard let url = row.url, let current = report,
              let i = current.sections.firstIndex(where: { $0.rows.contains(where: { $0.id == row.id && $0.trashable }) }),
              !current.sections[i].trashPending else { return }
        let id = current.id, section = current.sections[i].id
        report?.sections[i].trashPending = true
        trash([url]) { [weak self] moved in
            guard let self, self.report?.id == id else { return }
            self.report?.finishTrash(row: row.id, section: section, moved: moved.contains(url))
        }
    }
}

// MARK: - Result panel

struct ReportPanel: View {
    let app: AppModel
    @Environment(\.closePanel) private var close
    @AppStorage("textSize") private var textSize = 1
    private var s: CGFloat { UIScale.value(textSize) }

    var body: some View {
        let report = app.report
        VStack(alignment: .leading, spacing: 14) {
            Text(report?.title ?? "").font(.system(size: 22 * s))
            Text(report?.summary ?? "").foregroundStyle(.secondary)
            if let sections = report?.sections, !sections.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14 * s) {
                        ForEach(sections) { section in
                            VStack(alignment: .leading, spacing: 4 * s) {
                                Text(section.title).fontWeight(.semibold)
                                ForEach(section.rows) { row in
                                    HStack(spacing: 8) {
                                        Text(row.text).lineLimit(1).truncationMode(.middle)
                                        Spacer(minLength: 8)
                                        if let url = row.url {
                                            Button(L10n.tr("Show")) { app.active.navigate(to: url.deletingLastPathComponent()); close() }
                                                .buttonStyle(.plain).foregroundStyle(Color.filetor)
                                            if row.trashable {
                                                Button(L10n.tr("Trash")) { app.trashFromReport(row) }.disabled(section.trashPending)
                                                    .buttonStyle(.plain).foregroundStyle(Color.filetor)
                                            }
                                        }
                                    }
                                    .font(.system(size: 12.5 * s))
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: 380 * s)
            }
            HStack {
                if report?.kind == .comparison, report?.sections.isEmpty == false {
                    Button(L10n.tr("Synchronize…")) { close(); app.synchronize() }
                        .buttonStyle(PathsButtonStyle(scale: s, prominent: false))
                }
                Spacer()
                Button(L10n.tr("Done")) { close() }
                    .buttonStyle(PathsButtonStyle(scale: s, prominent: true))
                    .keyboardShortcut(.defaultAction)
                    .background { Button("") { close() }.keyboardShortcut(.cancelAction).opacity(0).frame(width: 0, height: 0) }
            }
        }
        .font(.system(size: 13 * s))
        .padding(28)
        .frame(width: 640 * s)
    }
}

// MARK: - Synchronize

nonisolated struct SyncSide: Sendable {
    let url: URL
    let size: Int64
    let date: Date
}

nonisolated enum SyncAction: Sendable { case toRight, toLeft, skip }

nonisolated enum SyncDirection: String, CaseIterable, Sendable {
    case both = "Both ways", leftToRight = "Left to right", rightToLeft = "Right to left"
}

nonisolated struct SyncRow: Identifiable, Sendable {
    let rel: String
    let left: SyncSide?
    let right: SyncSide?
    var action: SyncAction = .skip
    var id: String { rel }
    var isOneSided: Bool { left == nil || right == nil }

    func defaultAction(_ d: SyncDirection) -> SyncAction {
        switch (left, right) {
        case (.some, nil): return d == .rightToLeft ? .skip : .toRight
        case (nil, .some): return d == .leftToRight ? .skip : .toLeft
        case (let l?, let r?):
            if abs(l.date.timeIntervalSince(r.date)) <= 2 {
                if l.size == r.size { return .skip }
                switch d {
                case .both: return .skip
                case .leftToRight: return .toRight
                case .rightToLeft: return .toLeft
                }
            }
            let leftNewer = l.date > r.date
            switch d {
            case .both: return leftNewer ? .toRight : .toLeft
            case .leftToRight: return leftNewer ? .toRight : .skip
            case .rightToLeft: return leftNewer ? .skip : .toLeft
            }
        default: return .skip
        }
    }

    /// The actions a click on the pill cycles through.
    var choices: [SyncAction] {
        if left != nil && right != nil { return [.toRight, .toLeft, .skip] }
        return left != nil ? [.toRight, .skip] : [.toLeft, .skip]
    }
}

nonisolated extension FolderAnalysis {
    static func syncRows(_ leftRoot: URL, _ rightRoot: URL) -> [SyncRow] {
        let l = scan(leftRoot), r = scan(rightRoot)
        var rows: [SyncRow] = []
        for rel in Set(l.keys).union(r.keys) {
            if Task.isCancelled { return [] }
            let le = l[rel].map { SyncSide(url: $0.url, size: $0.size, date: $0.date) }
            let re = r[rel].map { SyncSide(url: $0.url, size: $0.size, date: $0.date) }
            if let a = le, let b = re, a.size == b.size, abs(a.date.timeIntervalSince(b.date)) <= 2 { continue }
            rows.append(SyncRow(rel: rel, left: le, right: re))
        }
        return rows.sorted { $0.rel.localizedStandardCompare($1.rel) == .orderedAscending }
    }
}

@Observable
final class SyncSession {
    let leftRoot: URL
    let rightRoot: URL
    var rows: [SyncRow] = []
    @ObservationIgnored var worker: Task<[SyncRow], Never>?
    var loading = true
    var direction = SyncDirection.both

    init(left: URL, right: URL) { leftRoot = left; rightRoot = right }

    func applyDirection() {
        for i in rows.indices { rows[i].action = rows[i].defaultAction(direction) }
    }

    func cycle(_ id: String) {
        guard let i = rows.firstIndex(where: { $0.id == id }) else { return }
        let c = rows[i].choices
        let at = c.firstIndex(of: rows[i].action) ?? c.count - 1
        rows[i].action = c[(at + 1) % c.count]
    }

    func count(_ a: SyncAction) -> Int { rows.filter { $0.action == a }.count }
}

extension AppModel {
    func synchronize() {
        guard requireFolder() else { return }
        let left = active.currentURL
        chooseOtherPane(from: active, title: L10n.tr("Synchronize Folders")) { [weak self] target in
            self?.synchronize(left: left, right: target.directory)
        }
    }

    private func synchronize(left: URL, right: URL) {
        guard left.standardizedFileURL != right.standardizedFileURL else {
            alert = L10n.tr("Both panes show the same folder.")
            return
        }
        let session = SyncSession(left: left, right: right)
        sync = session
        let worker = Task.detached { FolderAnalysis.syncRows(left, right) }
        session.worker = worker
        Task { [weak self] in
            let rows = await worker.value
            guard self?.sync === session else { return }
            session.worker = nil
            session.rows = rows
            session.applyDirection()
            session.loading = false
        }
    }

    func runSync(_ session: SyncSession, createDirectory: @escaping SyncPreparation.CreateDirectory = { try SyncPreparation.createDirectory($0) }) {
        guard sync === session, !session.loading else { return }
        let snapshot = SyncPreparation(rows: session.rows, leftRoot: session.leftRoot, rightRoot: session.rightRoot)
        sync = nil

        let job = TransferJob(title: L10n.tr("Preparing sync folders…"))
        job.indeterminate = true
        job.currentName = L10n.tr("Waiting for other file operations…")
        transfers.jobs.append(job)
        let control = job.control
        Task {
            defer { transfers.jobs.removeAll { $0.id == job.id } }
            guard !control.cancelled, await TransferScheduler.shared.acquire(job.id) else { return }
            defer { TransferScheduler.shared.release(job.id) }
            guard !control.cancelled else { return }
            job.currentName = L10n.tr("Preparing…")
            let plan = await Task.detached(priority: .userInitiated) {
                snapshot.prepare(control: control, create: createDirectory)
            }.value
            guard !control.cancelled, let plan else { return }
            if !plan.errors.isEmpty { alert = plan.errors.joined(separator: "\n") }
            let parts = (plan.right.isEmpty ? 0 : 1) + (plan.left.isEmpty ? 0 : 1)
            guard parts > 0 else { return }
            // Register the batch before either transfer can finish. Operations in
            // both directions still appear as a single step in the undo history.
            let batch = UUID()
            syncBatches[batch] = SyncBatchState(remaining: parts)
            transfers.start(items: plan.right, move: false, conflict: .replace, batch: batch)
            transfers.start(items: plan.left, move: false, conflict: .replace, batch: batch)
        }
    }
}

struct SyncPanel: View {
    let app: AppModel
    var body: some View {
        if let session = app.sync { SyncContent(app: app, session: session) }
    }
}

struct SyncContent: View {
    let app: AppModel
    @Bindable var session: SyncSession
    @Environment(\.closePanel) private var close
    @AppStorage("textSize") private var textSize = 1
    private var s: CGFloat { UIScale.value(textSize) }

    private func size(_ side: SyncSide?) -> String {
        side.map { ByteCountFormatter.string(fromByteCount: $0.size, countStyle: .file) } ?? "--"
    }
    private func date(_ side: SyncSide?) -> String {
        side.map { $0.date.formatted(.dateTime.day().month(.abbreviated).year()) } ?? "--"
    }
    private func arrow(_ a: SyncAction) -> String {
        switch a {
        case .toRight: return "→"
        case .toLeft: return "←"
        case .skip: return L10n.tr("Skip")
        }
    }

    private func columns(_ path: some View, _ ls: some View, _ ld: some View, _ act: some View,
                         _ rs: some View, _ rd: some View) -> some View {
        HStack(spacing: 10) {
            path.frame(maxWidth: .infinity, alignment: .leading)
            ls.frame(width: 70 * s, alignment: .trailing)
            ld.frame(width: 110 * s, alignment: .leading)
            act.frame(width: 64 * s)
            rs.frame(width: 70 * s, alignment: .trailing)
            rd.frame(width: 110 * s, alignment: .leading)
        }
    }

    private func section(_ title: String, _ rows: [SyncRow]) -> some View {
        VStack(alignment: .leading, spacing: 2 * s) {
            if !rows.isEmpty {
                Text("\(title) (\(rows.count))").fontWeight(.semibold).padding(.vertical, 4 * s)
                ForEach(rows) { row in
                    columns(
                        Text(row.rel).lineLimit(1).truncationMode(.middle),
                        Text(size(row.left)),
                        Text(date(row.left)).foregroundStyle(.secondary),
                        Button { session.cycle(row.id) } label: {
                            Text(arrow(row.action))
                                .frame(minWidth: 52 * s)
                                .padding(.vertical, 2 * s)
                                .background(row.action == .skip ? Color.primary.opacity(0.07) : Color.filetor.opacity(0.16),
                                            in: RoundedRectangle(cornerRadius: 7))
                        }
                        .buttonStyle(.plain),
                        Text(size(row.right)),
                        Text(date(row.right)).foregroundStyle(.secondary)
                    )
                    .font(.system(size: 12.5 * s))
                }
            }
        }
    }

    var body: some View {
        let toRight = session.count(.toRight), toLeft = session.count(.toLeft)
        VStack(alignment: .leading, spacing: 12) {
            Text(L10n.tr("Synchronize")).font(.system(size: 22 * s))
            VStack(alignment: .leading, spacing: 2) {
                Text(L10n.tr("Left: \(session.leftRoot.path)"))
                Text(L10n.tr("Right: \(session.rightRoot.path)"))
            }
            .font(.system(size: 12.5 * s))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.middle)

            HStack {
                Text(L10n.tr("Direction"))
                Picker("", selection: Binding(get: { session.direction },
                                              set: { session.direction = $0; session.applyDirection() })) {
                    ForEach(SyncDirection.allCases, id: \.self) { Text(L10n.key($0.rawValue)).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }

            if session.loading {
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text(L10n.tr("Comparing…")).foregroundStyle(.secondary) }
                    .frame(maxWidth: .infinity, minHeight: 80 * s)
            } else if session.rows.isEmpty {
                Text(L10n.tr("Visible regular files match by size and date. Hidden files, packages and empty folders are excluded.")).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 80 * s)
            } else {
                columns(Text(L10n.tr("Path")), Text(L10n.tr("Left size")), Text(L10n.tr("Left modified")), Text(L10n.tr("Action")),
                        Text(L10n.tr("Right size")), Text(L10n.tr("Right modified")))
                    .font(.system(size: 12 * s))
                    .foregroundStyle(.secondary)
                Divider()
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2 * s) {
                        section(L10n.tr("Only on one side"), session.rows.filter(\.isOneSided))
                        section(L10n.tr("Different"), session.rows.filter { !$0.isOneSided })
                    }
                }
                .frame(height: 320 * s)
                Text(L10n.tr("Visible regular files only. Newer files replace older ones. Replaced files are kept in Trash or in a hidden .filetor-backup file beside the destination. Equal-date differences require a direction."))
                    .font(.system(size: 12 * s))
                    .foregroundStyle(.secondary)
            }

            HStack {
                if !session.loading && !session.rows.isEmpty {
                    Text(L10n.tr("\(toRight) copy to the right, \(toLeft) copy to the left, \(session.count(.skip)) skipped"))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button(L10n.tr("Cancel")) { close() }
                    .buttonStyle(PathsButtonStyle(scale: s, prominent: false))
                    .keyboardShortcut(.cancelAction)
                Button(L10n.tr("Synchronize")) { app.runSync(session) }
                    .buttonStyle(PathsButtonStyle(scale: s, prominent: true))
                    .keyboardShortcut(.defaultAction)
                    .disabled(session.loading || toRight + toLeft == 0)
            }
        }
        .font(.system(size: 13 * s))
        .padding(28)
        .frame(width: 860 * s)
    }
}

// MARK: - Undo for copy and move

extension AppModel {
    func recordTransferUndo(move: Bool, records: [TransferRecord], batch: UUID? = nil) {
        if let batch { recordBatchPart(batch, records: records); return }
        guard !records.isEmpty else { return }
        let verb = move ? L10n.tr("Move") : L10n.tr("Copy")
        let title = records.count == 1 ? "\(verb) \"\(records[0].dst.lastPathComponent)\"" : L10n.tr("\(verb) \(records.count) items")
        let c = Self.transferClosures(records)
        pushUndo(title, undo: c.undo, redo: c.redo)
    }

    /// One finished transfer of a Synchronize run. When the last one is in, the whole run is pushed as one step.
    private func recordBatchPart(_ id: UUID, records: [TransferRecord]) {
        guard var b = syncBatches[id] else { return }
        if !records.isEmpty {
            let c = Self.transferClosures(records)
            b.parts.append((undo: c.undo, redo: c.redo, count: records.count))
        }
        b.remaining -= 1
        if b.remaining > 0 { syncBatches[id] = b; return }
        syncBatches[id] = nil
        guard !b.parts.isEmpty else { return }
        let parts = b.parts
        let total = parts.reduce(0) { $0 + $1.count }
        pushUndo(total == 1 ? L10n.tr("Synchronize 1 item") : L10n.tr("Synchronize \(total) items"), undo: {
            var errors: [String] = []
            for part in parts.reversed() { if let error = await part.undo() { errors.append(error) } }
            return errors.isEmpty ? nil : errors.joined(separator: "\n")
        }, redo: {
            var errors: [String] = []
            for part in parts { if let error = await part.redo() { errors.append(error) } }
            return errors.isEmpty ? nil : errors.joined(separator: "\n")
        })
    }

    static func transferClosures(_ records: [TransferRecord]) -> (undo: () async -> String?, redo: () async -> String?) {
        let history = TransferHistory(records)
        return ({ await Task.detached(priority: .userInitiated) { history.undo() }.value },
                { await Task.detached(priority: .userInitiated) { history.redo() }.value })
    }

}

// MARK: - Optimize images

extension AppModel {
    func optimizeImages(_ urls: Set<URL>) {
        let images = urls.filter { FileTools.isImage($0) }.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        guard !images.isEmpty else { alert = L10n.tr("Select one or more image files."); return }
        optimizeURLs = images
    }

    func runOptimize(_ urls: [URL], options: OptimizeOptions) {
        let job = TransferJob(title: urls.count == 1 ? L10n.tr("Optimizing \(urls[0].lastPathComponent)") : L10n.tr("Optimizing \(urls.count) images"))
        transfers.jobs.append(job)
        Task {
            var done: [OptimizedItem] = []
            var errors: [String] = []
            for (i, url) in urls.enumerated() {
                if job.control.cancelled { break }
                job.currentName = url.lastPathComponent
                let r = await Task.detached(priority: .userInitiated) { FileTools.optimize(url, options: options) }.value
                if let item = r.item { done.append(item) }
                if let e = r.error { errors.append(e) }
                job.fraction = Double(i + 1) / Double(urls.count)
            }
            job.isFinished = true
            if !done.isEmpty { recordOptimizeUndo(done) }
            refresh()
            if !errors.isEmpty { alert = errors.joined(separator: "\n") }
            try? await Task.sleep(for: .seconds(1))
            transfers.jobs.removeAll { $0.id == job.id }
        }
    }

    func recordOptimizeUndo(_ done: [OptimizedItem], title: String = L10n.tr("Optimize Images")) {
        let records = done.map { TransferRecord(src: $0.original, dst: $0.result, moved: false, trashed: $0.trashedOriginal, originalURL: $0.original) }
        let steps = Self.transferClosures(records)
        pushUndo(title, undo: steps.undo, redo: steps.redo)
    }

}

struct OptimizeSheet: View {
    let app: AppModel
    let urls: [URL]
    @Environment(\.closePanel) private var dismiss
    @AppStorage("textSize") private var textSize = 1
    @AppStorage("optimizeSize") private var sizeChoice = 0
    @AppStorage("optimizeCustom") private var custom = 2048
    @AppStorage("optimizeQuality") private var quality = 0.8
    @AppStorage("optimizeSRGB") private var srgb = true
    @AppStorage("optimizeStrip") private var strip = true
    @AppStorage("optimizePalette") private var palette = false
    @AppStorage("optimizeReplace") private var replace = 0

    private var s: CGFloat { UIScale.value(textSize) }

    private var maxSide: Int? {
        switch sizeChoice {
        case 1: return 1920
        case 2: return 1280
        case 3: return max(16, custom)
        default: return nil
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16 * s) {
            Text(urls.count == 1 ? L10n.tr("Optimize Image") : L10n.tr("Optimize \(urls.count) Images")).font(.system(size: 22 * s))

            VStack(alignment: .leading, spacing: 6) {
                Text(L10n.tr("Size (longest side, never enlarged)")).foregroundStyle(.secondary)
                HStack(spacing: 12) {
                    SegmentedChoice(options: [L10n.tr("Original"), "1920", "1280", L10n.tr("Custom")], selection: $sizeChoice, scale: s, accent: true)
                    if sizeChoice == 3 {
                        TextField("", value: $custom, format: .number.grouping(.never))
                            .textFieldStyle(PathsTextFieldStyle(scale: s))
                            .frame(width: 80 * s)
                        Text(L10n.tr("px")).foregroundStyle(.secondary)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(L10n.tr("Quality")).foregroundStyle(.secondary)
                    Spacer()
                    Text("\(Int((quality * 100).rounded())) %").foregroundStyle(.secondary)
                }
                Slider(value: $quality, in: 0.3...1.0)
                Text(L10n.tr("Applies to JPEG, HEIC and WebP.")).font(.system(size: 12 * s)).foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 8) {
                Toggle(L10n.tr("Convert to sRGB"), isOn: $srgb)
                Toggle(L10n.tr("Remove metadata"), isOn: $strip)
                Toggle(L10n.tr("Reduce PNG to 256 colors"), isOn: $palette).disabled(!strip)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(L10n.tr("Result")).foregroundStyle(.secondary)
                SegmentedChoice(options: [L10n.tr("Next to original"), L10n.tr("Replace")], selection: $replace, scale: s, accent: true)
                Text(replace == 0 ? L10n.tr("Saved as name-web next to each original.")
                                  : L10n.tr("The originals are moved to the Trash. You can undo this with \u{2318}Z."))
                    .font(.system(size: 12 * s)).foregroundStyle(.secondary)
            }

            HStack(spacing: 12) {
                Spacer()
                Button(L10n.tr("Cancel")) { dismiss() }
                    .buttonStyle(PathsButtonStyle(scale: s))
                    .keyboardShortcut(.cancelAction)
                Button(L10n.tr("Optimize")) {
                    app.runOptimize(urls, options: OptimizeOptions(maxSide: maxSide, quality: quality, srgb: srgb, strip: strip, replace: replace == 1, pngPalette: palette && strip))
                    dismiss()
                }
                .buttonStyle(PathsButtonStyle(scale: s, prominent: true))
                .keyboardShortcut(.defaultAction)
            }
        }
        .toggleStyle(PathsCheckboxStyle(scale: s))
        .font(.system(size: 13 * s))
        .padding(28)
        .frame(width: 460 * s)
    }
}

// MARK: - Convert dialog

struct ConvertSheet: View {
    let app: AppModel
    let urls: Set<URL>
    @Environment(\.closePanel) private var dismiss
    @AppStorage("textSize") private var textSize = 1
    @AppStorage("convertFormat") private var format = 0

    private var s: CGFloat { UIScale.value(textSize) }
    private let formats: [(name: String, fmt: String, ext: String)] = {
        var list = [("PNG", "png", "png"), ("JPEG", "jpeg", "jpg"), ("HEIC", "heic", "heic"), ("TIFF", "tiff", "tiff")]
        if FileTools.canWriteWebP { list.append(("WebP", "webp", "webp")) }
        return list
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 16 * s) {
            Text(urls.count == 1 ? L10n.tr("Convert Image") : L10n.tr("Convert \(urls.count) Images")).font(.system(size: 22 * s))
            VStack(alignment: .leading, spacing: 6) {
                Text(L10n.tr("Format")).foregroundStyle(.secondary)
                SegmentedChoice(options: formats.map(\.name), selection: $format, scale: s, accent: true)
                Text(L10n.tr("Saved next to each original. The originals stay untouched."))
                    .font(.system(size: 12 * s)).foregroundStyle(.secondary)
            }
            HStack(spacing: 12) {
                Spacer()
                Button(L10n.tr("Cancel")) { dismiss() }
                    .buttonStyle(PathsButtonStyle(scale: s))
                    .keyboardShortcut(.cancelAction)
                Button(L10n.tr("Convert")) {
                    let f = formats[min(max(format, 0), formats.count - 1)]
                    app.convertImages(urls, format: f.fmt, ext: f.ext)
                    dismiss()
                }
                .buttonStyle(PathsButtonStyle(scale: s, prominent: true))
                .keyboardShortcut(.defaultAction)
            }
        }
        .font(.system(size: 13 * s))
        .padding(28)
        .frame(width: 400 * s)
    }
}

// MARK: - New project folder from a template

struct ProjectFolder: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    /// 0 = folder in the project, 1 = sub-folder of the folder above it.
    var level = 0
    var on = true
}

struct ProjectTemplate: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var folders: [ProjectFolder]
    var builtIn = false
}

enum ProjectTemplates {
    static let defaults: [ProjectTemplate] = [
        ProjectTemplate(name: "Design project", folders: [
            ProjectFolder(name: "01 Brief"),
            ProjectFolder(name: "02 Research"),
            ProjectFolder(name: "03 Design"),
            ProjectFolder(name: "Exports", level: 1),
            ProjectFolder(name: "04 Assets"),
            ProjectFolder(name: "05 Delivery"),
            ProjectFolder(name: "06 Invoices", on: false),
        ], builtIn: true),
        ProjectTemplate(name: "Web project", folders: [
            ProjectFolder(name: "01 Brief"),
            ProjectFolder(name: "02 Content"),
            ProjectFolder(name: "03 Design"),
            ProjectFolder(name: "04 Development"),
            ProjectFolder(name: "05 Assets"),
            ProjectFolder(name: "06 Delivery"),
            ProjectFolder(name: "07 Invoices", on: false),
        ], builtIn: true),
        ProjectTemplate(name: "Empty", folders: [], builtIn: true),
    ]

    private static let key = "projectTemplates"

    static func load() -> [ProjectTemplate] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let list = try? JSONDecoder().decode([ProjectTemplate].self, from: data), !list.isEmpty else { return defaults }
        return list
    }

    static func save(_ list: [ProjectTemplate]) {
        if let data = try? JSONEncoder().encode(list) { UserDefaults.standard.set(data, forKey: key) }
    }

    static func defaultName() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM"
        return "Client - Project - " + f.string(from: Date())
    }

    /// Paths of the folders to create, relative to the project folder. A sub-folder is skipped when its parent is off.
    static func plan(_ folders: [ProjectFolder]) -> [String] {
        var out: [String] = []
        var top: String?
        var topOn = true
        for f in folders {
            let n = f.name.trimmingCharacters(in: .whitespaces)
            if n.isEmpty { continue }
            if f.level == 1, let top {
                if topOn && f.on { out.append(top + "/" + n) }
            } else {
                top = n
                topOn = f.on
                if f.on { out.append(n) }
            }
        }
        return out
    }
}

extension AppModel {
    func createProject(name: String, folders: [String]) {
        guard requireFolder() else { return }
        guard FileOperationSafety.validName(name), folders.allSatisfy({ path in
            !path.hasPrefix("/") && path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy { FileOperationSafety.validName(String($0)) }
        }) else { alert = L10n.tr("Project folders must use relative paths without empty names or '..'."); return }
        let pane = active
        let root = pane.currentURL.appending(path: name)
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: root, withIntermediateDirectories: false)
            do {
                for f in folders { try fm.createDirectory(at: root.appending(path: f), withIntermediateDirectories: true) }
            } catch {
                try? fm.removeItem(at: root)
                throw error
            }
            let steps = Self.createdSteps(root)
            pushUndo(L10n.tr("New Project Folder"), undo: steps.undo, redo: steps.redo)
            refresh()
            pane.selection = [root]
        } catch {
            alert = error.localizedDescription
        }
    }
}

struct ProjectFolderSheet: View {
    let app: AppModel
    @Environment(\.closePanel) private var dismiss
    @AppStorage("textSize") private var textSize = 1
    @AppStorage("projectTemplateIndex") private var selected = 0
    @State private var templates = ProjectTemplates.load()
    @State private var name = ProjectTemplates.defaultName()

    /// The same folder icon the file list shows.
    private static let folderIcon = NSImage(named: NSImage.folderName) ?? NSImage()

    private var s: CGFloat { UIScale.value(textSize) }
    private var idx: Int { min(max(selected, 0), templates.count - 1) }
    private var plan: [String] { ProjectTemplates.plan(templates[idx].folders) }
    private var location: URL { app.active.currentURL }

    private var problem: String? {
        let n = name.trimmingCharacters(in: .whitespaces)
        if n.isEmpty { return L10n.tr("The name cannot be empty.") }
        if n.contains("/") || n.contains(":") { return L10n.tr("The name cannot contain \"/\" or \":\".") }
        if FileManager.default.fileExists(atPath: location.appending(path: n).path) { return L10n.tr("\"\(n)\" already exists in this folder.") }
        if plan.contains(where: { $0.contains(":") }) { return L10n.tr("A folder name cannot contain \":\".") }
        if Set(plan).count != plan.count { return L10n.tr("Two folders have the same name.") }
        return nil
    }

    private var summary: String {
        switch plan.count {
        case 0: return L10n.tr("with no folders")
        case 1: return L10n.tr("with 1 folder")
        default: return L10n.tr("with \(plan.count) folders")
        }
    }

    private func addTemplate() {
        var n = "Custom"
        var i = 2
        while templates.contains(where: { $0.name == n }) { n = "Custom \(i)"; i += 1 }
        templates.append(ProjectTemplate(name: n, folders: []))
        selected = templates.count - 1
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(L10n.tr("New Project Folder")).font(.system(size: 22 * s))

            VStack(alignment: .leading, spacing: 6) {
                Text(L10n.tr("Template")).foregroundStyle(.secondary)
                SegmentedChoice(options: templates.map { $0.builtIn ? L10n.key($0.name) : $0.name } + [L10n.tr("+ New")],
                                selection: Binding(get: { idx }, set: { new in
                                    if new >= templates.count { addTemplate() } else { selected = new }
                                }), scale: s, accent: true)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(L10n.tr("Name")).foregroundStyle(.secondary)
                TextField("", text: $name).textFieldStyle(PathsTextFieldStyle(scale: s))
                Text(L10n.tr("Replace Client and Project. The current month is added for you."))
                    .font(.system(size: 12 * s)).foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(L10n.tr("Folders to create")).foregroundStyle(.secondary)
                    Spacer()
                    if templates[idx].builtIn {
                        Button(L10n.tr("Reset template")) {
                            if var d = ProjectTemplates.defaults.first(where: { $0.name == templates[idx].name }) {
                                d.id = templates[idx].id
                                templates[idx] = d
                            }
                        }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                    } else {
                        Button(L10n.tr("Delete template")) {
                            templates.remove(at: idx)
                            selected = max(0, idx - 1)
                        }
                        .buttonStyle(.plain).foregroundStyle(Color.red)
                    }
                }
                VStack(alignment: .leading, spacing: 0) {
                    if templates[idx].folders.isEmpty {
                        Text(L10n.tr("No folders. Only the project folder is created."))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 14 * s).padding(.top, 18 * s)
                    }
                    List {
                        ForEach($templates[idx].folders) { $f in
                            HStack(spacing: 8) {
                                ProjectCheck(isOn: $f.on, scale: s)
                                Image(nsImage: Self.folderIcon)
                                    .resizable()
                                    .interpolation(.high)
                                    .frame(width: 18 * s, height: 18 * s)
                                TextField(L10n.tr("Folder name"), text: $f.name).textFieldStyle(.plain)
                                Spacer(minLength: 4)
                                Button {
                                    f.level = f.level == 0 ? 1 : 0
                                } label: {
                                    Image(systemName: f.level == 0 ? "arrow.turn.down.right" : "arrow.turn.up.left")
                                }
                                .buttonStyle(.plain).foregroundStyle(.secondary)
                                .help(f.level == 0 ? L10n.tr("Make sub-folder") : L10n.tr("Move out of sub-folder"))
                                Button {
                                    let id = f.id
                                    templates[idx].folders.removeAll { $0.id == id }
                                } label: { Image(systemName: "xmark") }
                                .buttonStyle(.plain).foregroundStyle(.secondary)
                                .help(L10n.tr("Remove from template"))
                            }
                            .padding(.leading, f.level == 1 ? 26 * s : 0)
                            .padding(.vertical, 5 * s)
                            .padding(.horizontal, 5 * s)
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                            .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
                        }
                        .onMove { templates[idx].folders.move(fromOffsets: $0, toOffset: $1) }
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                    .environment(\.defaultMinListRowHeight, 0)
                    .padding(.top, templates[idx].folders.isEmpty ? 0 : 7 * s)
                    Button(L10n.tr("+ Add folder")) {
                        templates[idx].folders.append(ProjectFolder(name: "New Folder"))
                    }
                    .buttonStyle(.plain).foregroundStyle(Color.filetor)
                    .padding(.leading, 38 * s).padding(.bottom, 12 * s)
                }
                .frame(height: 250 * s)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.03)))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.15)))
                Text(L10n.tr("Click a name to rename, drag to reorder."))
                    .font(.system(size: 12 * s)).foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(L10n.tr("Location")).foregroundStyle(.secondary)
                Text((location.path as NSString).abbreviatingWithTildeInPath)
                    .lineLimit(1).truncationMode(.middle)
                    .padding(.horizontal, 10 * s).padding(.vertical, 6 * s)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(0.03)))
                    .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Color.primary.opacity(0.15)))
                if let problem {
                    Text(problem).foregroundStyle(Color.orange)
                } else {
                    Text(L10n.tr("Creates “\(name.trimmingCharacters(in: .whitespaces))” \(summary) in the active pane."))
                        .font(.system(size: 12 * s)).foregroundStyle(.secondary)
                }
            }

            HStack(spacing: 12) {
                Spacer()
                Button(L10n.tr("Cancel")) { dismiss() }
                    .buttonStyle(PathsButtonStyle(scale: s))
                    .keyboardShortcut(.cancelAction)
                Button(L10n.tr("Create")) {
                    app.createProject(name: name.trimmingCharacters(in: .whitespaces), folders: plan)
                    dismiss()
                }
                .buttonStyle(PathsButtonStyle(scale: s, prominent: true))
                .keyboardShortcut(.defaultAction)
                .disabled(problem != nil)
            }
        }
        .font(.system(size: 13 * s))
        .padding(28)
        .frame(width: 520 * s)
        .onChange(of: templates) { _, new in ProjectTemplates.save(new) }
    }
}

/// Checkbox of the project template list: filled with the accent colour when on.
private struct ProjectCheck: View {
    @Binding var isOn: Bool
    var scale: CGFloat

    var body: some View {
        Button { isOn.toggle() } label: {
            RoundedRectangle(cornerRadius: 4)
                .fill(isOn ? Color.filetor : Color(nsColor: .controlBackgroundColor))
                .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Color.primary.opacity(isOn ? 0 : 0.3), lineWidth: 1))
                .overlay {
                    if isOn {
                        Image(systemName: "checkmark")
                            .font(.system(size: 9 * scale, weight: .bold))
                            .foregroundStyle(.white)
                    }
                }
                .frame(width: 16 * scale, height: 16 * scale)
        }
        .buttonStyle(.plain)
    }
}
