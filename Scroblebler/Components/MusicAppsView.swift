import SwiftUI

/// Collapsible list of the apps seen playing something, each with a switch to scrobble it or not.
struct MusicAppsView: View {
    @EnvironmentObject var defaults: Defaults
    @State private var isExpanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                isExpanded.toggle()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundColor(.secondary)
                        .frame(width: 10)
                    Text("Music apps (\(defaults.seenMusicApps.count))")
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                VStack(alignment: .leading, spacing: 6) {
                    Text(defaults.seenMusicApps.isEmpty
                        ? "Apps appear here once they play something"
                        : "Turning on a browser also scrobbles its videos")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)

                    if !defaults.seenMusicApps.isEmpty {
                        ScrollView {
                            VStack(spacing: 6) {
                                ForEach(defaults.seenMusicApps, id: \.self) { bundleId in
                                    MusicAppRow(bundleId: bundleId)
                                        .frame(height: 16)
                                }
                            }
                        }
                        .frame(maxHeight: min(CGFloat(defaults.seenMusicApps.count) * 22 - 6, 130))
                    }
                }
                .padding(.leading, 16)
            }
        }
    }
}

private struct MusicAppRow: View {
    @EnvironmentObject var defaults: Defaults
    let bundleId: String

    private var appURL: URL? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId)
    }

    private var name: String {
        guard let appURL else { return bundleId }
        return FileManager.default.displayName(atPath: appURL.path).replacingOccurrences(of: ".app", with: "")
    }

    var body: some View {
        HStack(spacing: 6) {
            if let appURL {
                Image(nsImage: NSWorkspace.shared.icon(forFile: appURL.path))
                    .resizable()
                    .frame(width: 16, height: 16)
            }
            Text(name)
                .font(.system(size: 12, weight: .medium))
                .lineLimit(1)
            Spacer()
            Toggle("", isOn: Binding(
                get: { defaults.isMusicAppEnabled(bundleId) },
                set: { defaults.toggleMusicApp(bundleId, enabled: $0) }
            ))
            .toggleStyle(.switch)
            .controlSize(.mini)
            .labelsHidden()
        }
    }
}
