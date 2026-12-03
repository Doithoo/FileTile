import SwiftUI

private enum CropRatio: String, CaseIterable {
    case free, original, square = "1:1", landscape = "4:3", photo = "3:2", wide = "16:9", portrait = "3:4", tall = "9:16"
    var title: String {
        switch self { case .free: L10n.tr("Free"); case .original: L10n.tr("Original Ratio"); default: rawValue }
    }
    func value(_ size: CGSize) -> CGFloat? {
        switch self {
        case .free: nil
        case .original: size.width/size.height
        case .square: 1
        case .landscape: 4/3
        case .photo: 3/2
        case .wide: 16/9
        case .portrait: 3/4
        case .tall: 9/16
        }
    }
}

struct CropResizeSheet: View {
    let url: URL
    let app: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var preview: ImageCrop.Preview?
    @State private var crop = CGRect.zero
    @State private var ratio = CropRatio.free
    @State private var width = ""
    @State private var height = ""
    @State private var linked = true
    @State private var saving = false
    @State private var error: String?

    private var valid: Bool { ImageCrop.validOutput(Int(width) ?? 0, Int(height) ?? 0) }
    private func select(_ rect: CGRect) {
        // Moving the crop must not discard a custom export size.
        if rect.size != crop.size { width = String(Int(rect.width)); height = String(Int(rect.height)) }
        crop = rect
    }
    private func field(_ horizontal: Bool) -> Binding<String> {
        Binding(get: { horizontal ? width : height }, set: { value in
            if horizontal { width = value } else { height = value }
            guard linked, !crop.isEmpty, let n = Int(value), (1...32768).contains(n) else { return }
            if horizontal { height = String(max(1, Int((CGFloat(n)*crop.height/crop.width).rounded()))) }
            else { width = String(max(1, Int((CGFloat(n)*crop.width/crop.height).rounded()))) }
        })
    }
    private func reset(_ image: ImageCrop.Preview) {
        ratio = .free; linked = true
        crop = CGRect(origin: .zero, size: image.source.size)
        width = String(Int(crop.width)); height = String(Int(crop.height)); error = nil
    }
    var body: some View {
        let screen = (NSApp.keyWindow?.screen ?? NSScreen.main)?.visibleFrame.size ?? CGSize(width: 1024, height: 768)
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(L10n.tr("Crop and Resize")).font(.headline)
                Spacer()
                Text(url.lastPathComponent).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            if let preview {
                CropCanvas(preview: preview, crop: Binding(get: { crop }, set: select), ratio: ratio.value(preview.source.size))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .accessibilityLabel(L10n.tr("Crop selection"))
                    .help(L10n.tr("Drag to select an area. Drag a corner to resize or drag inside the selection to move it."))
                HStack {
                    Picker(L10n.tr("Crop Ratio"), selection: $ratio) {
                        ForEach(CropRatio.allCases, id: \.self) { Text($0.title).tag($0) }
                    }.fixedSize()
                    .onChange(of: ratio) { _, value in
                        if value != .free { select(CropGeometry.centered(in: CGRect(origin: .zero, size: preview.source.size), ratio: value.value(preview.source.size))) }
                    }
                    Text("\(Int(crop.width)) × \(Int(crop.height)) px").monospacedDigit()
                    Spacer()
                    Text("\(Int(preview.source.size.width)) × \(Int(preview.source.size.height)) px")
                        .foregroundStyle(.secondary).help(L10n.tr("Original dimensions"))
                }
                HStack {
                    Text(L10n.tr("Resize to"))
                    TextField(L10n.tr("Width"), text: field(true)).frame(width: 65)
                    Text("×")
                    TextField(L10n.tr("Height"), text: field(false)).frame(width: 65)
                    Text("px").foregroundStyle(.secondary)
                    Toggle(isOn: $linked) { Image(systemName: linked ? "lock" : "lock.open") }
                        .toggleStyle(.button).help(L10n.tr("Keep crop proportions")).accessibilityLabel(L10n.tr("Keep crop proportions"))
                        .onChange(of: linked) { _, on in if on { field(true).wrappedValue = width } }
                    Menu(L10n.tr("Sizes")) {
                        ForEach([100, 75, 50, 25], id: \.self) { percent in
                            Button("\(percent)%") {
                                width = String(max(1, Int((crop.width*CGFloat(percent)/100).rounded())))
                                height = String(max(1, Int((crop.height*CGFloat(percent)/100).rounded())))
                            }
                        }
                    }.fixedSize()
                    Spacer()
                    Text(preview.source.format.rawValue).font(.caption).foregroundStyle(.secondary)
                }
                if !valid { Text(L10n.tr("Use 1–32,768 pixels per side and up to 80 megapixels.")).foregroundStyle(.secondary).font(.caption) }
                if preview.source.frames > 1 { Text(L10n.tr("The copy contains one still image.")).font(.caption).foregroundStyle(.secondary) }
            } else {
                Spacer()
                if error == nil { ProgressView().frame(maxWidth: .infinity) }
                Spacer()
            }
            if let error { Text(error).foregroundStyle(.red).font(.callout).textSelection(.enabled) }
            HStack {
                Button(L10n.tr("Reset")) { if let preview { reset(preview) } }.disabled(preview == nil)
                Spacer()
                if saving { ProgressView().controlSize(.small) }
                Button(L10n.tr("Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(L10n.tr("Save Copy")) { save() }.keyboardShortcut(.defaultAction)
                    .disabled(preview == nil || !valid)
            }
        }
        .padding(16)
        .frame(width: min(860, screen.width-64), height: min(650, screen.height-100))
        .disabled(saving)
        .interactiveDismissDisabled(saving)
        .task(id: url) {
            do {
                let value = try await Task.detached(priority: .userInitiated) { try ImageCrop.preview(url) }.value
                guard !Task.isCancelled else { return }
                preview = value; reset(value)
            } catch { self.error = error.localizedDescription }
        }
    }
    private func save() {
        guard !saving, let preview, valid, let w = Int(width), let h = Int(height) else { return }
        saving = true; error = nil
        Task {
            do {
                try await app.saveCrop(url, source: preview.source, crop: crop, width: w, height: h)
                dismiss()
            } catch { self.error = error.localizedDescription }
            saving = false
        }
    }
}
