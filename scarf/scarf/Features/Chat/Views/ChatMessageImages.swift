import SwiftUI
import AppKit
import UniformTypeIdentifiers
import ScarfCore

/// The images that belong under one line of a settled assistant reply
/// (gh#153). Each tile decides on its own whether it may load (consent),
/// loads off the main actor, and opens a full-size viewer on click.
struct ChatImageStrip: View {
    let targets: [ChatImageTarget]
    let consent: ChatImageConsentModel

    var body: some View {
        if targets.count == 1, let only = targets.first {
            ChatImageTile(target: only, consent: consent)
        } else {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 8) {
                    ForEach(targets) { target in
                        ChatImageTile(target: target, consent: consent)
                    }
                }
            }
        }
    }
}

private struct ChatImageTile: View {
    let target: ChatImageTarget
    let consent: ChatImageConsentModel

    @Environment(\.serverContext) private var serverContext
    @State private var phase: Phase = .loading
    @State private var showViewer = false

    /// Only the bounded thumbnail is kept; the original bytes (up to the
    /// loader's 20 MB cap) are dropped so a long chat doesn't hold them.
    private enum Phase {
        case loading
        case loaded(CGImage)
        case failed
    }

    private static let maxThumb = CGSize(width: 280, height: 200)

    private var label: String { ChatImageLayout.accessibilityLabel(for: target.ref) }

    var body: some View {
        // `state(for:)` reads `target.remoteURL`, the same URL value the
        // loader fetches in `load()` — never a re-parse of `ref.raw`.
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
            loadableTile
                .task(id: target.id) { await load() }
        }
    }

    @ViewBuilder
    private var loadableTile: some View {
        switch phase {
        case .loading:
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(.quaternary.opacity(0.5))
                .frame(width: 160, height: 110)
                .overlay(ProgressView().controlSize(.small))
                .accessibilityElement()
                .accessibilityLabel("Loading \(label)")
        case .failed:
            quietNote("Image couldn't be loaded", systemImage: "photo")
        case .loaded(let thumbnail):
            Button { showViewer = true } label: {
                Image(decorative: thumbnail, scale: 1)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: Self.maxThumb.width, maxHeight: Self.maxThumb.height, alignment: .leading)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(.separator, lineWidth: 0.5))
            }
            .buttonStyle(.plain)
            .help(label)
            .accessibilityLabel(label)
            .accessibilityHint("Opens the full-size image")
            .accessibilityAddTraits(.isImage)
            .sheet(isPresented: $showViewer) {
                ChatImageViewer(target: target, consent: consent, title: label)
            }
        }
    }

    private func quietNote(_ text: String, systemImage: String) -> some View {
        Label(text, systemImage: systemImage)
            .font(.caption)
            .foregroundStyle(.secondary)
            .accessibilityLabel("\(text): \(label)")
    }

    /// Runs the loader on a detached task (ImageIO decode and transport reads
    /// stay off the main actor). `.task` cancels us when the tile disappears;
    /// the cancellation is forwarded to the detached work.
    private func load() async {
        if case .loaded = phase { return }
        phase = .loading
        let result = await loadChatImage(target, context: serverContext,
                                         maxPixels: ChatImageLoader.defaultThumbnailMaxPixels)
        guard !Task.isCancelled else { return }
        switch result {
        case .loaded(let image): phase = .loaded(image.thumbnail)
        case .refused(.cancelled): break
        case .refused: phase = .failed
        }
    }
}

/// Runs `ChatImageLoader` on a detached task (transport reads and ImageIO
/// decode stay off the main actor) and forwards cancellation to it. The
/// same `ChatImageTarget` the caller passed to the consent check is the one
/// loaded, so the checked URL and the fetched URL are one value.
private func loadChatImage(_ target: ChatImageTarget, context: ServerContext, maxPixels: Int) async -> ChatImageLoadResult {
    let loader = ChatImageLoader(transport: context.makeTransport(), thumbnailMaxPixels: maxPixels)
    let work = Task.detached(priority: .userInitiated) { await loader.load(target) }
    return await withTaskCancellationHandler {
        await work.value
    } onCancel: {
        work.cancel()
    }
}

/// Full-size viewer with Share and Save…. It re-fetches the original when it
/// opens (tiles keep only thumbnails) and drops it when it closes. The image
/// shown is decoded off the main actor and capped at
/// `ChatImageLoader.viewerMaxPixels`. Save writes the ORIGINAL bytes to a
/// path the user picks on this Mac (charter C6) — never a remote path.
private struct ChatImageViewer: View {
    let target: ChatImageTarget
    let consent: ChatImageConsentModel
    let title: String

