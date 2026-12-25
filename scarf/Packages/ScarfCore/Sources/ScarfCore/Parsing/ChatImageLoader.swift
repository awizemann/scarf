#if canImport(ImageIO)
import Foundation
import ImageIO
import CoreGraphics

/// A chat image that passed every gate: bounded original bytes (kept for the
/// full-size viewer / Save) plus a decoded thumbnail. gh#153 step 2.
///
/// `@unchecked Sendable`: every stored property is immutable, and `CGImage`
/// is an immutable CF object safe to share across threads.
public struct LoadedChatImage: @unchecked Sendable {
    public let ref: ChatImageRef
    public let data: Data
    /// ImageIO type identifier, e.g. `public.png`.
    public let typeIdentifier: String
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let thumbnail: CGImage
}

/// Why a ref was not shown. Every case is UI-presentable.
public enum ChatImageRefusal: Error, Sendable, Equatable {
    case tooLarge(bytes: Int64)
    case notAnImage
    case notARegularFile
    case symlink
    case empty
    case notFound
    case insecureURL
    case crossHostRedirect(to: String)
    case network(String)
    case httpStatus(Int)
    case invalidDataURL
    case decodeFailed
    /// The transport can't verify a file before reading it.
    case unsupportedTransport
    case cancelled
}

public enum ChatImageLoadResult: Sendable {
    case loaded(LoadedChatImage)
    case refused(ChatImageRefusal)
}

/// Turns a ``ChatImageRef`` into a ``LoadedChatImage`` or a typed refusal.
/// UI-free; Mac and iOS. Host paths go through the window's
/// ``ServerTransport`` (no consent — decided for gh#153); remote URLs are
/// fetched here but the consent gate belongs to the caller (step 3).
public struct ChatImageLoader: Sendable {
    public static let maxBytes: Int64 = 20 * 1024 * 1024
    public static let defaultThumbnailMaxPixels = 640
    /// Longest side of the image the full-size viewer decodes. Bounds memory
    /// for tiny, highly compressible files with huge pixel dimensions.
    public static let viewerMaxPixels = 6000
    /// Smaller sizes for phones (ScarfGo): thumbnails and viewer image.
    public static let compactThumbnailMaxPixels = 400
    public static let compactViewerMaxPixels = 4096

    /// Downsamples encoded image bytes so neither side exceeds `maxPixels`
    /// (never upscales). `nil` when the bytes aren't a decodable raster.
    public static func downsample(_ data: Data, maxPixels: Int) -> CGImage? {
        guard case .success(let d) = decode(data, maxPixels: maxPixels) else { return nil }
        return d.thumb
    }

    public let transport: any ServerTransport
    public let maxBytes: Int64
    public let thumbnailMaxPixels: Int
    public let timeout: TimeInterval
    /// Base configuration for remote fetches; tests inject `protocolClasses`.
    /// Cookie/cache/credential settings are always overridden.
    private let sessionConfiguration: @Sendable () -> URLSessionConfiguration

    public init(
        transport: any ServerTransport,
        maxBytes: Int64 = ChatImageLoader.maxBytes,
        thumbnailMaxPixels: Int = ChatImageLoader.defaultThumbnailMaxPixels,
        timeout: TimeInterval = 20,
        sessionConfiguration: @escaping @Sendable () -> URLSessionConfiguration = { .ephemeral }
    ) {
        self.transport = transport
        self.maxBytes = maxBytes
        self.thumbnailMaxPixels = thumbnailMaxPixels
        self.timeout = timeout
        self.sessionConfiguration = sessionConfiguration
    }

    /// `load(_:)` on a detached task, so transport reads
    /// and ImageIO decode never run on the caller's actor (the main actor
    /// in the UI). Cancelling the caller cancels the work.
    /// Waits for a slot in `gate` first (at most `gate.limit` loads at once).
    public func loadDetached(_ target: ChatImageTarget,
                             gate: ChatImageLoadGate = .shared) async -> ChatImageLoadResult {
        let loader = self
        let work = Task.detached(priority: .userInitiated) { () -> ChatImageLoadResult in
            do { try await gate.acquire() } catch { return .refused(.cancelled) }
            let result = await loader.load(target)
            await gate.release()
            return result
        }
        return await withTaskCancellationHandler {
            await work.value
        } onCancel: {
            work.cancel()
        }
    }

