import SwiftUI

struct PanelView: View {
    @ObservedObject var mixer: Mixer

    static let width: CGFloat = 330
    private static let rowHeight: CGFloat = 62
    private static let visibleRows = 7

    var body: some View {
        VStack(spacing: 0) {
            MasterView(mixer: mixer)
            Divider().padding(.horizontal, 16)
            if mixer.permission != .granted { PermissionView(mixer: mixer) }
            if mixer.rows.isEmpty {
                EmptyAppsView()
            } else if mixer.rows.count > Self.visibleRows {
                ScrollView { list }.frame(height: Self.rowHeight * (CGFloat(Self.visibleRows) + 0.5))
            } else {
                list
            }
            Divider().padding(.horizontal, 16)
            FooterView(mixer: mixer)
        }
        .frame(width: Self.width)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var list: some View {
        VStack(spacing: 0) {
            ForEach(mixer.rows) { row in
                AppRowView(mixer: mixer, row: row, level: mixer.level(row.id)).frame(height: Self.rowHeight)
            }
        }
        .padding(.vertical, 6)
    }
}

private struct MasterView: View {
    @ObservedObject var mixer: Mixer

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Menu {
                ForEach(mixer.devices) { device in
                    Button { mixer.selectOutput(device) } label: {
                        Label(device.name, systemImage: device.id == mixer.output?.id ? "checkmark" : device.symbol)
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: mixer.output?.symbol ?? "speaker.slash").foregroundStyle(.secondary)
                    Text(mixer.output?.name ?? "No output device").fontWeight(.semibold).lineLimit(1)
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)).foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .help("Choose where your Mac plays sound")

            HStack(spacing: 10) {
                MuteButton(muted: mixer.masterMuted, volume: mixer.masterVolume, name: "Mac") {
                    mixer.setMasterMuted(!mixer.masterMuted)
                }
                Fader(value: mixer.masterVolume, dimmed: mixer.masterMuted, tint: .accentColor, thickness: 8,
                      name: "Main volume", level: nil) { mixer.setMasterVolume($0) }
                Percent(value: mixer.masterVolume, muted: mixer.masterMuted)
            }
            .disabled(!mixer.masterAdjustable)
            .opacity(mixer.masterAdjustable ? 1 : 0.4)
            .help(mixer.masterAdjustable ? "" : "This device sets its own volume")
        }
        .padding(.horizontal, 16).padding(.top, 16).padding(.bottom, 14)
    }
}

private struct AppRowView: View {
    let mixer: Mixer
    let row: AppRow
    let level: Level

    var body: some View {
        HStack(spacing: 10) {
            Image(nsImage: row.identity.icon).resizable().interpolation(.high).frame(width: 32, height: 32)
                .opacity(row.playing ? 1 : 0.55)
            VStack(spacing: 4) {
                HStack(spacing: 6) {
                    Text(row.identity.name).font(.system(size: 13, weight: .medium)).lineLimit(1)
                        .foregroundStyle(row.playing ? .primary : .secondary)
                    if let error = row.error {
                        Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 10)).foregroundStyle(.orange)
                            .help("Couldn't control this app, so it is playing normally. \(error)")
                    }
                    Spacer(minLength: 8)
                    devicePicker
                }
                HStack(spacing: 8) {
                    MuteButton(muted: row.settings.muted, volume: row.settings.volume, name: row.identity.name) {
                        mixer.change(row.id) { $0.muted.toggle() }
                    }
                    Fader(value: row.settings.volume, dimmed: row.settings.muted,
                          tint: mixer.colourPerApp ? Color(nsColor: row.identity.tint) : .accentColor, thickness: 6,
                          name: "\(row.identity.name) volume", level: level) { value in
                        mixer.change(row.id) { $0.volume = value; if value > 0 { $0.muted = false } }
                    }
                    Percent(value: row.settings.volume, muted: row.settings.muted)
                }
            }
        }
        .padding(.horizontal, 16)
        .contextMenu {
            Button("Reset \(row.identity.name)") { mixer.change(row.id) { $0 = AppSettings() } }
        }
    }

    private var devicePicker: some View {
        let chosen = mixer.devices.first { $0.id == row.settings.deviceUID }
        return Menu {
            Button { mixer.change(row.id) { $0.deviceUID = nil } } label: {
                Label("Same as Mac", systemImage: chosen == nil ? "checkmark" : "arrow.triangle.branch")
            }
            Divider()
            ForEach(mixer.devices) { device in
                Button { mixer.change(row.id) { $0.deviceUID = device.id } } label: {
                    Label(device.name, systemImage: device.id == chosen?.id ? "checkmark" : device.symbol)
                }
            }
        } label: {
            HStack(spacing: 4) {
                if let chosen { Image(systemName: chosen.symbol).font(.system(size: 10)) }
                Text(chosen?.name ?? "Auto").font(.system(size: 11)).lineLimit(1).frame(maxWidth: 110, alignment: .trailing)
                    .fixedSize(horizontal: chosen == nil, vertical: false)
                Image(systemName: "chevron.down").font(.system(size: 7, weight: .bold))
            }
            .foregroundStyle(chosen == nil ? .tertiary : .secondary)
            .contentShape(Rectangle())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        .fixedSize()
        .help("Choose where \(row.identity.name) plays")
        .accessibilityLabel("\(row.identity.name) output: \(chosen?.name ?? "same as Mac")")
    }
}

