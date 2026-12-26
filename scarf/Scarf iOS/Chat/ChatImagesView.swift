import SwiftUI
import Photos
import ScarfCore

/// Per-(server, session) chat-image consent for ScarfGo (gh#153). ChatView
/// owns one registry; bubbles read it from the environment.
private struct ChatImageConsentRegistryKey: EnvironmentKey {
    static let defaultValue: ChatImageConsentRegistry? = nil
}

extension EnvironmentValues {
    var chatImageConsentRegistry: ChatImageConsentRegistry? {
        get { self[ChatImageConsentRegistryKey.self] }
        set { self[ChatImageConsentRegistryKey.self] = newValue }
    }
}

/// The images that belong under one line of a settled assistant reply.
struct ChatImageStripIOS: View {
    let targets: [ChatImageTarget]
    let sessionId: String

    @Environment(\.serverContext) private var serverContext
    @Environment(\.chatImageConsentRegistry) private var registry

    var body: some View {
        if let registry {
            let consent = registry.model(serverID: serverContext.id, sessionId: sessionId)
            if targets.count == 1, let only = targets.first {
                ChatImageTileIOS(target: only, consent: consent)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 8) {
                        ForEach(targets) { ChatImageTileIOS(target: $0, consent: consent) }
                    }
                }
            }
        }
    }
}

private struct ChatImageTileIOS: View {
    /// Fitted inside 260×200 points, never enlarged, so the picture has no blank band.
    private static func fitted(_ image: CGImage) -> CGSize {
        let w = CGFloat(max(image.width, 1)), h = CGFloat(max(image.height, 1))
        let scale = min(260 / w, 200 / h, 1)
        return CGSize(width: (w * scale).rounded(), height: (h * scale).rounded())
    }

    let target: ChatImageTarget
    let consent: ChatImageConsentModel

    @Environment(\.serverContext) private var serverContext
    /// Only the bounded thumbnail is kept; the original bytes are dropped.
    @State private var phase: Phase = .loading
    @State private var showViewer = false

    private enum Phase {
        case loading
        case loaded(CGImage)
        case failed
    }

    private var label: String { ChatImageLayout.accessibilityLabel(for: target.ref) }

    var body: some View {
        // `state(for:)` reads `target.remoteURL`, the same URL value the
        // loader fetches — never a re-parse of `ref.raw`.
        switch consent.state(for: target) {
        case .needsConsent(let host):
            ChatImageConsentCard(
                host: host,
                onLoadOnce: { consent.loadOnce(host: host) },
                onAlwaysAllow: { consent.alwaysAllow(host: host) })
        case .insecure:
            quietNote("Image not loaded — insecure (http) link", systemImage: "lock.slash")
        case .unloadable:
            quietNote("Image unavailable", systemImage: "photo")
        case .loadable:
            loadableTile.task(id: target.id) { await load() }
        }
    }

    @ViewBuilder
    private var loadableTile: some View {
        switch phase {
        case .loading:
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(.quaternary.opacity(0.5))
                .frame(width: 150, height: 100)
                .overlay(ProgressView())
                .accessibilityElement()
                .accessibilityLabel("Loading \(label)")
        case .failed:
            quietNote("Image couldn't be loaded", systemImage: "photo")
        case .loaded(let thumbnail):
            Button { showViewer = true } label: {
                Image(decorative: thumbnail, scale: 1)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: Self.fitted(thumbnail).width, height: Self.fitted(thumbnail).height)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(label)
            .accessibilityHint("Opens the full-size image")
            .accessibilityAddTraits(.isImage)
            .fullScreenCover(isPresented: $showViewer) {
                ChatImageViewerIOS(target: target, consent: consent, title: label)
            }
        }
    }

    private func quietNote(_ text: String, systemImage: String) -> some View {
        Label(text, systemImage: systemImage)
            .font(.caption)
            .foregroundStyle(.secondary)
            .accessibilityLabel("\(text): \(label)")
    }

    private func load() async {
        if case .loaded = phase { return }
        phase = .loading
        let result = await ChatImageLoader(
            transport: serverContext.makeTransport(),
            thumbnailMaxPixels: ChatImageLoader.compactThumbnailMaxPixels
        ).loadDetached(target)
        guard !Task.isCancelled else { return }
        switch result {
        case .loaded(let image): phase = .loaded(image.thumbnail)
        case .refused(.cancelled): break
        case .refused: phase = .failed
        }
    }
}