    public func load(_ ref: ChatImageRef) async -> ChatImageLoadResult {
        await load(ChatImageTarget(ref))
    }

    /// Loads `target`. For a remote ref this fetches exactly
    /// `target.remoteURL` — the same `URL` value the consent model checked
    /// (`ChatImageConsentModel.state(for:)`); the raw
    /// string is never re-parsed between the consent check and the fetch.
    public func load(_ target: ChatImageTarget) async -> ChatImageLoadResult {
        let ref = target.ref
        let bytes: Result<Data, ChatImageRefusal>
        switch ref.kind {
        case .insecureURL:
            return .refused(.insecureURL)
        case .dataURL:
            bytes = decodeDataURL(ref.raw)
        case .hostPath:
            bytes = await readHostPath(ref.raw)
        case .remoteURL:
            bytes = await fetchRemote(target.remoteURL)
        }
        if Task.isCancelled { return .refused(.cancelled) }
        switch bytes {
        case .failure(let r): return .refused(r)
        case .success(let data):
            switch Self.decode(data, maxPixels: thumbnailMaxPixels) {
            case .failure(let r): return .refused(r)
            case .success(let d):
                return .loaded(LoadedChatImage(
                    ref: ref, data: data, typeIdentifier: d.type,
                    pixelWidth: d.width, pixelHeight: d.height, thumbnail: d.thumb))
            }
        }
    }

    // MARK: - Host path

    private func readHostPath(_ path: String) async -> Result<Data, ChatImageRefusal> {
        let ext = (path as NSString).pathExtension.lowercased()
        guard ChatImageExtractor.imageExtensions.contains(ext) else { return .failure(.notAnImage) }
        let transport = self.transport
        let cap = maxBytes
        // Transport file verbs are synchronous (SSH round-trip / SFTP bridge);
        // keep them off the caller's executor.
        let read: Result<RegularFileRead, Error> = await Task.detached {
            Result { try transport.readRegularFile(path, maxBytes: cap) }
        }.value
        switch read {
        case .failure(let e): return .failure(.network(e.localizedDescription))
        case .success(.data(let d)):
            // Transports already bound the read; this is the belt to that.
            guard Int64(d.count) <= cap else { return .failure(.tooLarge(bytes: Int64(d.count))) }
            return .success(d)
        case .success(.refused(let r)):
            switch r {
            case .notFound: return .failure(.notFound)
            case .symlink: return .failure(.symlink)
            case .notARegularFile: return .failure(.notARegularFile)
            case .empty: return .failure(.empty)
            case .tooLarge(let b): return .failure(.tooLarge(bytes: b))
            case .unsupported: return .failure(.unsupportedTransport)
            }
        }
    }

    // MARK: - data: URL

    func decodeDataURL(_ raw: String) -> Result<Data, ChatImageRefusal> {
        let lower = raw.lowercased()
        guard lower.hasPrefix("data:image/"),
              let comma = raw.firstIndex(of: ",") else { return .failure(.invalidDataURL) }
        let header = lower[lower.index(lower.startIndex, offsetBy: 11)..<comma]
        guard header.hasSuffix(";base64") else { return .failure(.invalidDataURL) }
        let type = String(header.prefix { $0 != ";" })
        guard ChatImageExtractor.dataImageTypes.contains(type) else { return .failure(.notAnImage) }
        let payload = raw[raw.index(after: comma)...]
        // Base64 inflates by 4/3; refuse before allocating the decode.
        let estimated = Int64(payload.utf8.count) / 4 * 3
        guard estimated <= maxBytes + 3 else { return .failure(.tooLarge(bytes: estimated)) }
        guard let data = Data(base64Encoded: String(payload), options: .ignoreUnknownCharacters),
              !data.isEmpty
        else { return .failure(.invalidDataURL) }
        guard Int64(data.count) <= maxBytes else { return .failure(.tooLarge(bytes: Int64(data.count))) }
        return .success(data)
    }

    // MARK: - Remote URL

