import SwiftUI

/// Shared look: one calm surface like the system's own menu bar panels. Color is left to the data.
enum Style {
    static let width: CGFloat = 340
    static let margin: CGFloat = 8
    /// Inset of row content from the row's edge; the highlight fills the row.
    static let inset: CGFloat = 10
    static let rowRadius: CGFloat = 8

    private static func dynamic(light: NSColor, dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light })
    }
    /// Lets only a hint of the wallpaper through the glass, so it never competes with the content.
    static let surface = dynamic(light: NSColor(white: 0.97, alpha: 0.8), dark: NSColor(white: 0.13, alpha: 0.78))
    static let selectedTab = dynamic(light: NSColor(white: 1, alpha: 0.95), dark: NSColor(white: 1, alpha: 0.18))
}

final class Hover: ObservableObject { @Published var isOver = false }

/// Soft rounded highlight under the pointer, as in menus.
private struct RowHighlight: ViewModifier {
    @StateObject private var hover = Hover()

    func body(content: Content) -> some View {
        content
            .background(.primary.opacity(hover.isOver ? 0.07 : 0), in: RoundedRectangle(cornerRadius: Style.rowRadius, style: .continuous))
            .onHover { hover.isOver = $0 }
    }
}

extension View {
    func rowHighlight() -> some View { modifier(RowHighlight()) }
}

/// A menu-like line: text on the left, shortcut on the right.
struct MenuRow: View {
    let title: String
    var shortcut = ""
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack {
                Text(title)
                Spacer()
                Text(shortcut).foregroundStyle(.secondary)
            }
            .padding(.horizontal, Style.inset)
            .frame(height: 26)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .rowHighlight()
    }
}

struct TabSwitch: View {
    @Binding var selection: PanelTab
    let tabs: [(PanelTab, String)]

    var body: some View {
        HStack(spacing: 0) {
            ForEach(tabs, id: \.0) { tab, title in
                let selected = tab == selection
                Button { selection = tab } label: {
                    Text(title)
                        .fontWeight(selected ? .medium : .regular)
                        .foregroundStyle(selected ? .primary : .secondary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 24)
                        .background { if selected { Capsule().fill(Style.selectedTab).shadow(color: .black.opacity(0.12), radius: 1.5, y: 0.5) } }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(2)
        .background(.primary.opacity(0.06), in: Capsule())
    }
}
