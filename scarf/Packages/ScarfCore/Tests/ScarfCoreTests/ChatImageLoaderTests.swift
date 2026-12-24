#if canImport(ImageIO)
import Foundation
import ImageIO
import CoreGraphics
import UniformTypeIdentifiers
import Testing
@testable import ScarfCore

/// gh#153 step 2 — bounded, typed loading of chat image refs.
@Suite struct ChatImageLoaderTests {
    // MARK: Fixtures

    static func pngData(width: Int = 8, height: Int = 6) -> Data {
        let ctx = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let out = NSMutableData()
        let dest = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
        CGImageDestinationFinalize(dest)
        return out as Data
    }

    final class TempDir {
        let url: URL
        init() {
            url = FileManager.default.temporaryDirectory
                .appendingPathComponent("chatimg-\(UUID().uuidString)")
            try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
        func path(_ name: String) -> String { url.appendingPathComponent(name).path }
        func write(_ name: String, _ data: Data) -> String {
            let p = path(name)
            FileManager.default.createFile(atPath: p, contents: data)
            return p
        }
        deinit { try? FileManager.default.removeItem(at: url) }
    }

    static func ref(_ kind: ChatImageRef.Kind, _ raw: String) -> ChatImageRef {
        ChatImageRef(kind: kind, source: .barePath, raw: raw, alt: nil, lineIndex: 0, columnRange: 0..<raw.count)
    }

    let loader = ChatImageLoader(transport: LocalTransport())

    func refusal(_ r: ChatImageLoadResult) -> ChatImageRefusal? {
        if case .refused(let x) = r { return x }
        return nil
    }

    // MARK: Host path — success

    @Test func smallRealPNGLoadsWithThumbnailAndOriginalBytes() async throws {
        let dir = TempDir()
        let png = Self.pngData(width: 1200, height: 300)
        let p = dir.write("chart.png", png)
        let result = await loader.load(Self.ref(.hostPath, p))
        guard case .loaded(let img) = result else { Issue.record("expected loaded, got \(result)"); return }
        #expect(img.data == png)
        #expect(img.typeIdentifier == UTType.png.identifier)
        #expect(img.pixelWidth == 1200 && img.pixelHeight == 300)
        #expect(max(img.thumbnail.width, img.thumbnail.height) == ChatImageLoader.defaultThumbnailMaxPixels)
    }

    // MARK: Host path — refusals

    @Test func sshKeyStyleFileIsRefusedByExtensionBeforeAnyRead() async {
        let dir = TempDir()
        let p = dir.write("id_ed25519", Data("-----BEGIN OPENSSH PRIVATE KEY-----".utf8))
        #expect(refusal(await loader.load(Self.ref(.hostPath, p))) == .notAnImage)
    }

    @Test func symlinkNamedPngToSecretIsRefused() async throws {
        let dir = TempDir()
        let target = dir.write("id_ed25519", Data("secret".utf8))
        let link = dir.path("innocent.png")
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: target)
        #expect(refusal(await loader.load(Self.ref(.hostPath, link))) == .symlink)
    }

