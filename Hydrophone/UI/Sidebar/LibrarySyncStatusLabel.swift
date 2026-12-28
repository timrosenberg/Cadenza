import SwiftUI

/// Small spinner plus one line of text describing a running library sync, or
/// the reason there isn't one.
struct LibrarySyncStatusLabel: View {
    let status: LibrarySyncStatus
    var onRetry: () -> Void = {}

    var body: some View {
        if case let .problem(problem) = status {
            VStack(alignment: .leading, spacing: 6) {
                Label(status.text, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if problem == .unavailable {
                    Button("Try Again", action: onRetry)
                        .controlSize(.small)
                }
            }
        } else {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(status.text)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(status.text)
        }
    }
}
