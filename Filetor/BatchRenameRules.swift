import Foundation

/// A session freezes the clock and source metadata so typing never changes numbering or dates.
nonisolated struct RenameSession {
    struct Source {
        let url: URL
        let stem: String
        let ext: String
        init(_ url: URL) {
            self.url = url
            let name = url.lastPathComponent
            let directory = (try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey]))
            let suffix = directory?.isDirectory == true && directory?.isPackage != true ? "" : (name as NSString).pathExtension
            ext = suffix
            stem = suffix.isEmpty ? name : String(name.dropLast(suffix.count + 1))
        }
    }
    let sources: [Source]
    let clock: [String: String]

    init(_ urls: [URL], date: Date = Date(), timeZone: TimeZone = .current) {
        sources = urls.map(Source.init)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let year = String(format: "%04d", parts.year!), month = String(format: "%02d", parts.month!)
        let day = String(format: "%02d", parts.day!)
        clock = ["Y": year, "M": month, "D": day, "YMD": year + month + day,
                 "hms": String(format: "%02d%02d%02d", parts.hour!, parts.minute!, parts.second!)]
    }
}

nonisolated private enum RenamePart {
    case literal(String), name, ext, parent, counter, slice(Int, Int)

    static func parse(_ template: String, clock: [String: String]) throws -> [Self] {
        var parts: [Self] = [], text = "", i = template.startIndex
        while i < template.endIndex {
            let c = template[i]; i = template.index(after: i)
            guard c == "[" else { text.append(c); continue }
            if i < template.endIndex, template[i] == "[" { text += "["; i = template.index(after: i); continue }
            if !text.isEmpty { parts.append(.literal(text)); text = "" }
            guard let end = template[i...].firstIndex(of: "]") else {
                throw FileOperationSafety.failure(L10n.tr("Close the marker with ] or type [[ for a literal bracket."))
            }
            let token = String(template[i..<end])
            switch token {
            case "N": parts.append(.name)
            case "E": parts.append(.ext)
            case "P": parts.append(.parent)
            case "C": parts.append(.counter)
            default:
                if let value = clock[token] { parts.append(.literal(value)) }
                else {
                    let bounds = token.dropFirst().split(separator: "-", omittingEmptySubsequences: false)
                    guard token.hasPrefix("N"), bounds.count == 2, let a = Int(bounds[0]), let b = Int(bounds[1]), a >= 1, b >= a else {
                        throw FileOperationSafety.failure(L10n.tr("Invalid template marker: [\(token)]"))
                    }
                    parts.append(.slice(a, b))
                }
            }
            i = template.index(after: end)
        }
        if !text.isEmpty { parts.append(.literal(text)) }
        return parts
    }

    func render(_ source: RenameSession.Source, _ number: String) -> String {
        switch self {
        case .literal(let text): text
        case .name: source.stem
        case .ext: source.ext
        case .parent: source.url.deletingLastPathComponent().lastPathComponent
        case .counter: number
        case .slice(let a, let b): String(source.stem.dropFirst(a - 1).prefix(b - a + 1))
        }
    }
}

nonisolated struct BatchRenameRules: Equatable {
    enum LetterCase: CaseIterable {
        case unchanged, upper, lower, title
        var label: String {
            switch self {
            case .unchanged: L10n.tr("Unchanged")
            case .upper: L10n.tr("Uppercase")
            case .lower: L10n.tr("Lowercase")
            case .title: L10n.tr("Capitalize words")
            }
        }
        func apply(_ text: String) -> String {
            switch self {
            case .unchanged: text
            case .upper: text.uppercased()
            case .lower: text.lowercased()
            case .title: text.capitalized
            }
        }
    }
    var name = "[N]", ext = "[E]", find = "", replacement = ""
    var matchCase = false, firstOnly = false, regex = false, includeExtension = false
    var letterCase = LetterCase.unchanged
    var start = "1", step = "1", digits = 1

    struct Row: Identifiable {
        let url: URL
        let name: String
        var id: URL { url }
        var changed: Bool { url.lastPathComponent != name }
    }
    struct Preview {
        let rows: [Row]
        let problem: String?
        var canApply: Bool { problem == nil && rows.contains(where: \.changed) }
    }

    func preview(_ session: RenameSession) throws -> Preview {
        let stemParts = try RenamePart.parse(name, clock: session.clock)
        let extParts = try RenamePart.parse(ext, clock: session.clock)
        let usesCounter = (stemParts + extParts).contains { if case .counter = $0 { true } else { false } }
        let first = Int(start), increment = Int(step)
        guard !usesCounter || (first != nil && increment != nil && (1...18).contains(digits)) else {
            throw FileOperationSafety.failure(L10n.tr("Enter whole numbers for counter start and step."))
        }
        let search: NSRegularExpression?
        if find.isEmpty { search = nil }
        else {
            let alternatives = find.split(separator: "|").map { NSRegularExpression.escapedPattern(for: String($0)) }
            let pattern = regex ? find : alternatives.joined(separator: "|")
            guard !pattern.isEmpty, let compiled = try? NSRegularExpression(pattern: pattern, options: matchCase ? [] : [.caseInsensitive]) else {
                throw FileOperationSafety.failure(L10n.tr("The search pattern is invalid."))
            }
            search = compiled
        }
        let replacementTemplate = regex ? replacement : NSRegularExpression.escapedTemplate(for: replacement)
        func transform(_ input: String) -> String {
            guard let search else { return letterCase.apply(input) }
            let range = NSRange(input.startIndex..., in: input)
            if firstOnly {
                guard let match = search.firstMatch(in: input, range: range) else { return letterCase.apply(input) }
                let value = search.replacementString(for: match, in: input, offset: 0, template: replacementTemplate)
                return letterCase.apply((input as NSString).replacingCharacters(in: match.range, with: value))
            }
            return letterCase.apply(search.stringByReplacingMatches(in: input, range: range, withTemplate: replacementTemplate))
        }
        var rows: [Row] = [], current = first ?? 0
        for (index, source) in session.sources.enumerated() {
            try Task.checkCancellation()
            var number = ""
            if usesCounter {
                if index > 0 {
                    let next = current.addingReportingOverflow(increment!)
                    guard !next.overflow else { throw FileOperationSafety.failure(L10n.tr("The counter exceeds the supported range.")) }
                    current = next.partialValue
                }
                let magnitude = String(current.magnitude)
                number = (current < 0 ? "-" : "") + String(repeating: "0", count: max(0, digits - magnitude.count)) + magnitude
            }
            let stem = stemParts.map { $0.render(source, number) }.joined()
            let suffix = extParts.map { $0.render(source, number) }.joined()
            let tail = suffix.isEmpty ? "" : "." + suffix
            let result = includeExtension ? transform(stem + tail) : transform(stem) + tail
            rows.append(Row(url: source.url, name: result))
        }
        for row in rows where !FileOperationSafety.validName(row.name) || row.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return Preview(rows: rows, problem: L10n.tr("Invalid new name for “\(row.url.lastPathComponent)”."))
        }
        let moves = rows.filter(\.changed).map { (from: $0.url, to: $0.url.deletingLastPathComponent().appendingPathComponent($0.name)) }
        do { try RenameTransaction.validate(moves) }
        catch { return Preview(rows: rows, problem: error.localizedDescription) }
        return Preview(rows: rows, problem: nil)
    }
}