    @Test func symlinkToDevZeroAndToHugeFileAreRefused() async throws {
        let dir = TempDir()
        let zero = dir.path("zero.png")
        try FileManager.default.createSymbolicLink(atPath: zero, withDestinationPath: "/dev/zero")
        #expect(refusal(await loader.load(Self.ref(.hostPath, zero))) == .symlink)

        let huge = dir.write("huge.bin", Data())
        let fh = FileHandle(forWritingAtPath: huge)!
        try fh.truncate(atOffset: 64 * 1024 * 1024)
        try fh.close()
        let link = dir.path("huge.png")
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: huge)
        #expect(refusal(await loader.load(Self.ref(.hostPath, link))) == .symlink)
    }

    @Test func emptyFileIsRefused() async {
        let dir = TempDir()
        let p = dir.write("empty.png", Data())
        #expect(refusal(await loader.load(Self.ref(.hostPath, p))) == .empty)
    }

    @Test func fileOverTwentyMBIsRefusedBeforeReading() async throws {
        let dir = TempDir()
        let p = dir.write("big.png", Data())
        let fh = FileHandle(forWritingAtPath: p)!
        try fh.truncate(atOffset: UInt64(ChatImageLoader.maxBytes) + 1)
        try fh.close()
        #expect(refusal(await loader.load(Self.ref(.hostPath, p))) == .tooLarge(bytes: ChatImageLoader.maxBytes + 1))
    }

    @Test func directoryAndFifoAreNotRegularFiles() async throws {
        let dir = TempDir()
        let d = dir.path("folder.png")
        try FileManager.default.createDirectory(atPath: d, withIntermediateDirectories: false)
        #expect(refusal(await loader.load(Self.ref(.hostPath, d))) == .notARegularFile)

        let fifo = dir.path("pipe.png")
        #expect(mkfifo(fifo, 0o600) == 0)
        #expect(refusal(await loader.load(Self.ref(.hostPath, fifo))) == .notARegularFile)
    }

    @Test func missingFileIsNotFound() async {
        let dir = TempDir()
        #expect(refusal(await loader.load(Self.ref(.hostPath, dir.path("nope.png")))) == .notFound)
    }

    @Test func nonImageBytesWithPngNameAreRefused() async {
        let dir = TempDir()
        let p = dir.write("fake.png", Data("definitely not a png".utf8))
        #expect(refusal(await loader.load(Self.ref(.hostPath, p))) == .notAnImage)
    }

    @Test func transportWithoutSafeReadIsRefusedNotReadBlind() async {
        struct BlindTransport: ServerTransport {
            let contextID: ServerID = ServerContext.local.id
            let isRemote: Bool = true
            func readFile(_ path: String) throws -> Data { Issue.record("must not read"); return Data() }
            func unguardedWriteFile(_ path: String, data: Data) throws {}
            func fileExists(_ path: String) -> Bool { true }
            func stat(_ path: String) -> FileStat? { nil }
            func listDirectory(_ path: String) throws -> [String] { [] }
            func createDirectory(_ path: String) throws {}
            func removeFile(_ path: String) throws {}
            func runProcess(executable: String, args: [String], stdin: Data?, timeout: TimeInterval) throws -> ProcessResult {
                throw TransportError.other(message: "unused")
            }
            #if !os(iOS)
            func makeProcess(executable: String, args: [String]) -> Process { Process() }
            #endif
            func streamLines(executable: String, args: [String]) -> AsyncThrowingStream<String, Error> {
                AsyncThrowingStream { $0.finish() }
            }
            func streamScript(_ script: String, timeout: TimeInterval) async throws -> ProcessResult {
                throw TransportError.other(message: "unused")
            }
            func watchPaths(_ paths: [String]) -> AsyncStream<WatchEvent> { AsyncStream { $0.finish() } }
        }
        let l = ChatImageLoader(transport: BlindTransport())
        #expect(refusal(await l.load(Self.ref(.hostPath, "/tmp/x.png"))) == .unsupportedTransport)
    }

    // MARK: SSH reply parsing

    @Test func sshVerdictsParse() {
        let cap: Int64 = 10
        #expect(SSHTransport.parseRegularFileReply(Data("L\n".utf8), maxBytes: cap) == .refused(.symlink))
        #expect(SSHTransport.parseRegularFileReply(Data("X\n".utf8), maxBytes: cap) == .refused(.notARegularFile))
        #expect(SSHTransport.parseRegularFileReply(Data("E\n".utf8), maxBytes: cap) == .refused(.empty))
        #expect(SSHTransport.parseRegularFileReply(Data("B 999\n".utf8), maxBytes: cap) == .refused(.tooLarge(bytes: 999)))
        #expect(SSHTransport.parseRegularFileReply(Data("O\nabc".utf8), maxBytes: cap) == .data(Data("abc".utf8)))
        // A file that grew between the check and `head -c cap+1`.
        #expect(SSHTransport.parseRegularFileReply(Data("O\n01234567890".utf8), maxBytes: cap) == .refused(.tooLarge(bytes: 11)))
        #expect(SSHTransport.parseRegularFileReply(Data("banner junk".utf8), maxBytes: cap) == .refused(.unsupported))
    }

    // MARK: URLs

    @Test func httpURLIsNeverFetched() async {
        #expect(refusal(await loader.load(Self.ref(.insecureURL, "http://example.com/a.png"))) == .insecureURL)
    }

    @Test func dataURLRoundTripsAndRefusesOverCapAndBadBase64() async {
        let png = Self.pngData()
        let ok = "data:image/png;base64," + png.base64EncodedString()
        guard case .loaded(let img) = await loader.load(Self.ref(.dataURL, ok)) else {
            Issue.record("data URL should load"); return
        }
        #expect(img.data == png)

        let small = ChatImageLoader(transport: LocalTransport(), maxBytes: 1024)
        let big = "data:image/png;base64," + Data(count: 4096).base64EncodedString()
        guard case .tooLarge = refusal(await small.load(Self.ref(.dataURL, big))) else {
            Issue.record("expected tooLarge"); return
        }
        #expect(refusal(await loader.load(Self.ref(.dataURL, "data:image/png;base64,%%%%"))) == .invalidDataURL)
        #expect(refusal(await loader.load(Self.ref(.dataURL, "data:image/svg+xml;base64,PHN2Zz4="))) == .notAnImage)
    }

    static func stubbedLoader(maxBytes: Int64 = ChatImageLoader.maxBytes) -> ChatImageLoader {
        ChatImageLoader(transport: LocalTransport(), maxBytes: maxBytes, timeout: 5) {
            let c = URLSessionConfiguration.ephemeral
            c.protocolClasses = [StubProtocol.self]
            return c
        }
    }

    @Test func remoteSameHostLoads() async {
        let r = await Self.stubbedLoader().load(Self.ref(.remoteURL, "https://a.test/ok.png"))
        guard case .loaded(let img) = r else { Issue.record("got \(r)"); return }
        #expect(img.data == Self.pngData())
    }

    @Test func remoteCrossHostRedirectIsRefused() async {
        let r = await Self.stubbedLoader().load(Self.ref(.remoteURL, "https://a.test/redirect.png"))
        #expect(refusal(r) == .crossHostRedirect(to: "b.test"))
    }

    @Test func remoteNonImageAndOversizeAreRefused() async {
        #expect(refusal(await Self.stubbedLoader().load(Self.ref(.remoteURL, "https://a.test/html.png"))) == .notAnImage)
        guard case .tooLarge = refusal(await Self.stubbedLoader(maxBytes: 1000).load(Self.ref(.remoteURL, "https://a.test/big.png"))) else {
            Issue.record("expected tooLarge"); return
        }
    }
}

/// No-network URL stub. Routes are fixed by path.
final class StubProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let url = request.url!
        func respond(_ status: Int, _ type: String, _ body: Data, length: Bool = true) {
            var headers = ["Content-Type": type]
            if length { headers["Content-Length"] = "\(body.count)" }
            let resp = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
            client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: body)
            client?.urlProtocolDidFinishLoading(self)
        }
        switch (url.host, url.path) {
        case ("a.test", "/ok.png"), ("b.test", "/ok.png"):
            respond(200, "image/png", ChatImageLoaderTests.pngData())
        case ("a.test", "/redirect.png"):
            let target = URL(string: "https://b.test/ok.png")!
            let resp = HTTPURLResponse(url: url, statusCode: 302, httpVersion: "HTTP/1.1",
                                       headerFields: ["Location": target.absoluteString])!
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: target), redirectResponse: resp)
        case ("a.test", "/html.png"):
            respond(200, "text/html", Data("<html>nope</html>".utf8))
        case ("a.test", "/big.png"):
            respond(200, "image/png", Data(count: 5000), length: false)
        default:
            respond(404, "text/plain", Data())
        }
    }
}
#endif
