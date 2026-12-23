import CoreAudio
import SwiftUI

/// Opens a system menu under a view. SwiftUI's own `Menu` opens on mouse-down, and the first time
/// it is slow enough that releasing the button closes it again; this one opens on release.
private final class PopUpMenu: NSObject, ObservableObject {
    let anchor = NSView()
    private var onSelect: ((AudioObjectID) -> Void)?

    func show(_ devices: [OutputDevice], selected: AudioObjectID, onSelect: @escaping (AudioObjectID) -> Void) {
        self.onSelect = onSelect
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.addItem(.sectionHeader(title: L("播放设备", "Output Device")))
        for device in devices {
            let item = menu.addItem(withTitle: device.name, action: #selector(pick), keyEquivalent: "")
            item.target = self
            item.tag = Int(device.id)
            item.state = device.id == selected ? .on : .off
        }
        // After SwiftUI has finished handling the click: showing a menu blocks until it closes.
        DispatchQueue.main.async { [anchor] in
            guard anchor.window != nil else { return }
            menu.popUp(positioning: nil, at: NSPoint(x: -8, y: anchor.isFlipped ? anchor.bounds.maxY + 6 : -6), in: anchor)
        }
    }

    @objc private func pick(_ item: NSMenuItem) { onSelect?(AudioObjectID(item.tag)) }
}

private struct MenuAnchor: NSViewRepresentable {
    let view: NSView
    func makeNSView(context: Context) -> NSView { view }
    func updateNSView(_ view: NSView, context: Context) {}
}

/// The current output device; click to pick another one.
private struct OutputMenu: View {
    @ObservedObject var mixer: Mixer
    @StateObject private var menu = PopUpMenu()

    private var name: String {
        mixer.outputDevices.first { $0.id == mixer.outputDevice }?.name
            ?? CA.deviceName(mixer.outputDevice) ?? L("未知设备", "Unknown device")
    }

    var body: some View {
        Button {
            menu.show(mixer.outputDevices, selected: mixer.outputDevice) { mixer.selectOutput($0) }
        } label: {
            HStack(spacing: 4) {
                Text(name).lineLimit(1)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 8, weight: .semibold))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(MenuAnchor(view: menu.anchor))
        .help(L("选择播放声音的设备", "Choose where sound plays"))
        .accessibilityLabel(L("播放设备：\(name)", "Output device: \(name)"))
    }
}

struct MixerView: View {
    @ObservedObject var mixer: Mixer

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                OutputMenu(mixer: mixer)
                Spacer()
                Button(L("全部重置", "Reset All")) { mixer.resetAll() }
                    .buttonStyle(.plain)
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .padding(.horizontal, Style.inset)
            .padding(.top, 4)
            .padding(.bottom, 2)
            if let error = mixer.outputError {
                Text(error).font(.caption).foregroundStyle(.red).padding(.horizontal, Style.inset)
            }

            Group {
                if mixer.visibleEntries.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "speaker.zzz").font(.title).foregroundStyle(.tertiary)
                        Text(L("当前没有应用在播放声音", "No app is playing sound")).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 28)
                } else {
                    ScrollView {
                        VStack(spacing: 0) {
                            ForEach(mixer.visibleEntries) { entry in
                                AppRow(entry: entry, mixer: mixer)
                            }
                        }
                        .background(GeometryReader { proxy in
                            Color.clear.preference(key: ListHeightKey.self, value: proxy.size.height)
                        })
                    }
                    // A definite height (not a flexible max) so the window knows how tall to be.
                    .frame(height: min(max(mixer.listHeight, 1), 420))
                    .onPreferenceChange(ListHeightKey.self) { if abs(mixer.listHeight - $0) > 0.5 { mixer.listHeight = $0 } }
                }
            }
        }
    }
}

private struct ListHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

private struct AppRow: View {
    @ObservedObject var entry: AppEntry
    let mixer: Mixer

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                Image(nsImage: entry.icon)
                    .resizable()
                    .frame(width: 32, height: 32)
                    .opacity(entry.muted ? 0.45 : 1)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) {
                        Text(entry.name).lineLimit(1)
                        if entry.isPlaying {
                            Image(systemName: "waveform")
                                .font(.caption)
                                .foregroundStyle(.green)
                                .help(L("正在播放", "Playing"))
                        }
                        Spacer(minLength: 4)
                        Text("\(Int((entry.volume * 100).rounded()))%")
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(entry.volume > 1.001 ? .orange : .secondary)
                            .onTapGesture(count: 2) { mixer.setVolume(entry, 1) }
                            .help(L("双击恢复 100%", "Double-click for 100%"))
                    }
                    HStack(spacing: 8) {
                        Button { mixer.toggleMute(entry) } label: {
                            Image(systemName: entry.muted ? "speaker.slash.fill" : speakerSymbol)
                                .frame(width: 20, height: 16, alignment: .leading)
                                .foregroundStyle(entry.muted ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(entry.muted ? L("取消静音", "Unmute") : L("静音", "Mute"))
                        .accessibilityLabel(entry.muted ? L("取消静音", "Unmute") : L("静音", "Mute"))
                        Slider(
                            value: Binding(
                                get: { Double(entry.volume) },
                                set: { mixer.setVolume(entry, Float($0)) }
                            ),
                            in: 0...Double(Mixer.maxVolume)
                        )
                        .controlSize(.small)
                        .disabled(entry.muted)
                        .accessibilityLabel(entry.name)
                    }
                }
            }

            if let error = entry.errorText {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .padding(.leading, 42)
            }
        }
        .padding(.horizontal, Style.inset)
        .padding(.vertical, 7)
    }

    private var speakerSymbol: String {
        switch entry.volume {
        case ..<0.01: return "speaker.fill"
        case ..<0.34: return "speaker.wave.1.fill"
        case ..<0.67: return "speaker.wave.2.fill"
        default: return "speaker.wave.3.fill"
        }
    }
}
