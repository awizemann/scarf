import Foundation
import Observation

/// Per-chat-session image consent (gh#153).
///
/// Decides, for one image reference in a settled reply, whether the bubble
/// may load it now. Rules (decided by Alan):
/// - files on the connected Hermes host and `data:` URLs load with no prompt;
/// - remote `https` hosts ask, unless allowed this session ("Load Once") or
///   always-allowed for THIS server (signed record in
///   `ImageHostConsentStore`, purpose `.chatImage`);
/// - `http` URLs are never fetched.
///
/// "Load Once" lives only in this object's memory: create one model per chat
/// session, and it disappears with the session — nothing is persisted and
/// nothing leaks into another session's model.
@MainActor
@Observable
public final class ChatImageConsentModel {

    public enum State: Sendable, Equatable {
        /// Fetch/read it now.
        case loadable
        /// Remote host not yet approved — show the consent card.
        case needsConsent(host: String)
        /// `http://` — never fetched; show the URL instead.
        case insecure
        /// A remote reference with no usable host — nothing to consent to.
        case unloadable
    }

    public let serverID: ServerID
    @ObservationIgnored private let store: ImageHostConsentStore
    /// Hosts approved with "Load Once" for this session only.
    public private(set) var sessionHosts: Set<String> = []
    /// Hosts this server has always-allowed, mirrored so the view
    /// re-renders when one is added.
    public private(set) var persistedHosts: Set<String>

    public init(serverID: ServerID, store: ImageHostConsentStore = ImageHostConsentStore(purpose: .chatImage)) {
        self.serverID = serverID
        self.store = store
        self.persistedHosts = store.allowedHosts(serverID: serverID)
    }

    public func state(for ref: ChatImageRef) -> State {
        state(for: ChatImageTarget(ref))
    }

    /// Consent state for `target`. A remote ref is judged on
    /// `target.remoteURL` — the one `URL` value the loader will fetch — so
    /// the checked host and the fetched host cannot diverge.
    public func state(for target: ChatImageTarget) -> State {
        switch target.ref.kind {
        case .hostPath, .dataURL:
            return .loadable
        case .insecureURL:
            return .insecure
        case .remoteURL:
            guard let url = target.remoteURL,
                  url.scheme?.lowercased() == "https",
                  let host = ImageHostConsentStore.normalizedHost(url)
            else { return .unloadable }
            if sessionHosts.contains(host) || persistedHosts.contains(host) {
                return .loadable
            }
            return .needsConsent(host: host)
        }
    }

    /// Allow `host` for the rest of this chat session only.
    public func loadOnce(host: String) {
        guard let normalized = Self.normalize(host) else { return }
        sessionHosts.insert(normalized)
    }

    /// Always allow `host` for chat images on this server (signed, persisted).
    public func alwaysAllow(host: String) {
        guard let normalized = Self.normalize(host),
              let url = URL(string: "https://\(normalized)/"),
              store.allow(url: url, serverID: serverID) != nil
        else { return }
        persistedHosts = store.allowedHosts(serverID: serverID)
    }

    private static func normalize(_ host: String) -> String? {
        guard let url = URL(string: "https://\(host)/") else { return nil }
        return ImageHostConsentStore.normalizedHost(url)
    }
}
