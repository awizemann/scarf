import SwiftUI

/// Placeholder shown in a chat bubble in place of a remote image whose host
/// the user hasn't approved (gh#153). Shared by macOS and iOS.
public struct ChatImageConsentCard: View {
    private let host: String
    private let onLoadOnce: () -> Void
    private let onAlwaysAllow: () -> Void

    public init(host: String, onLoadOnce: @escaping () -> Void, onAlwaysAllow: @escaping () -> Void) {
        self.host = host
        self.onLoadOnce = onLoadOnce
        self.onAlwaysAllow = onAlwaysAllow
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label {
                Text("Image from \(host)").font(.headline)
            } icon: {
                Image(systemName: "photo.badge.exclamationmark")
            }
            Text("Loading it tells \(host) that you viewed this reply.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button("Load Once", action: onLoadOnce)
                    .accessibilityLabel("Load image from \(host) once")
                Button("Always Allow \(host)", action: onAlwaysAllow)
                    .accessibilityLabel("Always allow images from \(host) on this server")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(10)
        .frame(maxWidth: 360, alignment: .leading)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .contain)
    }
}
