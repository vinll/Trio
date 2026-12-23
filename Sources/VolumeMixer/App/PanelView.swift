import SwiftUI

/// The popup under the menu bar icon.
struct PanelView: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject var snap: SnapCoordinator
    let mixer: Mixer
    let monitor: SystemMonitor
    let openSettings: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            TabSwitch(selection: $settings.tab, tabs: [(.volume, L("应用音量", "Volume")), (.monitor, L("系统监控", "Monitor"))])
                .padding(.horizontal, 4)
                .padding(.top, 4)
                .padding(.bottom, 8)

            switch settings.tab {
            case .monitor: MonitorView(monitor: monitor)
            case .volume: MixerView(mixer: mixer)
            }

            Divider().padding(.horizontal, Style.inset).padding(.vertical, 6)

            if let note = snap.hotkeyNote {
                Label(note, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, Style.inset)
                    .padding(.bottom, 4)
            }
            MenuRow(title: L("截屏", "Take Screenshot"), shortcut: snap.hotkeyText) { snap.captureFromUI() }
            if snap.pinCount > 0 {
                MenuRow(title: L("关闭全部屏幕贴图（\(snap.pinCount)）", "Close All Pinned Images (\(snap.pinCount))")) { snap.closeAllPins() }
            }
            MenuRow(title: L("设置…", "Settings…"), action: openSettings)
        }
        .padding(Style.margin)
        .frame(width: Style.width)
        .fixedSize(horizontal: false, vertical: true)
        .background { Style.surface.ignoresSafeArea() }
    }
}
