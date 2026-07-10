import AppKit
import SwiftUI

/// The menu-bar popover: one volume row per detected audio app.
struct SoundPanelView: View {
    @EnvironmentObject private var model: MixerModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if model.showPermissionHint {
                permissionHint
            }
            if let message = model.engineErrorMessage {
                HStack(alignment: .top, spacing: 8) {
                    Label(message, systemImage: "waveform.badge.exclamationmark")
                        .font(.caption)
                        .foregroundStyle(.red)
                    Spacer(minLength: 4)
                    Button {
                        model.dismissEngineError()
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .buttonStyle(.plain)
                    .help("Dismiss")
                }
                .padding(8)
                .background(.red.opacity(0.1), in: RoundedRectangle(cornerRadius: 6))
            }
            if model.apps.isEmpty {
                Text("No apps are using audio")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 12)
            } else {
                ForEach(model.apps) { app in
                    AppVolumeRow(app: app)
                }
            }
            Divider()
            HStack {
                Text("SoundMix")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                Spacer()
                Button("Quit") {
                    NSApplication.shared.terminate(nil)
                }
                .font(.caption)
            }
        }
        .padding(12)
        .frame(width: 320)
    }

    private var permissionHint: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label("System audio recording permission needed", systemImage: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(.orange)
            Button("Open Privacy & Security settings") {
                model.openPrivacySettings()
            }
            .font(.caption)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
    }
}

/// One mixer row: app icon + name, volume slider, mute toggle.
private struct AppVolumeRow: View {
    let app: DetectedAudioApp
    @EnvironmentObject private var model: MixerModel

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                icon
                    .frame(width: 18, height: 18)
                Text(app.name)
                    .font(.callout)
                    .lineLimit(1)
                if app.isPlaying {
                    Image(systemName: "speaker.wave.2.fill")
                        .font(.caption2)
                        .foregroundStyle(.green)
                }
                Spacer()
                Text("\(Int(model.volume(for: app.bundleIdentifier) * 100))%")
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 8) {
                Slider(
                    value: Binding(
                        get: { model.volume(for: app.bundleIdentifier) },
                        set: { model.setVolume($0, for: app.bundleIdentifier) }
                    ),
                    in: 0...1
                )
                .controlSize(.small)
                .disabled(model.isMuted(app.bundleIdentifier))
                Button {
                    model.toggleMute(app.bundleIdentifier)
                } label: {
                    Image(
                        systemName: model.isMuted(app.bundleIdentifier)
                            ? "speaker.slash.fill" : "speaker.fill"
                    )
                    .foregroundStyle(
                        model.isMuted(app.bundleIdentifier) ? .red : .secondary
                    )
                }
                .buttonStyle(.plain)
                .help(model.isMuted(app.bundleIdentifier) ? "Unmute" : "Mute")
            }
        }
    }

    @ViewBuilder
    private var icon: some View {
        if app.bundleIdentifier == AppAudioMonitor.systemSoundsBundleID {
            Image(systemName: "bell.fill")
                .foregroundStyle(.secondary)
        } else if let appIcon = Self.appIcon(for: app.bundleIdentifier) {
            Image(nsImage: appIcon)
                .resizable()
        } else {
            Image(systemName: "app.dashed")
                .foregroundStyle(.secondary)
        }
    }

    private static func appIcon(for bundleID: String) -> NSImage? {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            return nil
        }
        return NSWorkspace.shared.icon(forFile: url.path)
    }
}
