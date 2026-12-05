import Foundation

/// A value owned by one tab and location. Old global preferences seed untouched locations.
struct ListColumnLayout: Codable, Equatable {
    var visible: Set<String>
    var order: [String]
    var widths: [String: Double]

    static let standardOrder = ["name", "folder", "tags", "modified", "created", "lastOpened", "added", "kind", "size"]
    static let initial = initial(from: .standard)

    static func initial(from defaults: UserDefaults) -> Self {
        let optional = Set(standardOrder.dropFirst(2))
        var order = ["name"]
        for id in (defaults.stringArray(forKey: "columnOrder") ?? []) + standardOrder
        where standardOrder.contains(id) && !order.contains(id) { order.append(id) }
        let visible = Set(defaults.stringArray(forKey: "fileColumns") ?? ["modified", "kind", "size", "tags"])
        let widths = (defaults.dictionary(forKey: "columnWidths") as? [String: Double] ?? [:])
            .filter { $0.key != "name" && standardOrder.contains($0.key) && $0.value.isFinite && $0.value > 0 }
        return Self(visible: optional.intersection(visible), order: order, widths: widths)
    }
}
