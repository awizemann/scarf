import Foundation
import Testing
import CoreGraphics
import ImageIO
@testable import ScarfCore

@Suite struct ChatImageLayoutTests {

    private func ref(_ kind: ChatImageRef.Kind, _ raw: String, line: Int = 0, alt: String? = nil) -> ChatImageRef {
        ChatImageRef(kind: kind, source: .markdownImage, raw: raw, alt: alt, lineIndex: line, columnRange: 0..<1)
    }

    @Test func imagesSitDirectlyUnderTheirSourceLine() {
        let text = "Intro\nHere: /tmp/a.png and /tmp/b.png\nMiddle\n![c](https://x.test/c.jpg)\nOutro"
        let segs = ChatImageLayout.segments(text: text, refs: ChatImageExtractor.extract(from: text))
        guard segs.count == 5 else { Issue.record("got \(segs)"); return }
        #expect(segs[0] == .text("Intro\nHere: /tmp/a.png and /tmp/b.png"))
        if case .images(let t) = segs[1] { #expect(t.map(\.ref.raw) == ["/tmp/a.png", "/tmp/b.png"]) } else { Issue.record("1") }
        #expect(segs[2] == .text("Middle\n![c](https://x.test/c.jpg)"))
        if case .images(let t) = segs[3] { #expect(t.map(\.ref.raw) == ["https://x.test/c.jpg"]) } else { Issue.record("3") }
        #expect(segs[4] == .text("Outro"))
    }

    @Test func noRefsKeepsTextByteIdentical() {
        let text = "a\r\nb\n\n```\n/tmp/x.png\n```"
        #expect(ChatImageLayout.segments(text: text, refs: ChatImageExtractor.extract(from: text)) == [.text(text)])
    }

    @Test func crlfLinesMatchExtractorLineIndexAndBlankTextIsDropped() {
        let text = "/tmp/a.png\r\nafter"
        let segs = ChatImageLayout.segments(text: text, refs: ChatImageExtractor.extract(from: text))
        #expect(segs.count == 3)
        #expect(segs.last == .text("after"))
        let onlyImage = ChatImageLayout.segments(text: "/tmp/a.png\n", refs: [ref(.hostPath, "/tmp/a.png")])
        #expect(onlyImage.count == 2)  // text, images — trailing empty line dropped
    }

    @Test func outOfRangeRefsStillShowLast() throws {
        let segs = ChatImageLayout.segments(text: "one", refs: [ref(.hostPath, "/a.png", line: 9)])
        try #require(segs.count == 2)
        if case .images(let t) = segs[1] { #expect(t.first?.ref.raw == "/a.png") } else { Issue.record("no images") }
    }

    @Test func targetBuildsRemoteURLOnceAndOnlyForRemoteRefs() {
        let remote = ChatImageTarget(ref(.remoteURL, "https://cdn.test/a.png"))
        #expect(remote.remoteURL == URL(string: "https://cdn.test/a.png"))
        #expect(ChatImageTarget(ref(.hostPath, "/a.png")).remoteURL == nil)
        #expect(ChatImageTarget(ref(.insecureURL, "http://a.test/a.png")).remoteURL == nil)
    }

    @MainActor @Test func consentJudgesTheTargetsURLNotTheRawString() {
        let suite = "com.scarf.tests.chatimglayout.\(UUID().uuidString)"
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let model = ChatImageConsentModel(
            serverID: UUID(),
            store: ImageHostConsentStore(suiteName: suite, testServiceSuffix: "l-\(UUID().uuidString)", purpose: .chatImage))
        let target = ChatImageTarget(ref(.remoteURL, "https://cdn.test/a.png"))
        #expect(model.state(for: target) == .needsConsent(host: "cdn.test"))
        model.loadOnce(host: "cdn.test")
        #expect(model.state(for: target) == .loadable)
    }

    @Test func cacheMemoizesPerMessageAndEvicts() {
        let cache = ChatImageSegmentCache(capacity: 2)
        let a = ChatImageLayout.segments(sessionId: "s", messageId: 1, text: "/tmp/a.png", cache: cache)
        #expect(cache.count == 1)
        let again = ChatImageLayout.segments(sessionId: "s", messageId: 1, text: "/tmp/a.png", cache: cache)
        #expect(again == a)
        #expect(cache.count == 1)
        // Same id but different text of the same length is a different key.
        let other = ChatImageLayout.segments(sessionId: "s", messageId: 1, text: "/tmp/b.png", cache: cache)
        if case .images(let t) = other.last { #expect(t.first?.ref.raw == "/tmp/b.png") } else { Issue.record("b") }
        _ = ChatImageLayout.segments(sessionId: "t", messageId: 1, text: "y", cache: cache)
        #expect(cache.count == 2)
        #expect(cache.value(for: .init(sessionId: "s", messageId: 1, textHash: "/tmp/a.png".hashValue)) == nil)
    }

    @Test func suggestedFilenameUsesDecodedTypeAndSanitizes() {
        #expect(ChatImageLayout.suggestedFilename(for: ref(.hostPath, "~/out/chart.jpg"), typeIdentifier: "public.png") == "chart.png")
        #expect(ChatImageLayout.suggestedFilename(for: ref(.remoteURL, "https://h.test/p/photo.webp?x=1"), typeIdentifier: "public.jpeg") == "photo.jpeg")
        #expect(ChatImageLayout.suggestedFilename(for: ref(.remoteURL, "https://h.test/"), typeIdentifier: "public.png") == "image.png")
        #expect(ChatImageLayout.suggestedFilename(for: ref(.dataURL, "data:image/png;base64,AA"), typeIdentifier: "public.png") == "image.png")
        #expect(ChatImageLayout.suggestedFilename(for: ref(.hostPath, "/tmp/.hidden.gif"), typeIdentifier: "com.compuserve.gif") == "hidden.gif")
        #expect(ChatImageLayout.suggestedFilename(for: ref(.hostPath, "/tmp/a:b.png"), typeIdentifier: "public.png") == "a-b.png")
    }

    @Test func accessibilityLabelPrefersAltThenFileName() {
        #expect(ChatImageLayout.accessibilityLabel(for: ref(.remoteURL, "https://h.test/a.png", alt: " Sales chart ")) == "Sales chart")
        #expect(ChatImageLayout.accessibilityLabel(for: ref(.hostPath, "/tmp/plot.png")) == "Image plot.png")
        #expect(ChatImageLayout.accessibilityLabel(for: ref(.remoteURL, "https://h.test/")) == "Image from h.test")
        #expect(ChatImageLayout.accessibilityLabel(for: ref(.dataURL, "data:image/png;base64,AA")) == "Embedded image")
    }

    @Test func fencedImageLineDoesNotSplitButRealRefOutsideDoes() throws {
        let text = "Before\n```bash\nls /tmp/fake.png\n![x](https://a.test/in.png)\n```\nSee /tmp/real.png\nEnd"
        let segs = ChatImageLayout.segments(text: text, refs: ChatImageExtractor.extract(from: text))
        try #require(segs.count == 3)
        #expect(segs[0] == .text("Before\n```bash\nls /tmp/fake.png\n![x](https://a.test/in.png)\n```\nSee /tmp/real.png"))
        if case .images(let t) = segs[1] { #expect(t.map(\.ref.raw) == ["/tmp/real.png"]) } else { Issue.record("images") }
        #expect(segs[2] == .text("End"))
    }

    @Test func downsampleCapsTheLongestSide() throws {
        let png = try Self.png(width: 8000, height: 20)
        let small = try #require(ChatImageLoader.downsample(png, maxPixels: 6000))
        #expect(max(small.width, small.height) <= 6000)
        #expect(small.width > 1000)
        let tiny = try #require(ChatImageLoader.downsample(try Self.png(width: 30, height: 10), maxPixels: 6000))
        #expect(tiny.width == 30 && tiny.height == 10)  // never upscales
        #expect(ChatImageLoader.downsample(Data("not an image".utf8), maxPixels: 6000) == nil)
    }

    private static func png(width: Int, height: Int) throws -> Data {
        let ctx = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try #require(ctx.makeImage())
        let out = NSMutableData()
        let dest = try #require(CGImageDestinationCreateWithData(out, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(dest, image, nil)
        #expect(CGImageDestinationFinalize(dest))
        return out as Data
    }
}

@Suite struct ChatImageStep5Tests {

    @MainActor @Test func registryKeepsOneModelPerSessionAndServer() {
        let suite = "com.scarf.tests.chatimgreg.\(UUID().uuidString)"
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let registry = ChatImageConsentRegistry { id in
            ChatImageConsentModel(serverID: id, store: ImageHostConsentStore(
                suiteName: suite, testServiceSuffix: "r-\(UUID().uuidString)", purpose: .chatImage))
        }
        let server = UUID()
        let a = registry.model(serverID: server, sessionId: "s1")
        #expect(registry.model(serverID: server, sessionId: "s1") === a)
        a.loadOnce(host: "cdn.test")
        let ref = ChatImageRef(kind: .remoteURL, source: .markdownImage, raw: "https://cdn.test/x.png",
                               alt: nil, lineIndex: 0, columnRange: 0..<1)
        #expect(a.state(for: ref) == .loadable)
        #expect(registry.model(serverID: server, sessionId: "s2").state(for: ref) == .needsConsent(host: "cdn.test"))
        #expect(registry.model(serverID: UUID(), sessionId: "s1").state(for: ref) == .needsConsent(host: "cdn.test"))
    }

    @Test func loadDetachedReturnsTheOriginalBytesWithBoundedImage() async throws {
        let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAYAAABytg0kAAAAEklEQVR4nGP4z8DwHwyBDAYGAG7rB/kJ1lUHAAAAAElFTkSuQmCC")!
        let ref = ChatImageRef(kind: .dataURL, source: .markdownImage,
                               raw: "data:image/png;base64,\(png.base64EncodedString())",
                               alt: nil, lineIndex: 0, columnRange: 0..<1)
        let loader = ChatImageLoader(transport: LocalTransport(), thumbnailMaxPixels: 1)
        guard case .loaded(let image) = await loader.loadDetached(ChatImageTarget(ref)) else {
            Issue.record("not loaded"); return
        }
        #expect(image.data == png)
        #expect(max(image.thumbnail.width, image.thumbnail.height) <= 1)
    }

    @Test func shareFileWritesOriginalBytesAndRemovesOnlyItsFolder() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("sf-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let bytes = Data([1, 2, 3])
        let file = try #require(await ChatImageShareFile.write(bytes, name: "../evil/chart.png", in: base))
        #expect(file.lastPathComponent == "chart.png")
        #expect(file.deletingLastPathComponent().deletingLastPathComponent().standardizedFileURL == base.standardizedFileURL)
        #expect(try Data(contentsOf: file) == bytes)
        // Wrong base: refused even though the folder name matches.
        await ChatImageShareFile.remove(file, in: FileManager.default.temporaryDirectory.appendingPathComponent("nope"))
        #expect(FileManager.default.fileExists(atPath: file.path))
        // A look-alike folder somewhere else is refused too.
        let elsewhere = base.appendingPathComponent("nested/scarf-chat-image-x", isDirectory: true)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        await ChatImageShareFile.remove(elsewhere.appendingPathComponent("a.png"), in: FileManager.default.temporaryDirectory)
        #expect(FileManager.default.fileExists(atPath: elsewhere.path))
        // Base given via its symlinked spelling (/var vs /private/var) still matches.
        await ChatImageShareFile.remove(file, in: URL(fileURLWithPath: base.resolvingSymlinksInPath().path))
        #expect(!FileManager.default.fileExists(atPath: file.deletingLastPathComponent().path))
        #expect(FileManager.default.fileExists(atPath: base.path))
        await ChatImageShareFile.remove(base.appendingPathComponent("x"), in: base)  // not a share folder: refused
        #expect(FileManager.default.fileExists(atPath: base.path))
    }
}

@Suite struct ChatImageLoadGateTests {
    private actor Meter {
        var current = 0, peak = 0
        func enter() { current += 1; peak = max(peak, current) }
        func leave() { current -= 1 }
    }

    @Test func inFlightNeverExceedsTheLimit() async throws {
        let gate = ChatImageLoadGate(limit: 3)
        let meter = Meter()
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<12 {
                group.addTask {
                    guard (try? await gate.acquire()) != nil else { return }
                    await meter.enter()
                    #expect(await gate.inFlight <= 3)
                    try? await Task.sleep(for: .milliseconds(15))
                    await meter.leave()
                    await gate.release()
                }
            }
        }
        #expect(await meter.peak == 3)
        #expect(await gate.inFlight == 0)
        #expect(await gate.waiting == 0)
    }

    @Test func cancelledWaiterLeavesTheQueueAndHoldsNoSlot() async throws {
        let gate = ChatImageLoadGate(limit: 1)
        try await gate.acquire()
        let waiter = Task { try await gate.acquire() }
        while await gate.waiting == 0 { await Task.yield() }
        waiter.cancel()
        await #expect(throws: CancellationError.self) { try await waiter.value }
        #expect(await gate.waiting == 0)
        await gate.release()
        #expect(await gate.inFlight == 0)
        // The slot is free: a new caller gets it at once.
        try await gate.acquire()
        #expect(await gate.inFlight == 1)
        await gate.release()
    }
}
