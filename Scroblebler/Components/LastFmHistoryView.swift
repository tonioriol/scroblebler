import SwiftUI

/// Collapsible steps to bring the Last.fm history here through ListenBrainz, as Last.fm no longer shares it.
struct LastFmHistoryView: View {
    let canLoad: Bool
    let isLoading: Bool
    let hasFailed: Bool
    let onLoad: () -> Void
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
                    Text("Get your Last.fm history")
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Last.fm no longer shares it, but ListenBrainz can copy it for free.")

                    VStack(alignment: .leading, spacing: 2) {
                        Text("1. Connect Last.fm in ListenBrainz. It needs a confirmed email there, and “Hide recent listening information” off in Last.fm.")
                        HStack(spacing: 12) {
                            Link("Open ListenBrainz", destination: URL(string: "https://listenbrainz.org/settings/music-services/")!)
                            Link("Last.fm privacy", destination: URL(string: "https://www.last.fm/settings/privacy")!)
                        }
                        .foregroundColor(Color(NSColor.linkColor))
                    }

                    Text("2. Wait until your plays show up there, it can take a while.")

                    HStack(spacing: 8) {
                        Text("3.")
                        Button("Load History", action: onLoad)
                            .disabled(!canLoad || isLoading)
                        if !canLoad {
                            Text("Turn on ListenBrainz above first.")
                        } else if isLoading {
                            ProgressView().controlSize(.small)
                            Text("A long history can take hours.")
                        } else if hasFailed {
                            Text("It stopped early. Try again later.")
                        }
                    }

                    Text("Loved songs don’t stay in sync.")
                }
                .font(.system(size: 11))
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, 16)
            }
        }
    }
}
