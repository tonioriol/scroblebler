import SwiftUI

/// Collapsible section to bring the Last.fm history here through ListenBrainz, as Last.fm no longer shares it.
struct LastFmHistoryView: View {
    /// Plays ListenBrainz has copied so far, nil when it isn't copying
    let copiedCount: Int?
    let isLoading: Bool
    let error: String?
    let onStart: () -> Void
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
                    if let copiedCount = copiedCount {
                        progress("ListenBrainz is copying it, \(copiedCount) plays so far. It will load here by itself.")
                    } else if isLoading {
                        progress("Loading your history. A long one can take hours.")
                    } else {
                        Text("Last.fm no longer shares it, but ListenBrainz can copy it. You only need a free account there.")
                        Button("Get My History…", action: onStart)
                        if let error = error {
                            Text(error)
                        }
                    }
                }
                .font(.system(size: 11))
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, 16)
            }
        }
    }

    private func progress(_ text: String) -> some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(text)
        }
    }
}
