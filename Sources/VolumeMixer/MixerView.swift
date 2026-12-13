import SwiftUI

struct MixerView: View {
    @ObservedObject var mixer: Mixer

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("应用音量").font(.headline)
                Spacer()
                Label(mixer.outputDeviceName, systemImage: "hifispeaker")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            Divider()

            if mixer.visibleEntries.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "speaker.slash").font(.title2).foregroundStyle(.secondary)
                    Text("当前没有应用在播放声音").foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 28)
            } else {
                ScrollView {
                    VStack(spacing: 2) {
                        ForEach(mixer.visibleEntries) { entry in
                            AppRow(entry: entry, mixer: mixer)
                        }
                    }
                    .padding(.vertical, 6)
                    .background(GeometryReader { proxy in
                        Color.clear.preference(key: ListHeightKey.self, value: proxy.size.height)
                    })
                }
                // A definite height (not a flexible max) so the window knows how tall to be.
                .frame(height: min(max(mixer.listHeight, 1), 420))
                .onPreferenceChange(ListHeightKey.self) { if abs(mixer.listHeight - $0) > 0.5 { mixer.listHeight = $0 } }
            }

            Divider()

            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("显示所有音频应用", isOn: $mixer.showAllApps)
                    Toggle("开机自动启动", isOn: Binding(
                        get: { mixer.launchAtLogin },
                        set: { mixer.setLaunchAtLogin($0) }
                    ))
                    if let note = mixer.loginItemNote {
                        Text(note).foregroundStyle(.orange)
                    }
                }
                .toggleStyle(.checkbox)
                .font(.caption)
                Spacer()
                Button("全部重置") { mixer.resetAll() }
                    .buttonStyle(.borderless)
                    .font(.caption)
                Button("退出") { NSApp.terminate(nil) }
                    .buttonStyle(.borderless)
                    .font(.caption)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
        }
        .frame(width: 360)
        .onAppear { mixer.refreshLoginItemStatus() }
        .fixedSize(horizontal: false, vertical: true)
        .background(WindowFitter(trigger: "\(mixer.listHeight)|\(mixer.visibleEntries.map(\.id))"))
    }
}

private struct ListHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// MenuBarExtra windows grow with their content but don't reliably shrink back.
/// Whenever the content changes, resize the hosting window to the content's fitting
/// size, keeping its top edge pinned under the menu bar.
private struct WindowFitter: NSViewRepresentable {
    let trigger: String

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        DispatchQueue.main.async {
            guard let window = view.window, let content = window.contentView else { return }
            let fitting = content.fittingSize
            guard fitting.height > 1 else { return }
            let target = window.frameRect(forContentRect: NSRect(origin: .zero, size: fitting)).size
            var frame = window.frame
            guard abs(frame.height - target.height) > 0.5 || abs(frame.width - target.width) > 0.5 else { return }
            frame.origin.y += frame.height - target.height
            frame.size = target
            window.setFrame(frame, display: true)
        }
    }
}

private struct AppRow: View {
    @ObservedObject var entry: AppEntry
    let mixer: Mixer

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                Image(nsImage: entry.icon)
                    .resizable()
                    .frame(width: 26, height: 26)
                    .opacity(entry.muted ? 0.45 : 1)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text(entry.name).lineLimit(1)
                        if entry.isPlaying {
                            Image(systemName: "waveform")
                                .font(.caption2)
                                .foregroundStyle(.green)
                                .help("正在播放")
                        }
                    }
                    Slider(
                        value: Binding(
                            get: { Double(entry.volume) },
                            set: { mixer.setVolume(entry, Float($0)) }
                        ),
                        in: 0...Double(Mixer.maxVolume)
                    )
                    .controlSize(.small)
                    .disabled(entry.muted)
                }

                Text("\(Int((entry.volume * 100).rounded()))%")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(entry.volume > 1.001 ? .orange : .secondary)
                    .frame(width: 38, alignment: .trailing)
                    .onTapGesture(count: 2) { mixer.setVolume(entry, 1) }
                    .help("双击恢复 100%")

                Button {
                    mixer.toggleMute(entry)
                } label: {
                    Image(systemName: entry.muted ? "speaker.slash.fill" : speakerSymbol)
                        .frame(width: 18)
                        .foregroundStyle(entry.muted ? .red : .primary)
                }
                .buttonStyle(.borderless)
                .help(entry.muted ? "取消静音" : "静音")
            }

            if let error = entry.errorText {
                Text(error)
                    .font(.caption2)
                    .foregroundStyle(.red)
                    .padding(.leading, 36)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 5)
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