/// Full-screen viewer with Share and Save to Photos. It re-fetches the
/// original (after re-checking consent, same target → same URL), shows a
/// copy decoded off main and capped at `compactViewerMaxPixels`, and drops the
/// bytes when closed.
private struct ChatImageViewerIOS: View {
    let target: ChatImageTarget
    let consent: ChatImageConsentModel
    let title: String

    @Environment(\.serverContext) private var serverContext
    @Environment(\.dismiss) private var dismiss
    @State private var phase: Phase = .loading
    @State private var shareFile: URL?
    @State private var status: String?
    @State private var saving = false

    private enum Phase {
        case loading
        case loaded(LoadedChatImage)
        case failed
    }

    var body: some View {
        NavigationStack {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.black.opacity(0.95))
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                // The viewer is always dark; without this the title and the
                // status text stay light-mode black on the black backdrop.
                .toolbarColorScheme(.dark, for: .navigationBar, .bottomBar)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Done") { dismiss() }
                    }
                    ToolbarItemGroup(placement: .bottomBar) {
                        if let shareFile {
                            ShareLink(item: shareFile) {
                                Label("Share", systemImage: "square.and.arrow.up")
                            }
                            .accessibilityLabel("Share image")
                        }
                        Spacer()
                        if case .loaded(let image) = phase {
                            Button {
                                Task { await saveToPhotos(image.data) }
                            } label: {
                                Label("Save to Photos", systemImage: "square.and.arrow.down")
                            }
                            .disabled(saving)
                            .accessibilityLabel("Save image to Photos")
                        }
                    }
                }
                .safeAreaInset(edge: .bottom) {
                    if let status {
                        Text(status)
                            .font(.footnote)
                            .multilineTextAlignment(.center)
                            .padding(8)
                            .frame(maxWidth: .infinity)
                            .background(.thinMaterial)
                    }
                }
        }
        .task { await load() }
        .onDisappear {
            if let shareFile { Task { await ChatImageShareFile.remove(shareFile) } }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch phase {
        case .loading:
            ProgressView().tint(.white).accessibilityLabel("Loading \(title)")
        case .failed:
            Label("Image couldn't be loaded", systemImage: "photo")
                .font(.body)
                .foregroundStyle(.white.opacity(0.8))
        case .loaded(let image):
            Image(decorative: image.thumbnail, scale: 1)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .accessibilityLabel(title)
                .accessibilityAddTraits(.isImage)
        }
    }

    private func load() async {
        guard consent.state(for: target) == .loadable else { phase = .failed; return }
        let loader = ChatImageLoader(transport: serverContext.makeTransport(),
                                     thumbnailMaxPixels: ChatImageLoader.compactViewerMaxPixels)
        let result = await loader.loadDetached(target)
        guard !Task.isCancelled else { return }
        switch result {
        case .loaded(let image):
            phase = .loaded(image)
            let name = ChatImageLayout.suggestedFilename(for: image.ref, typeIdentifier: image.typeIdentifier)
            let file = await ChatImageShareFile.write(image.data, name: name)
            // Viewer closed mid-write: `.task` was cancelled, so clean up.
            if Task.isCancelled {
                if let file { await ChatImageShareFile.remove(file) }
                return
            }
            shareFile = file
        case .refused:
            phase = .failed
        }
    }

    /// Add-only Photos access: never asks to read the library. Saves the
    /// ORIGINAL bytes, not the downsampled display copy.
    private func saveToPhotos(_ data: Data) async {
        saving = true
        defer { saving = false }
        let auth = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        switch auth {
        case .authorized, .limited:
            do {
                try await PHPhotoLibrary.shared().performChanges {
                    PHAssetCreationRequest.forAsset().addResource(with: .photo, data: data, options: nil)
                }
                status = "Saved to Photos."
            } catch {
                status = "Couldn't save to Photos: \(error.localizedDescription)"
            }
        case .denied, .restricted:
            status = "ScarfGo can't add to Photos. Allow it in Settings › Privacy & Security › Photos › ScarfGo."
        case .notDetermined:
            status = "Photos access wasn't granted."
        @unknown default:
            status = "Photos access isn't available."
        }
    }
}
