import SwiftUI

/// Small spinner plus one line of text describing a running library sync.
struct LibrarySyncStatusLabel: View {
    let status: LibrarySyncStatus

    var body: some View {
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
