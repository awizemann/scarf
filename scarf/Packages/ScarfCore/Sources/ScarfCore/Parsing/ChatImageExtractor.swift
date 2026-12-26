import Foundation

/// One inline-image reference found in a settled assistant message (gh#153).
///
/// Pure data: the extractor never loads, validates, or touches the
/// filesystem/network. The UI decides what to fetch, under what consent.
public struct ChatImageRef: Sendable, Equatable, Hashable {
    public enum Kind: Sendable, Equatable, Hashable {
        /// `![alt](https://…)`.
        case remoteURL
        /// `![alt](http://…)` — reported (not dropped) so the UI can show a
        /// "insecure image" card instead of loading it silently.
        case insecureURL
        /// `![alt](data:image/<type>;base64,…)`.
        case dataURL
        /// A path on the Hermes host: a `MEDIA:<path>` tag or a bare
        /// absolute / `~/` path ending in an image extension.
        case hostPath
    }

    public enum Source: Sendable, Equatable, Hashable {
        case markdownImage
        case mediaTag
        case barePath
    }

    public let kind: Kind
    public let source: Source
    /// URL / data URL / path exactly as it should be resolved (MEDIA quotes
    /// and trailing punctuation already stripped, `~` NOT expanded — the
    /// host decides what `~` means).
    public let raw: String
    /// Markdown alt text; `nil` for MEDIA tags and bare paths, or when empty.
    public let alt: String?
    /// 0-based line index in the message (split on `\n`), so the UI can
    /// place the image below the line that mentioned it
    /// (`\n` and `\r\n` both end a line).
    public let lineIndex: Int
    /// Character (grapheme) offsets of the whole construct within that line.
    public let columnRange: Range<Int>

    public init(kind: Kind, source: Source, raw: String, alt: String?, lineIndex: Int, columnRange: Range<Int>) {
        self.kind = kind
        self.source = source
        self.raw = raw
        self.alt = alt
        self.lineIndex = lineIndex
        self.columnRange = columnRange
    }
}

/// Finds inline-image references in a settled assistant message.
///
/// Single linear pass per line, hand-written scanners (no regex), so there
/// is no backtracking risk on long/adversarial replies.
///
/// Rules:
/// - Fenced code blocks (``` / ~~~, up to 3 leading spaces, closed by a
///   fence of the same char at least as long) and inline code spans are
///   masked. A backtick quote directly after `MEDIA:` is a path quote, not
///   code — same as Hermes.
/// - `![alt](url)` with `https`, `http` (→ `.insecureURL`) or
///   `data:image/<raster type>;base64,` URLs. Every other scheme is ignored.
/// - `MEDIA:<path>` tags, following Hermes v1.1.0
///   `gateway/platforms/base.py`: `MEDIA_TAG_CLEANUP_RE` (L1157-1166),
///   `_normalize_media_tag_path` (L1231-1235), `_mask_protected_spans`
///   (L3015-3036) and `extract_media` (L3058). Case-insensitive keyword,
///   optional whitespace, then a `` ` ``/`"`/`'` quoted path or a bare path
///   anchored at `/` or `~/`; a bare path may span single spaces and ends at
///   the first known extension followed by a boundary (whitespace, quote,
///   `*,;:)]}[`, CJK punctuation, the next `MEDIA:`, a sentence-final `.`,
///   or EOL). Only image extensions yield a ref; audio/PDF/etc. stay text.
///   A whole tag inside inline code is a directive in Hermes only if it
///   validates on disk; we can't check that here, so it stays masked.
///   A tag on a line starting with `>` (a blockquote) is ignored, as Hermes
///   masks those lines.
///   Windows `X:\` anchors are skipped (Scarf hosts are macOS/Linux).
/// - Bare `/…` or `~/…` paths ending in an image extension, preceded by
///   start-of-line, whitespace, or `(` `[` `"` `'` `<` — so the path inside
///   `https://host/a.png` never matches.
/// - Identical refs (kind + raw) are de-duplicated (first wins) and the
///   result is capped at `maxRefs`.
///
/// SVG is excluded everywhere: ImageIO/NSImage can't rasterize it reliably
/// and SVG can carry script/external references.
public enum ChatImageExtractor {
    public static let defaultMaxRefs = 12

