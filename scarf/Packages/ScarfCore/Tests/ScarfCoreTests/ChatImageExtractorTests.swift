import Testing
@testable import ScarfCore

/// gh#153 step 1 — pure inline-image reference extraction.
@Suite struct ChatImageExtractorTests {
    private func refs(_ s: String, max: Int = ChatImageExtractor.defaultMaxRefs) -> [ChatImageRef] {
        ChatImageExtractor.extract(from: s, maxRefs: max)
    }

    // MARK: Markdown images

    @Test func blockquotedMediaTagIsIgnoredLikeHermes() throws {
        #expect(refs("> MEDIA:/tmp/a.png").isEmpty)
        let r = refs("> quoted\nMEDIA:/tmp/a.png")
        try #require(r.count == 1)
        #expect(r[0].source == .mediaTag)
        #expect(r[0].lineIndex == 1)
    }

    @Test func httpsImage() throws {
        let r = refs("Here: ![a cat](https://example.com/cat.png) done")
        try #require(r.count == 1)
        #expect(r[0].kind == .remoteURL)
        #expect(r[0].source == .markdownImage)
        #expect(r[0].raw == "https://example.com/cat.png")
        #expect(r[0].alt == "a cat")
        #expect(r[0].lineIndex == 0)
        #expect(r[0].columnRange == 6..<43)
    }

    @Test func httpIsInsecure() {
        let r = refs("![](http://example.com/x.jpg)")
        #expect(r.map(\.kind) == [.insecureURL])
        #expect(r[0].alt == nil)
    }

    @Test func titleAndAngleBrackets() {
        #expect(refs(#"![t](https://e.com/a.png "Title")"#).map(\.raw) == ["https://e.com/a.png"])
        #expect(refs("![t](<https://e.com/a.png>)").map(\.raw) == ["https://e.com/a.png"])
    }

    @Test func dataURL() {
        let r = refs("![dot](data:image/png;base64,iVBORw0KGgo=)")
        #expect(r.map(\.kind) == [.dataURL])
        #expect(r[0].raw == "data:image/png;base64,iVBORw0KGgo=")
    }

    @Test func rejectedSchemes() {
        #expect(refs("![x](file:///etc/a.png)").isEmpty)
        #expect(refs("![x](javascript:alert(1))").isEmpty)
        #expect(refs("![x](ftp://h/a.png)").isEmpty)
        #expect(refs("![x](data:image/svg+xml;base64,PHN2Zz4=)").isEmpty)
        #expect(refs("![x](data:text/html;base64,PGI+)").isEmpty)
        #expect(refs("![x](data:image/png,raw)").isEmpty)
        #expect(refs("[link](https://e.com/a.png)").isEmpty) // not an image
    }

    // MARK: MEDIA tags (variants from Hermes v1.1.0 tests/gateway/test_media_tag_formatting_variants.py)

    @Test func mediaBare() throws {
        let r = refs("MEDIA:/tmp/out/chart.png")
        try #require(r.count == 1)
        #expect(r[0].source == .mediaTag)
        #expect(r[0].kind == .hostPath)
        #expect(r[0].raw == "/tmp/out/chart.png")
    }

    @Test func mediaQuotingVariants() {
        #expect(refs("MEDIA: `/tmp/a b/c.png`").map(\.raw) == ["/tmp/a b/c.png"])
        #expect(refs(#"MEDIA:"/tmp/q.jpg""#).map(\.raw) == ["/tmp/q.jpg"])
        #expect(refs("MEDIA:'/tmp/s.webp'").map(\.raw) == ["/tmp/s.webp"])
        #expect(refs("**MEDIA:/tmp/bold.png**").map(\.raw) == ["/tmp/bold.png"])
        #expect(refs("Saved MEDIA:/tmp/end.png.").map(\.raw) == ["/tmp/end.png"])
        #expect(refs("media:~/Pictures/x.jpeg").map(\.raw) == ["~/Pictures/x.jpeg"])
        #expect(refs("MEDIA:/tmp/my shot.png now").map(\.raw) == ["/tmp/my shot.png"])
    }

    @Test func mediaGluedTagsDoNotMerge() {
        #expect(refs("MEDIA:/a.pngMEDIA:/b.png").map(\.raw) == ["/a.png", "/b.png"])
        #expect(refs("MEDIA:/a.png MEDIA:/b.gif").map(\.raw) == ["/a.png", "/b.gif"])
    }

    @Test func mediaNonImageProducesNoRef() {
        #expect(refs("MEDIA:/tmp/voice.ogg").isEmpty)
        #expect(refs("MEDIA:/tmp/report.pdf").isEmpty)
        #expect(refs("MEDIA:/tmp/Caddyfile").isEmpty)
        #expect(refs("MEDIA:/tmp/a.svg").isEmpty)
    }

    @Test func wholeMediaTagInInlineCodeIsMasked() {
        #expect(refs("Example: `MEDIA:/tmp/x.png`").isEmpty)
    }