    @Environment(\.serverContext) private var serverContext
    @Environment(\.dismiss) private var dismiss
    @State private var phase: Phase = .loading
    @State private var shareFile: URL?
    @State private var saveError: String?

    private enum Phase {
        case loading
        case loaded(LoadedChatImage)
        case failed
    }

    var body: some View {
        VStack(spacing: 0) {
            content
                .frame(minWidth: 480, idealWidth: 800, minHeight: 360, idealHeight: 600)
            Divider()
            HStack(spacing: 8) {
                if case .loaded(let image) = phase {
                    Text(caption(image))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                if let saveError {
                    Text(saveError).font(.caption).foregroundStyle(.red)
                }
                Spacer()
                if let shareFile {
                    ShareLink(item: shareFile) {
                        Label("Share", systemImage: "square.and.arrow.up")
                    }
                    .accessibilityLabel("Share image")
                }
                if case .loaded(let image) = phase {
                    Button("Save…") { save(image) }
                        .accessibilityLabel("Save image to this Mac")
                }
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(12)
        }
        .task { await load() }
        .onDisappear {
            if let shareFile {
                let dir = shareFile.deletingLastPathComponent()
                Task.detached { try? FileManager.default.removeItem(at: dir) }
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch phase {
        case .loading:
            ProgressView().accessibilityLabel("Loading \(title)")
        case .failed:
            Label("Image couldn't be loaded", systemImage: "photo")
                .foregroundStyle(.secondary)
        case .loaded(let image):
            ScrollView([.horizontal, .vertical]) {
                Image(decorative: image.thumbnail, scale: 1)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    // Pixel sizes can be 0 when ImageIO omits them; fall back
                    // to the decoded image's own size so it never collapses.
                    .frame(maxWidth: CGFloat(Self.nonZero(image.pixelWidth) ?? image.thumbnail.width),
                           maxHeight: CGFloat(Self.nonZero(image.pixelHeight) ?? image.thumbnail.height))
                    .accessibilityLabel(title)
                    .accessibilityAddTraits(.isImage)
            }
        }
    }

    private static func nonZero(_ value: Int) -> Int? { value > 0 ? value : nil }

    private func filename(_ image: LoadedChatImage) -> String {
        ChatImageLayout.suggestedFilename(for: image.ref, typeIdentifier: image.typeIdentifier)
    }

    private func caption(_ image: LoadedChatImage) -> String {
        guard let w = Self.nonZero(image.pixelWidth), let h = Self.nonZero(image.pixelHeight) else {
            return filename(image)
        }
        return "\(filename(image)) · \(w)×\(h)"
    }

    private func load() async {
        // Re-check consent at open: a remote image is fetched again only
        // while its host is still allowed. Same target → same URL value.
        guard consent.state(for: target) == .loadable else { phase = .failed; return }
        let result = await loadChatImage(target, context: serverContext, maxPixels: ChatImageLoader.viewerMaxPixels)
        guard !Task.isCancelled else { return }
        switch result {
        case .loaded(let image):
            phase = .loaded(image)
            shareFile = await Self.writeShareFile(image.data, name: filename(image))
        case .refused:
            phase = .failed
        }
    }

    /// ShareLink needs a file to hand the original bytes (not a re-encode)
    /// to share services; it lives in a private temp folder removed on close.
    private static func writeShareFile(_ data: Data, name: String) async -> URL? {
        await Task.detached(priority: .userInitiated) { () -> URL? in
            let dir = FileManager.default.temporaryDirectory
                .appendingPathComponent("scarf-chat-image-\(UUID().uuidString)", isDirectory: true)
            do {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let file = dir.appendingPathComponent(name)
                try data.write(to: file, options: .atomic)
                return file
            } catch {
                return nil
            }
        }.value
    }

    private func save(_ image: LoadedChatImage) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = filename(image)
        if let type = UTType(image.typeIdentifier) { panel.allowedContentTypes = [type] }
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let data = image.data
        Task {
            let error: String? = await Task.detached(priority: .userInitiated) { () -> String? in
                do { try data.write(to: url, options: .atomic); return nil }
                catch { return "Couldn't save: \(error.localizedDescription)" }
            }.value
            saveError = error
        }
    }
}