    private func fetchRemote(_ url: URL?) async -> Result<Data, ChatImageRefusal> {
        guard let url, url.scheme?.lowercased() == "https", let host = url.host else {
            return .failure(.insecureURL)
        }
        let config = sessionConfiguration()
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout
        let fetch = BoundedImageFetch(originalHost: host, maxBytes: maxBytes)
        let session = URLSession(configuration: config, delegate: fetch, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url)
        request.setValue("image/*", forHTTPHeaderField: "Accept")
        return await fetch.run(session.dataTask(with: request))
    }

    // MARK: - Decode

    struct Decoded { let type: String; let width: Int; let height: Int; let thumb: CGImage }

    static func decode(_ data: Data, maxPixels: Int) -> Result<Decoded, ChatImageRefusal> {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let type = CGImageSourceGetType(source) as String?,
              CGImageSourceGetCount(source) > 0
        else { return .failure(.notAnImage) }
        // Vector / non-raster containers ImageIO may recognise (PDF) aren't
        // chat images.
        guard type != "com.adobe.pdf" else { return .failure(.notAnImage) }
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let width = props?[kCGImagePropertyPixelWidth] as? Int ?? 0
        let height = props?[kCGImagePropertyPixelHeight] as? Int ?? 0
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, maxPixels),
        ]
        guard let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return .failure(.decodeFailed)
        }
        return .success(Decoded(type: type, width: width, height: height, thumb: thumb))
    }
}

/// Session delegate for one bounded fetch: refuses cross-host redirects,
/// aborts past the cap, and requires an image Content-Type or image bytes.
/// State is guarded by a lock; URLSession calls it on its own queue.
private final class BoundedImageFetch: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let originalHost: String
    private let maxBytes: Int64
    private let lock = NSLock()
    private var buffer = Data()
    private var refusal: ChatImageRefusal?
    private var contentType: String?
    private var continuation: CheckedContinuation<Result<Data, ChatImageRefusal>, Never>?

    init(originalHost: String, maxBytes: Int64) {
        self.originalHost = originalHost.lowercased()
        self.maxBytes = maxBytes
    }

    func run(_ task: URLSessionDataTask) async -> Result<Data, ChatImageRefusal> {
        await withTaskCancellationHandler {
            await withCheckedContinuation { cont in
                lock.withLock { continuation = cont }
                task.resume()
            }
        } onCancel: {
            lock.withLock { refusal = refusal ?? .cancelled }
            task.cancel()
        }
    }

    private func fail(_ r: ChatImageRefusal, _ task: URLSessionTask) {
        lock.withLock { if refusal == nil { refusal = r } }
        task.cancel()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        let newHost = request.url?.host?.lowercased()
        guard newHost == originalHost, request.url?.scheme?.lowercased() == "https" else {
            fail(.crossHostRedirect(to: request.url?.host ?? request.url?.absoluteString ?? "?"), task)
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
                    didReceive response: URLResponse,
                    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            fail(.httpStatus(http.statusCode), dataTask)
            completionHandler(.cancel)
            return
        }
        if response.expectedContentLength > maxBytes {
            fail(.tooLarge(bytes: response.expectedContentLength), dataTask)
            completionHandler(.cancel)
            return
        }
        lock.withLock { contentType = response.mimeType?.lowercased() }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let over: Int64? = lock.withLock {
            buffer.append(data)
            return Int64(buffer.count) > maxBytes ? Int64(buffer.count) : nil
        }
        if let over { fail(.tooLarge(bytes: over), dataTask) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let (cont, result): (CheckedContinuation<Result<Data, ChatImageRefusal>, Never>?, Result<Data, ChatImageRefusal>) = lock.withLock {
            let c = continuation
            continuation = nil
            if let refusal { return (c, .failure(refusal)) }
            if let error { return (c, .failure(.network(error.localizedDescription))) }
            if buffer.isEmpty { return (c, .failure(.empty)) }
            let isImageType = contentType?.hasPrefix("image/") == true && contentType != "image/svg+xml"
            if !isImageType && !Self.sniffsAsImage(buffer) { return (c, .failure(.notAnImage)) }
            return (c, .success(buffer))
        }
        cont?.resume(returning: result)
    }

    private static func sniffsAsImage(_ data: Data) -> Bool {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return false }
        return CGImageSourceGetType(src) != nil && CGImageSourceGetCount(src) > 0
    }
}
#endif
