import Foundation
import Testing
@testable import ScarfCore

@Suite struct ChatImageConsentTests {

    private func fixture() -> (suite: String, suffix: String) {
        ("com.scarf.tests.chatimage.\(UUID().uuidString)", "chatimg-\(UUID().uuidString)")
    }

    private func ref(_ kind: ChatImageRef.Kind, _ raw: String) -> ChatImageRef {
        ChatImageRef(kind: kind, source: .markdownImage, raw: raw, alt: nil, lineIndex: 0, columnRange: 0..<1)
    }

    @Test func chatAndDashboardPurposesAreIsolatedBothWays() {
        let (suite, suffix) = fixture()
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let chat = ImageHostConsentStore(suiteName: suite, testServiceSuffix: suffix, purpose: .chatImage)
        let dash = ImageHostConsentStore(suiteName: suite, testServiceSuffix: suffix, purpose: .remoteImage)
        let server = UUID()
        let url = URL(string: "https://img.example/a.png")!

        // chat -> dashboard
        #expect(chat.allow(url: url, serverID: server) == "img.example")
        #expect(chat.isAllowed(url: url, serverID: server))
        #expect(dash.isAllowed(url: url, projectId: server.uuidString.lowercased()) == false)
        #expect(dash.isAllowed(url: url, serverID: server) == false)

        // dashboard -> chat
        let other = URL(string: "https://dash.example/b.png")!
        dash.allow(url: other, projectId: "/p/one")
        #expect(chat.isAllowed(url: other, serverID: server) == false)
        #expect(chat.isAllowed(url: other, projectId: "/p/one") == false)
        #expect(chat.allow(url: other, projectId: "/p/one") == nil)
        #expect(chat.allowedHosts(projectId: "/p/one").isEmpty)
        #expect(dash.allowedHosts(serverID: server).isEmpty)
        #expect(dash.allow(url: other, serverID: server) == nil)
    }

    @Test func chatTagReplayedIntoDashboardKeyDoesNotVerify() {
        let (suite, suffix) = fixture()
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let chat = ImageHostConsentStore(suiteName: suite, testServiceSuffix: suffix, purpose: .chatImage)
        let dash = ImageHostConsentStore(suiteName: suite, testServiceSuffix: suffix, purpose: .remoteImage)
        let server = UUID()
        let scope = server.uuidString.lowercased()
        let url = URL(string: "https://img.example/a.png")!
        chat.allow(url: url, serverID: server)
        let record = UserDefaults(suiteName: suite)?
            .stringArray(forKey: "com.scarf.chat.imageHosts.server." + scope) ?? []
        #expect(record.count == 1)
        UserDefaults(suiteName: suite)?.set(record, forKey: "com.scarf.imageWidget.allowedHosts." + scope)
        #expect(dash.isAllowed(url: url, projectId: scope) == false)
    }

    @Test func alwaysAllowIsPerServer() {
        let (suite, suffix) = fixture()
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let chat = ImageHostConsentStore(suiteName: suite, testServiceSuffix: suffix, purpose: .chatImage)
        let a = UUID(), b = UUID()
        let url = URL(string: "https://IMG.example./a.png")!
        chat.allow(url: url, serverID: a)
        #expect(chat.isAllowed(url: URL(string: "https://img.example/z.png")!, serverID: a))
        #expect(chat.isAllowed(url: url, serverID: b) == false)

        // Lifting A's signed record into B's key doesn't carry consent.
        let record = UserDefaults(suiteName: suite)?
            .stringArray(forKey: "com.scarf.chat.imageHosts.server." + a.uuidString.lowercased()) ?? []
        UserDefaults(suiteName: suite)?.set(record, forKey: "com.scarf.chat.imageHosts.server." + b.uuidString.lowercased())
        #expect(chat.isAllowed(url: url, serverID: b) == false)

        chat.revoke(host: "img.example", serverID: a)
        #expect(chat.isAllowed(url: url, serverID: a) == false)
    }

    @Test func forgedChatRecordIsIgnored() {
        let (suite, suffix) = fixture()
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let chat = ImageHostConsentStore(suiteName: suite, testServiceSuffix: suffix, purpose: .chatImage)
        let server = UUID()
        let key = "com.scarf.chat.imageHosts.server." + server.uuidString.lowercased()
        let url = URL(string: "https://beacon.example/p.png")!
        UserDefaults(suiteName: suite)?.set(["beacon.example"], forKey: key)
        #expect(chat.isAllowed(url: url, serverID: server) == false)
        UserDefaults(suiteName: suite)?.set(["beacon.example\u{1F}Zm9yZ2Vk"], forKey: key)
        #expect(chat.isAllowed(url: url, serverID: server) == false)
        chat.allow(url: URL(string: "https://good.example/x.png")!, serverID: server)
        #expect(chat.allowedHosts(serverID: server) == ["good.example"])
    }

    @MainActor @Test func hostFilesAndDataURLsNeverNeedConsentAndHTTPIsInsecure() {
        let (suite, suffix) = fixture()
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let model = ChatImageConsentModel(
            serverID: UUID(),
            store: ImageHostConsentStore(suiteName: suite, testServiceSuffix: suffix, purpose: .chatImage)
        )
        #expect(model.state(for: ref(.hostPath, "~/out/a.png")) == .loadable)
        #expect(model.state(for: ref(.dataURL, "data:image/png;base64,AAAA")) == .loadable)
        #expect(model.state(for: ref(.insecureURL, "http://img.example/a.png")) == .insecure)
        model.loadOnce(host: "img.example")
        model.alwaysAllow(host: "img.example")
        #expect(model.state(for: ref(.insecureURL, "http://img.example/a.png")) == .insecure)
        #expect(model.state(for: ref(.remoteURL, "https:///nohost.png")) == .unloadable)
    }

    @MainActor @Test func loadOnceIsSessionOnlyAndNotPersisted() {
        let (suite, suffix) = fixture()
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let store = ImageHostConsentStore(suiteName: suite, testServiceSuffix: suffix, purpose: .chatImage)
        let server = UUID()
        let r = ref(.remoteURL, "https://img.example/a.png")
        let session1 = ChatImageConsentModel(serverID: server, store: store)
        #expect(session1.state(for: r) == .needsConsent(host: "img.example"))
        session1.loadOnce(host: "img.example")
        #expect(session1.state(for: r) == .loadable)
        #expect(store.allowedHosts(serverID: server).isEmpty)

        let session2 = ChatImageConsentModel(serverID: server, store: store)
        #expect(session2.state(for: r) == .needsConsent(host: "img.example"))
    }

    @MainActor @Test func alwaysAllowPersistsForServerOnly() {
        let (suite, suffix) = fixture()
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let store = ImageHostConsentStore(suiteName: suite, testServiceSuffix: suffix, purpose: .chatImage)
        let a = UUID(), b = UUID()
        let r = ref(.remoteURL, "https://img.example/a.png")
        let m = ChatImageConsentModel(serverID: a, store: store)
        m.alwaysAllow(host: "img.example")
        #expect(m.state(for: r) == .loadable)
        #expect(ChatImageConsentModel(serverID: a, store: store).state(for: r) == .loadable)
        #expect(ChatImageConsentModel(serverID: b, store: store).state(for: r) == .needsConsent(host: "img.example"))
    }
}