    /// Raster formats ImageIO decodes on macOS/iOS.
    public static let imageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "bmp", "tif", "tiff",
    ]

    /// Hermes `MEDIA_DELIVERY_EXTS` (base.py L1128-1138) — used only to find
    /// where a bare MEDIA path ends, so `MEDIA:/a.pdf` is consumed (and not
    /// re-detected) even though it yields no ref.
    static let mediaDeliveryExtensions: Set<String> = [
        "png", "jpg", "jpeg", "gif", "webp", "bmp", "tiff", "svg",
        "mp4", "mov", "avi", "mkv", "webm", "3gp",
        "mp3", "m2a", "wav", "ogg", "opus", "m4a", "flac",
        "pdf", "docx", "doc", "odt", "rtf", "txt", "md", "epub",
        "xlsx", "xls", "ods", "csv", "tsv", "json", "xml", "yaml", "yml",
        "kmz", "kml", "geojson", "gpx",
        "pptx", "ppt", "odp", "key",
        "zip", "tar", "gz", "tgz", "bz2", "xz", "7z", "rar", "apk", "ipa",
        "html", "htm", "heic", "heif", "tif",
    ]

    static let dataImageTypes: Set<String> = [
        "png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "bmp", "tiff",
    ]

    private static let cjkTerminators: Set<Character> = Set("（）〈〉《》：，。；！？、\u{201C}\u{201D}\u{2018}\u{2019}【】")

    public static func extract(from text: String, maxRefs: Int = defaultMaxRefs) -> [ChatImageRef] {
        guard maxRefs > 0, !text.isEmpty else { return [] }
        var refs: [ChatImageRef] = []
        var seen = Set<String>()
        var fence: (char: Character, count: Int)?

        // "\r\n" is one grapheme in Swift, so split on both forms.
        let lines = text.split(omittingEmptySubsequences: false) { $0 == "\n" || $0 == "\r\n" }
        for (lineIndex, sub) in lines.enumerated() {
            let line = Array(sub)
            if let marker = fenceMarker(line) {
                if let open = fence {
                    if marker.char == open.char, marker.count >= open.count, marker.rest.allSatisfy(\.isWhitespace) {
                        fence = nil
                    }
                } else {
                    fence = (marker.char, marker.count)
                }
                continue
            }
            if fence != nil { continue }

            for ref in scanLine(line, lineIndex: lineIndex) {
                let key = "\(ref.kind)|\(ref.raw)"
                guard seen.insert(key).inserted else { continue }
                refs.append(ref)
                if refs.count >= maxRefs { return refs }
            }
        }
        return refs
    }

    // MARK: - Line scanning

    private static func fenceMarker(_ line: [Character]) -> (char: Character, count: Int, rest: ArraySlice<Character>)? {
        var i = 0
        while i < line.count, i < 3, line[i] == " " { i += 1 }
        guard i < line.count, line[i] == "`" || line[i] == "~" else { return nil }
        let c = line[i]
        var j = i
        while j < line.count, line[j] == c { j += 1 }
        guard j - i >= 3 else { return nil }
        return (c, j - i, line[j...])
    }

    /// Ranges of inline code spans (backtick run closed by an equal run on
    /// the same line). A span opened right after `MEDIA:` (+ spaces) is a
    /// path quote and is not masked.
    private static func codeMask(_ line: [Character]) -> [Bool] {
        var mask = [Bool](repeating: false, count: line.count)
        var i = 0
        while i < line.count {
            guard line[i] == "`" else { i += 1; continue }
            var j = i
            while j < line.count, line[j] == "`" { j += 1 }
            let run = j - i
            // find closing run of the same length
            var k = j
            var close: Int?
            while k < line.count {
                if line[k] == "`" {
                    var e = k
                    while e < line.count, line[e] == "`" { e += 1 }
                    if e - k == run { close = e; break }
                    k = e
                } else { k += 1 }
            }
            guard let end = close else { i = j; continue }
            if !followsMediaKeyword(line, at: i) {
                for p in i..<end { mask[p] = true }
            }
            i = end
        }
        return mask
    }

    private static func followsMediaKeyword(_ line: [Character], at index: Int) -> Bool {
        var p = index - 1
        while p >= 0, line[p].isWhitespace { p -= 1 }
        return p >= 5 && matchesMedia(line, at: p - 5)
    }

    private static func matchesMedia(_ line: [Character], at i: Int) -> Bool {
        guard i >= 0, i + 6 <= line.count else { return false }
        return String(line[i..<(i + 6)]).uppercased() == "MEDIA:"
    }

    private static func scanLine(_ line: [Character], lineIndex: Int) -> [ChatImageRef] {
        let mask = codeMask(line)
        var claimed = [Bool](repeating: false, count: line.count)
        var out: [(Int, ChatImageRef)] = []

        func claim(_ r: Range<Int>) { for p in r { claimed[p] = true } }

        // 1. Markdown images.
        var i = 0
        while i + 1 < line.count {
            if line[i] == "!", line[i + 1] == "[", !mask[i],
               let (ref, end) = markdownImage(line, start: i, lineIndex: lineIndex) {
                claim(i..<end)
                if let ref { out.append((i, ref)) }
                i = end
            } else { i += 1 }
        }

        // 2. MEDIA tags. Hermes masks whole `^>.*$` blockquote lines before
        // extracting (`_mask_protected_spans`, v1.1.0), so a quoted tag is
        // never delivered — skip them here too.
        i = line.first == ">" ? line.count : 0
        while i + 6 <= line.count {
            if !mask[i], !claimed[i], matchesMedia(line, at: i),
               let (raw, end) = mediaTag(line, keywordAt: i) {
                claim(i..<end)
                if isImagePath(raw) {
                    out.append((i, ChatImageRef(kind: .hostPath, source: .mediaTag, raw: raw, alt: nil,
                                                lineIndex: lineIndex, columnRange: i..<end)))
                }
                i = end
            } else { i += 1 }
        }

        // 3. Bare paths.
        i = 0
        while i < line.count {
            let c = line[i]
            guard (c == "/" || c == "~"), !mask[i], !claimed[i] else { i += 1; continue }
            let prevOK = i == 0 || line[i - 1].isWhitespace || "([\"'<".contains(line[i - 1])
            let anchorOK = c == "/"
                ? !(i + 1 < line.count && line[i + 1] == "/")
                : (i + 1 < line.count && line[i + 1] == "/")
            guard prevOK, anchorOK else { i += 1; continue }
            var j = i
            while j < line.count, !line[j].isWhitespace, !mask[j], !claimed[j],
                  !"\"'<>`".contains(line[j]) { j += 1 }
            var end = j
            while end > i, ",.;:)]}!?*".contains(line[end - 1]) { end -= 1 }
            let raw = String(line[i..<end])
            if isImagePath(raw) {
                out.append((i, ChatImageRef(kind: .hostPath, source: .barePath, raw: raw, alt: nil,
                                            lineIndex: lineIndex, columnRange: i..<end)))
            }
            i = max(j, i + 1)
        }

        return out.sorted { $0.0 < $1.0 }.map(\.1)
    }

    // MARK: - Markdown image

    /// Parses `![alt](url "optional title")` at `start`. Returns nil when it
    /// isn't syntactically an image; `(nil, end)` when it is but the scheme
    /// is ignored (so the URL isn't re-scanned as a bare path).
    private static func markdownImage(_ line: [Character], start: Int, lineIndex: Int) -> (ChatImageRef?, Int)? {
        var i = start + 2
        let altStart = i
        while i < line.count, line[i] != "]" { i += 1 }
        guard i + 1 < line.count, line[i + 1] == "(" else { return nil }
        let alt = String(line[altStart..<i]).trimmingCharacters(in: .whitespaces)
        i += 2
        while i < line.count, line[i] == " " { i += 1 }
        var angled = false
        if i < line.count, line[i] == "<" { angled = true; i += 1 }
        let urlStart = i
        while i < line.count, !line[i].isWhitespace, line[i] != ")", !(angled && line[i] == ">") { i += 1 }
        let url = String(line[urlStart..<i])
        if angled, i < line.count, line[i] == ">" { i += 1 }
        while i < line.count, line[i] != ")" { i += 1 }   // optional title
        guard i < line.count else { return nil }
        let end = i + 1
        // A markdown image may point at a file on the Hermes host:
        // `![x](/tmp/a.png)`, or `![x](~/a.png)`.
        // The markdown span is claimed, so the bare-path pass never sees it.
        if let path = markdownHostPath(url) {
            return (ChatImageRef(kind: .hostPath, source: .markdownImage, raw: path,
                                 alt: alt.isEmpty ? nil : alt,
                                 lineIndex: lineIndex, columnRange: start..<end), end)
        }
        guard let kind = classifyURL(url) else { return (nil, end) }
        return (ChatImageRef(kind: kind, source: .markdownImage, raw: url, alt: alt.isEmpty ? nil : alt,
                             lineIndex: lineIndex, columnRange: start..<end), end)
    }

    static func classifyURL(_ url: String) -> ChatImageRef.Kind? {
        let lower = url.lowercased()
        if lower.hasPrefix("https://"), lower.count > 8 { return .remoteURL }
        if lower.hasPrefix("http://"), lower.count > 7 { return .insecureURL }
        if lower.hasPrefix("data:image/") {
            let afterType = lower.dropFirst("data:image/".count)
            guard let semi = afterType.firstIndex(of: ";") else { return nil }
            let type = String(afterType[..<semi])
            guard dataImageTypes.contains(type),
                  afterType[semi...].hasPrefix(";base64,"),
                  afterType[semi...].count > ";base64,".count else { return nil }
            return .dataURL
        }
        return nil
    }

    // MARK: - MEDIA tag

    /// Parses a MEDIA tag whose keyword starts at `k`. Returns the
    /// normalized path and the end offset of the consumed tag.
    private static func mediaTag(_ line: [Character], keywordAt k: Int) -> (String, Int)? {
        var i = k + 6
        while i < line.count, line[i].isWhitespace { i += 1 }
        guard i < line.count else { return nil }
        let q = line[i]
        if q == "`" || q == "\"" || q == "'" {
            var j = i + 1
            while j < line.count, line[j] != q { j += 1 }
            guard j < line.count, j > i + 1 else { return nil }
            let path = normalize(String(line[(i + 1)..<j]))
            guard path.hasPrefix("/") || path.hasPrefix("~/") else { return nil }
            return (path, j + 1)
        }
        let anchored = line[i] == "/" || (line[i] == "~" && i + 1 < line.count && line[i + 1] == "/")
        guard anchored else { return nil }

        // Non-greedy: first ".ext" (known delivery ext) followed by a boundary.
        // Spaces allowed; stops at the next MEDIA: keyword. Linear: each
        // position is visited once and the ext check is bounded (≤8 chars).
        var j = i + 1
        while j < line.count {
            if matchesMedia(line, at: j) { break }
            if line[j] == ".", let extEnd = knownExtEnd(line, dot: j), isBoundary(line, at: extEnd) {
                return (normalize(String(line[i..<extEnd])), extEnd)
            }
            j += 1
        }
        // Unknown/no extension: Hermes delivers only after on-disk
        // validation; consume the whitespace-bounded token, yield no image.
        var e = i
        while e < line.count, !line[e].isWhitespace, !"`\"'".contains(line[e]) {
            if e > i, matchesMedia(line, at: e) { break }
            e += 1
        }
        return (normalize(String(line[i..<e])), e)
    }

    private static func knownExtEnd(_ line: [Character], dot: Int) -> Int? {
        var e = dot + 1
        while e < line.count, e - dot <= 8, line[e].isLetter || line[e].isNumber { e += 1 }
        guard e > dot + 1 else { return nil }
        let ext = String(line[(dot + 1)..<e]).lowercased()
        return mediaDeliveryExtensions.contains(ext) ? e : nil
    }

    private static func isBoundary(_ line: [Character], at p: Int) -> Bool {
        guard p < line.count else { return true }
        let c = line[p]
        if c.isWhitespace || "`\"'*,;:)]}[_".contains(c) || cjkTerminators.contains(c) { return true }
        if matchesMedia(line, at: p) { return true }
        if c == "." { return p + 1 >= line.count || line[p + 1].isWhitespace }
        return false
    }

    /// Port of Hermes `_normalize_media_tag_path` (base.py L1231-1235).
    static func normalize(_ raw: String) -> String {
        var path = raw.trimmingCharacters(in: .whitespaces)
        if path.count >= 2, let f = path.first, f == path.last, "`\"'".contains(f) {
            path = String(path.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
        }
        while let f = path.first, "`\"'".contains(f) { path.removeFirst() }
        while let l = path.last, "`\"',.;:)}]".contains(l) { path.removeLast() }
        return path
    }

    /// A markdown image target that names a file on the Hermes host, or nil.
    /// Only plain absolute (`/…`) or home (`~/…`) paths; `file://` URLs stay
    /// refused, as step 1 decided.
    static func markdownHostPath(_ url: String) -> String? {
        let isPath = (url.hasPrefix("/") && !url.hasPrefix("//")) || url.hasPrefix("~/")
        return isPath && isImagePath(url) ? url : nil
    }

    static func isImagePath(_ path: String) -> Bool {
        guard path.hasPrefix("/") || path.hasPrefix("~/") else { return false }
        guard let dot = path.lastIndex(of: "."), let slash = path.lastIndex(of: "/"), dot > slash else { return false }
        let ext = path[path.index(after: dot)...].lowercased()
        return imageExtensions.contains(ext)
    }
}
