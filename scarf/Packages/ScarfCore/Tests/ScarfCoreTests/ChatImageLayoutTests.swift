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

    @Test func outOfRangeRefsStillShowLast() {
        let segs = ChatImageLayout.segments(text: "one", refs: [ref(.hostPath, "/a.png", line: 9)])
        #expect(segs.count == 2)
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

    @Test func fencedImageLineDoesNotSplitButRealRefOutsideDoes() {
        let text = "Before\n```bash\nls /tmp/fake.png\n![x](https://a.test/in.png)\n```\nSee /tmp/real.png\nEnd"
        let segs = ChatImageLayout.segments(text: text, refs: ChatImageExtractor.extract(from: text))
        #expect(segs.count == 3)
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
