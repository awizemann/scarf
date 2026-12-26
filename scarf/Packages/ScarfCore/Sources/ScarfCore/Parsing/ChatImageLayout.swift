import Foundation
import UniformTypeIdentifiers

/// One image reference plus the single `URL` value built from it (gh#153).
///
/// Security rule: the consent check and the fetch must use the SAME `URL`
/// value. A target is built once per ref; both
/// `ChatImageConsentModel.state(for:)` and `ChatImageLoader.load(_:)` read
/// `remoteURL` from it, so nothing re-parses or normalizes `ref.raw` in
/// between.
public struct ChatImageTarget: Sendable, Hashable, Identifiable {
    public let ref: ChatImageRef
    /// `URL(string: ref.raw)` for `.remoteURL` refs, built exactly once;
    /// `nil` for every other kind (or when the string doesn't parse).
    public let remoteURL: URL?

    public init(_ ref: ChatImageRef) {
        self.ref = ref
        self.remoteURL = ref.kind == .remoteURL ? URL(string: ref.raw) : nil
    }

    /// Stable within one message: the extractor de-duplicates on kind + raw.
    public var id: String { "\(ref.kind)|\(ref.raw)" }
}

/// A run of a settled message: either markdown text, or the images that
/// belong under the line just before them.
public enum ChatImageSegment: Sendable, Equatable {
    case text(String)
    case images([ChatImageTarget])
}

public enum ChatImageLayout {
    /// Splits `text` so each group of images sits directly after the line
    /// that mentioned it. With no refs the whole text is one `.text`
    /// segment. Lines are split the same way the extractor counts them
    /// (`\n` and `\r\n`), so `lineIndex` lines up. The extractor never
    /// returns refs inside fenced code, so a split never cuts a fence.
    public static func segments(text: String, refs: [ChatImageRef]) -> [ChatImageSegment] {
        guard !refs.isEmpty else { return [.text(text)] }
        var byLine: [Int: [ChatImageTarget]] = [:]
        for ref in refs { byLine[ref.lineIndex, default: []].append(ChatImageTarget(ref)) }

        let lines = text.split(omittingEmptySubsequences: false) { $0 == "\n" || $0 == "\r\n" }
        var out: [ChatImageSegment] = []
        var pending: [Substring] = []
        func flushText() {
            guard !pending.isEmpty else { return }
            let chunk = pending.joined(separator: "\n")
            pending.removeAll()
            if !chunk.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                out.append(.text(chunk))
            }
        }
        for (index, line) in lines.enumerated() {
            pending.append(line)
            if let targets = byLine.removeValue(forKey: index) {
                flushText()
                out.append(.images(targets))
            }
        }
        flushText()
        // Refs pointing past the end (shouldn't happen) still show, last.
        let leftovers = byLine.keys.sorted().flatMap { byLine[$0] ?? [] }
        if !leftovers.isEmpty { out.append(.images(leftovers)) }
        return out
    }

    /// Extracts and lays out a settled message, memoized per message.
    public static func segments(
        sessionId: String, messageId: Int, text: String,
        cache: ChatImageSegmentCache = .shared
    ) -> [ChatImageSegment] {
        let key = ChatImageSegmentCache.Key(sessionId: sessionId, messageId: messageId, textHash: text.hashValue)
        if let hit = cache.value(for: key) { return hit }
        let result = segments(text: text, refs: ChatImageExtractor.extract(from: text))
        cache.store(result, for: key)
        return result
    }

    /// Default name for "Save…": the source file name when there is one,
    /// else `image`, with the extension of the decoded type (so a `.jpg`
    /// path that is really PNG saves as `.png`). Never contains `/` or `:`
    /// and never starts with a dot.
    public static func suggestedFilename(for ref: ChatImageRef, typeIdentifier: String) -> String {
        var base: String
        switch ref.kind {
        case .hostPath:
            base = (ref.raw as NSString).lastPathComponent
        case .remoteURL, .insecureURL:
            let last = URL(string: ref.raw)?.lastPathComponent ?? ""
            base = last == "/" ? "" : last
        case .dataURL:
            base = ""
        }
        base = (base as NSString).deletingPathExtension
        base = String(base.map { $0 == "/" || $0 == ":" || $0.isNewline ? "-" : $0 })
        while base.hasPrefix(".") { base.removeFirst() }
        base = base.trimmingCharacters(in: .whitespaces)
        if base.isEmpty { base = "image" }
        let ext = UTType(typeIdentifier)?.preferredFilenameExtension
        guard let ext, !ext.isEmpty else { return base }
        return "\(base).\(ext)"
    }

    /// VoiceOver label: alt text, else the file name, else a generic word.
    public static func accessibilityLabel(for ref: ChatImageRef) -> String {
        if let alt = ref.alt?.trimmingCharacters(in: .whitespacesAndNewlines), !alt.isEmpty {
            return alt
        }
        switch ref.kind {
        case .hostPath:
            let name = (ref.raw as NSString).lastPathComponent
            return name.isEmpty ? String(localized: "Chat image") : String(localized: "Image \(name)")
        case .remoteURL, .insecureURL:
            if let url = URL(string: ref.raw) {
                let name = url.lastPathComponent
                if !name.isEmpty, name != "/" { return String(localized: "Image \(name)") }
                if let host = url.host { return String(localized: "Image from \(host)") }
            }
            return String(localized: "Chat image")
        case .dataURL:
            return String(localized: "Embedded image")
        }
    }
}

/// Small bounded cache of laid-out messages. Settled messages
/// (`id != 0`) are immutable, so session + id identifies the text; the
/// text's hash guards against an id being reused for other text. In-memory
/// only, so the per-process `Hasher` seed is fine.
public final class ChatImageSegmentCache: @unchecked Sendable {
    public struct Key: Hashable, Sendable {
        let sessionId: String
        let messageId: Int
        let textHash: Int
        public init(sessionId: String, messageId: Int, textHash: Int) {
            self.sessionId = sessionId
            self.messageId = messageId
            self.textHash = textHash
        }
    }

    public static let shared = ChatImageSegmentCache()

    private let lock = NSLock()
    private var storage: [Key: [ChatImageSegment]] = [:]
    private var order: [Key] = []
    public let capacity: Int

    public init(capacity: Int = 512) { self.capacity = max(1, capacity) }

    public func value(for key: Key) -> [ChatImageSegment]? {
        lock.lock(); defer { lock.unlock() }
        return storage[key]
    }

    public func store(_ value: [ChatImageSegment], for key: Key) {
        lock.lock(); defer { lock.unlock() }
        if storage.updateValue(value, forKey: key) == nil { order.append(key) }
        while order.count > capacity {
            storage.removeValue(forKey: order.removeFirst())
        }
    }

    public var count: Int {
        lock.lock(); defer { lock.unlock() }
        return storage.count
    }
}
