import SwiftUI

struct MenuView: View {
    @Bindable var model: GlowModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header

            if model.needsScreenAccess {
                screenAccess
            }

            HStack(spacing: 8) {
                Image(systemName: "sun.min")
                Slider(value: $model.brightness, in: 0.05...1)
                    .accessibilityLabel("Brightness")
                Image(systemName: "sun.max")
            }
            .foregroundStyle(.secondary)

            Toggle(isOn: $model.syncKeyboard) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Keyboard")
                    Text(model.keyboard.status.text)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .toggleStyle(.switch)

            if model.displays.count > 1 {
                Picker("Display", selection: $model.displayID) {
                    ForEach(model.displays) { display in
                        Text(display.name).tag(display.id)
                    }
                }
            }

            if !model.strip.isConnected {
                nearby
            }

            Divider()

            HStack {
                if model.strip.isConnected {
                    Button("Forget Strip") { model.strip.forget() }
                }
                Spacer()
                Button("Quit") { NSApplication.shared.terminate(nil) }
                    .keyboardShortcut("q")
            }
        }
        .padding(16)
        .frame(width: 300)
    }

    private var header: some View {
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(model.isOn ? model.color.swiftUI : Color.secondary.opacity(0.2))
                .overlay {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(.primary.opacity(0.1))
                }
                .frame(width: 36, height: 36)

            VStack(alignment: .leading, spacing: 2) {
                Text("Colorcast")
                    .font(.headline)
                Text(model.strip.status.text)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Toggle("Sync with screen", isOn: $model.isOn)
                .toggleStyle(.switch)
                .labelsHidden()
        }
    }

    private var screenAccess: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Allow Screen Recording so Colorcast can see your screen's colours.")
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Open Settings") { model.openScreenRecordingSettings() }
                Button("Reopen App") { model.relaunch() }
            }
        }
    }

    private var nearby: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Nearby")
                .font(.caption)
                .foregroundStyle(.secondary)

            if model.strip.nearby.isEmpty {
                Text("Close the strip's phone app so your Mac can connect.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            ForEach(model.strip.nearby.prefix(6)) { device in
                Button {
                    model.strip.connect(to: device.id)
                } label: {
                    Label(device.name, systemImage: device.isLikelyStrip ? "lightbulb.led" : "dot.radiowaves.right")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
        }
    }
}

private extension RGB {
    var swiftUI: Color { Color(red: r, green: g, blue: b) }
}
