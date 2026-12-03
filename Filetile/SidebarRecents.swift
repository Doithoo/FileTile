import SwiftUI

struct SidebarRecents: View {
    let app: AppModel
    let scale: CGFloat

    var body: some View {
        Button { app.active.navigate(to: PaneModel.recentsURL) } label: {
            HStack(spacing: 8 * scale) {
                Image(systemName: "clock").font(.system(size: 12.5 * scale))
                    .foregroundStyle(Color.filetile).frame(width: 20 * scale)
                Text(L10n.tr("Recents")).font(.system(size: 13 * scale))
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8).padding(.vertical, 5 * scale)
            .background(RoundedRectangle(cornerRadius: 7).fill(app.active.isRecents ? Color.primary.opacity(0.09) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("sidebar-recents")
        .toolbarHelp(L10n.tr("Show files and folders recently opened in Filetile"))
    }
}