private struct MuteButton: View {
    let muted: Bool
    let volume: Double
    let name: String
    let action: () -> Void

    private var symbol: String {
        if muted || volume == 0 { return "speaker.slash.fill" }
        return volume < 0.34 ? "speaker.wave.1.fill" : volume < 0.67 ? "speaker.wave.2.fill" : "speaker.wave.3.fill"
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 12))
                .foregroundStyle(muted ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                .frame(width: 20, height: 20, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(muted ? "Unmute" : "Mute")
        .accessibilityLabel(muted ? "Unmute \(name)" : "Mute \(name)")
    }
}

private struct Percent: View {
    let value: Double
    let muted: Bool

    var body: some View {
        Text("\(Int((value * 100).rounded()))%")
            .font(.system(size: 11).monospacedDigit())
            .foregroundStyle(muted ? .tertiary : .secondary)
            .frame(width: 36, alignment: .trailing)
            .accessibilityHidden(true)
    }
}

/// The slider. The live level glows inside the filled part of the track.
private struct Fader: View {
    let value: Double
    let dimmed: Bool
    let tint: Color
    let thickness: CGFloat
    let name: String
    let level: Level?
    let change: (Double) -> Void

    private let knob: CGFloat = 16

    var body: some View {
        GeometryReader { geometry in
            let travel = geometry.size.width - knob
            let x = travel * value
            ZStack(alignment: .leading) {
                Capsule().fill(.primary.opacity(0.1)).frame(height: thickness)
                Capsule().fill(dimmed ? Color.secondary.opacity(0.35) : tint.opacity(level == nil ? 1 : 0.42))
                    .frame(width: x + knob / 2, height: thickness)
                if let level, !dimmed {
                    LevelFill(level: level, tint: tint, width: x + knob / 2, thickness: thickness)
                }
                Circle().fill(.white)
                    .overlay(Circle().strokeBorder(.black.opacity(0.08), lineWidth: 0.5))
                    .shadow(color: .black.opacity(0.28), radius: 1.5, y: 0.8)
                    .frame(width: knob, height: knob).offset(x: x)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                change(min(max((drag.location.x - knob / 2) / max(travel, 1), 0), 1))
            })
        }
        .frame(height: 20)
        .accessibilityElement()
        .accessibilityLabel(name)
        .accessibilityValue("\(Int((value * 100).rounded())) percent")
        .accessibilityAdjustableAction { direction in
            change(min(max(value + (direction == .increment ? 0.05 : -0.05), 0), 1))
        }
    }
}

private struct LevelFill: View {
    @ObservedObject var level: Level
    let tint: Color
    let width: CGFloat
    let thickness: CGFloat

    var body: some View {
        Capsule().fill(tint).frame(width: width * level.value, height: thickness)
            .animation(.linear(duration: 0.05), value: level.value)
    }
}

private struct PermissionView: View {
    @ObservedObject var mixer: Mixer

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Allow access to app audio").font(.system(size: 13, weight: .semibold))
            Text("macOS needs your permission before app volumes can change. Sound is never recorded or saved.")
                .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Button(mixer.permission == .denied ? "Open System Settings" : "Allow…") { mixer.requestPermission() }
                .controlSize(.small)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
        .padding(.horizontal, 16).padding(.top, 12)
    }
}

private struct EmptyAppsView: View {
    var body: some View {
        VStack(spacing: 4) {
            Text("Nothing has played yet").font(.system(size: 13, weight: .medium))
            Text("Apps show up here when they make a sound.").font(.system(size: 11)).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 28)
    }
}

private struct FooterView: View {
    @ObservedObject var mixer: Mixer

    var body: some View {
        HStack {
            Text("mac-shmixer").font(.system(size: 11)).foregroundStyle(.tertiary)
            Spacer()
            Menu {
                Toggle("Open at Login", isOn: Binding(get: { mixer.opensAtLogin }, set: { mixer.setOpensAtLogin($0) }))
                Toggle("Colour Sliders by App", isOn: $mixer.colourPerApp)
                Divider()
                Button("Reset All Apps") { mixer.resetAll() }
                Divider()
                Button("Quit mac-shmixer") { NSApp.terminate(nil) }
            } label: {
                Image(systemName: "gearshape").font(.system(size: 12)).foregroundStyle(.secondary)
                    .frame(width: 22, height: 22).contentShape(Rectangle())
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .help("Settings").accessibilityLabel("Settings")
        }
        .padding(.leading, 16).padding(.trailing, 12).padding(.vertical, 7)
    }
}
