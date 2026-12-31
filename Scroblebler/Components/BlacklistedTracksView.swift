import SwiftUI

/// Collapsible list of blacklisted tracks, newest first.
/// The red button on each row removes the track from the blacklist.
struct BlacklistedTracksView: View {
    @State private var entries: [BlacklistEntry] = []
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
                    Text("Blacklisted tracks (\(entries.count))")
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                if entries.isEmpty {
                    Text("No blacklisted tracks")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                        .padding(.leading, 16)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(entries, id: \.id) { entry in
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(entry.track)
                                            .font(.system(size: 12, weight: .medium))
                                            .lineLimit(1)
                                        Text(entry.artist)
                                            .font(.system(size: 11))
                                            .foregroundColor(.secondary)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                    BlacklistButton(artist: entry.artist, track: entry.track)
                                }
                                .frame(height: 32)
                            }
                        }
                        .padding(.leading, 16)
                    }
                    .frame(maxHeight: min(CGFloat(entries.count) * 38 - 6, 130))
                }
            }
        }
        .onAppear {
            Task { await reload() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .blacklistChanged)) { _ in
            Task { await reload() }
        }
    }

    @MainActor
    private func reload() async {
        entries = await LocalBlacklist.shared.getAll()
    }
}