    // MARK: Bare paths

    @Test func barePaths() {
        let r = refs("I saved it to /Users/me/shot.PNG, and ~/Desktop/b.heic.")
        #expect(r.map(\.raw) == ["/Users/me/shot.PNG", "~/Desktop/b.heic"])
        #expect(r.allSatisfy { $0.source == .barePath && $0.kind == .hostPath })
        #expect(refs("(see /tmp/a.gif)").map(\.raw) == ["/tmp/a.gif"])
    }

    @Test func barePathNegatives() {
        #expect(refs("key at ~/.ssh/id_ed25519").isEmpty)
        #expect(refs("/etc/hosts and /tmp/notes.txt").isEmpty)
        #expect(refs("/tmp/logo.svg").isEmpty)
        #expect(refs("a/b/c.png and x~/y.png").isEmpty)        // not anchored
        #expect(refs("https://example.com/img/a.png").isEmpty)  // inside URL
        #expect(refs("//cdn.example.com/a.png").isEmpty)
    }

    @Test func markdownURLNotReDetectedAsBarePath() {
        #expect(refs("![x](https://e.com/a.png)").count == 1)
        #expect(refs("![x](file:///tmp/a.png)").isEmpty)
    }

    // MARK: Code exclusion

    @Test func fencedCodeExcluded() {
        let text = """
        before
        ```swift
        ![x](https://e.com/in.png) MEDIA:/tmp/in.png /tmp/in2.png
        ```
        ~~~
        /tmp/tilde.png
        ~~~
        after /tmp/out.png
        """
        let r = refs(text)
        #expect(r.map(\.raw) == ["/tmp/out.png"])
        #expect(r[0].lineIndex == 7)
    }

    @Test func unclosedFenceSwallowsRest() {
        #expect(refs("```\n/tmp/a.png\n/tmp/b.png").isEmpty)
    }

    @Test func inlineCodeExcluded() {
        #expect(refs("run `open /tmp/a.png` or ``![x](https://e.com/b.png)``").isEmpty)
        #expect(refs("`code` then /tmp/c.png").map(\.raw) == ["/tmp/c.png"])
    }

    // MARK: Dedupe, cap, placement

    @Test func dedupe() {
        let r = refs("![a](https://e.com/x.png)\n![b](https://e.com/x.png)\n/tmp/p.png MEDIA:/tmp/p.png")
        #expect(r.map(\.raw) == ["https://e.com/x.png", "/tmp/p.png"])
        #expect(r[0].lineIndex == 0)
        #expect(r[1].lineIndex == 2)
        #expect(r[1].source == .barePath) // first in column order wins
    }

    @Test func cap() {
        let text = (0..<30).map { "/tmp/img\($0).png" }.joined(separator: "\n")
        #expect(refs(text).count == ChatImageExtractor.defaultMaxRefs)
        #expect(refs(text, max: 3).map(\.raw) == ["/tmp/img0.png", "/tmp/img1.png", "/tmp/img2.png"])
        #expect(refs(text, max: 0).isEmpty)
    }

    @Test func multiLinePlacementAndOrder() {
        let text = "Line zero\r\n![one](https://e.com/1.png) and /tmp/2.jpg\n\nthird MEDIA:/tmp/3.webp"
        let r = refs(text)
        #expect(r.map(\.raw) == ["https://e.com/1.png", "/tmp/2.jpg", "/tmp/3.webp"])
        #expect(r.map(\.lineIndex) == [1, 1, 3])
        #expect(r[1].columnRange == 32..<42)
        #expect(r[2].columnRange == 6..<23)
    }

    @Test func pathologicalInputIsFast() {
        let long = String(repeating: "MEDIA:/a b ", count: 2_000) + String(repeating: "![", count: 2_000)
        #expect(refs(long).isEmpty)
    }

    @Test func markdownImageWithHostPathLoadsFromHost() {
        let r = refs("Here:\n![Blue square](/tmp/scarf-img-test/blue.png)")
        #expect(r.count == 1)
        #expect(r.first?.kind == .hostPath)
        #expect(r.first?.source == .markdownImage)
        #expect(r.first?.raw == "/tmp/scarf-img-test/blue.png")
        #expect(r.first?.alt == "Blue square")
        #expect(r.first?.lineIndex == 1)
    }

    @Test func markdownImageHostPathVariants() {
        #expect(refs("![a](~/pics/a.jpg)").first?.raw == "~/pics/a.jpg")
        // file:// URLs, protocol-relative URLs, SVG, non-images, relative paths: no.
        #expect(refs("![a](file:///tmp/a.png)").isEmpty)
        #expect(refs("![a](//cdn.test/a.png)").isEmpty)
        #expect(refs("![a](/tmp/a.svg)").isEmpty)
        #expect(refs("![a](/tmp/notes.txt)").isEmpty)
        #expect(refs("![a](relative/a.png)").isEmpty)
    }
}
