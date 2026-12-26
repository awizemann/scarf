import Foundation

/// Unified I/O surface shared by local and remote Hermes installations.
///
/// **Design rationale.** The services that read Hermes state (`~/.hermes/…`)
/// and spawn the `hermes` CLI all boil down to a handful of primitives:
/// read/write/list files, stat file attributes, run a process to completion,
/// spawn a long-running stdio process for streaming, take a consistent DB
/// snapshot, observe file changes. `ServerTransport` exposes exactly those
/// primitives so the same service code works against either a local
/// filesystem or a remote host reached over SSH.
///
/// The primitives are deliberately **synchronous where possible** (file I/O,
/// process `run` + wait) so services don't need to become `async` end-to-end.
/// Streaming stdio (log tail, ACP JSON-RPC) goes through the
/// `streamLines(...)` async-stream variant so `Foundation.Process` never
/// appears in the public protocol — that's iOS-unavailable and would break
/// the ScarfCore compile for the iOS app target.
public protocol ServerTransport: Sendable {
    /// Identifies the context this transport serves. Used for cache
    /// namespacing (e.g. per-server SQLite snapshot directories).
    nonisolated var contextID: ServerID { get }

    /// `true` if this transport talks to a remote host over SSH.
    nonisolated var isRemote: Bool { get }

    // MARK: - Files

    nonisolated func readFile(_ path: String) throws -> Data
    /// Atomic write: the file at `path` is either the previous contents or
    /// the new contents, never a partial write. Preserves `0600` mode for
    /// paths that match `.env` conventions so secrets stay owner-only.
    nonisolated func unguardedWriteFile(_ path: String, data: Data) throws
    nonisolated func fileExists(_ path: String) -> Bool
    nonisolated func stat(_ path: String) -> FileStat?
    /// Read `path` only if it is a regular, non-empty, non-symlink file of
    /// at most `maxBytes` — checked BEFORE any byte is read (lstat
    /// semantics on the final component), and the read itself is bounded
    /// so a file that grows or is swapped mid-read still can't exceed the
    /// cap. `~/` resolves against the transport's own home. Used for
    /// untrusted paths (gh#153 chat images); see ``RegularFileRead``.
    /// Throws only for transport failure; refusals are values.
    nonisolated func readRegularFile(_ path: String, maxBytes: Int64) throws -> RegularFileRead
    /// Stat MANY paths, ideally in one transport round-trip.
    ///
    /// The point of this existing at all is the remote case: `stat` is one
    /// SSH round-trip, so a caller that wants to know whether any of a
    /// dozen files changed paid a dozen. Every change-detection fast path
    /// in the app (the cockpit's per-facet short-circuit, the widget
    /// re-read guards) asks that question, so it gets one call. Paths that
    /// do not exist are simply ABSENT from the result — the same
    /// information `stat` returning nil carries.
    ///
    /// **`nil` means DO NOT TRUST THIS ANSWER**, and is a different thing
    /// from an empty map. A batched implementation has to line replies up
    /// with inputs, and a reply it cannot line up (stray stdout, a path it
    /// refuses to send, a sick connection) must not be turned into a map
    /// of guesses: a wrong-but-STABLE signature freezes every
    /// short-circuit that consumes it until the app is restarted, and a
    /// fabricated all-absent map sends the caller down its full reload
    /// path over the very transport that just failed. Callers treat `nil`
    /// as "keep what you have and ask again next tick".
    nonisolated func statAll(_ paths: [String]) -> [String: FileStat]?
    nonisolated func listDirectory(_ path: String) throws -> [String]
    /// Create directories including intermediates. No-op if already present.
    nonisolated func createDirectory(_ path: String) throws
    /// Delete a file. No-op if absent.
    nonisolated func removeFile(_ path: String) throws

    // MARK: - Processes

    /// Run a process to completion and capture its stdout/stderr. For remote
    /// transports this actually invokes `ssh host -- executable args…` under
    /// the hood; for local it spawns `executable` directly.
    ///
    /// `timeout` is REQUIRED. It was `TimeInterval?` and the `nil` arm of both
    /// Mac conformers was a bare, unbounded `waitUntilExit()` — a latent C10
    /// hole that no call site had to think about, because forgetting the
    /// budget and asking for no budget looked the same at the seam. Making it
    /// non-optional turns that into a compile error (round-5 decision 5).
    nonisolated func runProcess(
        executable: String,
        args: [String],
        stdin: Data?,
        timeout: TimeInterval
    ) throws -> ProcessResult

    /// The `async` seam for the same run — round-6 decision 11.
    ///
    /// ``runProcess(executable:args:stdin:timeout:)`` BLOCKS its caller's
    /// thread, and its callers are `async`: on iOS every call sat inside a
    /// `Task.detached`, so the wait ran on the cooperative pool (one thread
    /// per core, unable to grow) while the work it waited for ran on that
    /// same pool — the caller competing with the thing it is waiting for.
    /// Charter C10.
    ///
    /// ``ScarfIOS/CitadelServerTransport`` OVERRIDES this with its own
    /// `async` exec, so the iOS path has no blocking bridge at all. The
    /// default implementation below hands the synchronous call a thread of
    /// its own via ``OffPool``, which is a strictly smaller claim: the wait
    /// no longer holds a pool thread, but the transport's internals are
    /// still synchronous. Converting the two Mac transports end-to-end is
    /// `t-02f830f4`.
    nonisolated func asyncRunProcess(
        executable: String,
        args: [String],
        stdin: Data?,
        timeout: TimeInterval
    ) async throws -> ProcessResult

    /// Return a `Process` configured for the target — already pointed at the
    /// right executable with the right arguments, but **not yet started**.
    /// Callers attach their own `Pipe`s and call `run()`. Used by the Mac
    /// app's ACPClient+Mac factory and (historically) by HermesLogService's
    /// streaming tail.
    ///
    /// **Platform-gated.** `Foundation.Process` is macOS/Linux-only — it is
    /// NOT available on iOS. The iOS app uses `streamLines(...)` for any
    /// streaming-stdio need; `makeProcess` exists solely for the Mac /
    /// Linux-CI code paths that already depended on it.
    #if !os(iOS)
    nonisolated func makeProcess(executable: String, args: [String]) -> Process

    /// As `makeProcess(executable:args:)` but spawns the process with its
    /// working directory set to `cwd` (when non-nil + present). Used for
    /// project-scoped `hermes acp` chats: Hermes reads a project's context
    /// files (AGENTS.md / CLAUDE.md / .cursorrules) from the PROCESS cwd, so
    /// the spawn dir — not the ACP `session/new` cwd — is what loads them.
    /// A default impl (below) ignores `cwd`, so transports that don't need
    /// it require no change.
    nonisolated func makeProcess(executable: String, args: [String], cwd: String?) -> Process

    /// As `makeProcess(executable:args:cwd:)` but also delivers a Scarf
    /// `HERMES_ENVIRONMENT_HINT` (gh#142), composed with — never replacing —
    /// the hint the target host already has (see ``EnvironmentHintComposer``).
    /// `SSHTransport` embeds it in the remote command (the local
    /// `Process.environment` never reaches the remote); `LocalTransport`
    /// sets it on the returned process's environment, which a caller that
    /// replaces `environment` afterwards must compose again itself
    /// (`ACPClient.forMacApp` does). A nil `environmentHint` is exactly the
    /// 3-arg spawn. The default impl ignores the hint.
    nonisolated func makeProcess(
        executable: String, args: [String], cwd: String?, environmentHint: EnvironmentHintRequest?
    ) -> Process
    #endif

    /// Platform-neutral streaming exec. Runs `executable args…` on the target
    /// and yields one stdout line per `AsyncThrowingStream` element (newline
    /// framing, stripped). The stream finishes on EOF / clean exit and errors
    /// with `TransportError.commandFailed` on non-zero exit.
    ///
    /// Callers must iterate the stream to consume bytes — the underlying
    /// subprocess / SSH channel is started lazily on first iteration and
    /// torn down when the iterator is dropped.
    ///
    /// Replaces the stdout-pipe dance that `makeProcess` required; services
    /// like `HermesLogService` migrated here in M3.
    nonisolated func streamLines(
        executable: String,
        args: [String]
    ) -> AsyncThrowingStream<String, Error>

    /// Binary-safe streaming exec. Same shape as `streamLines` but yields
    /// arbitrary `Data` chunks of stdout instead of newline-delimited
    /// strings. Required by the backup feature: `tar -czf -` produces
    /// gzipped tar bytes that must NOT be decoded as UTF-8 / split on
    /// `\n` — `streamLines` would silently corrupt the archive.
    ///
    /// Stream finishes on EOF / clean exit; errors with
    /// `TransportError.commandFailed` on non-zero exit (carrying the
    /// captured stderr tail). Chunk sizes are whatever the underlying
    /// pipe returns from `availableData`, typically 4–64 KB on macOS.
    nonisolated func streamRawBytes(
        executable: String,
        args: [String]
    ) -> AsyncThrowingStream<Data, Error>

    /// Pipe a multi-line shell script through `/bin/sh -s` on the
    /// target and return its captured output. The script travels as a
    /// single opaque byte stream — no per-line shell interpolation,
    /// no per-arg quoting — so `"$VAR"` references, here-docs, and
    /// nested quotes survive untouched.
    ///
    /// Replaces the old `snapshotSQLite` + scp pipeline. Used by
    /// `RemoteSQLiteBackend` to invoke `sqlite3 -readonly -json` over
    /// SSH per query (or per batch). Local transport runs the script
    /// in-process via `/bin/sh -c`. SSH transport delegates to
    /// `SSHScriptRunner` (ControlMaster-shared channel). Citadel
    /// transport (iOS) base64-encodes the script + decodes remotely
    /// to skirt Citadel's missing-stdin support.
    ///
    /// Throws on transport failures (host unreachable, ssh exit 255,
    /// timeout). Returns `ProcessResult` with the script's exit code
    /// + stdout + stderr on completion — non-zero exit is NOT a
    /// throw; callers inspect `exitCode` and decide.
    nonisolated func streamScript(_ script: String, timeout: TimeInterval) async throws -> ProcessResult

    // MARK: - Watching

    /// Observe changes to a set of paths and yield events when any of them
    /// change. Local: FSEvents. Remote: polls `stat` mtime every 3s.
    nonisolated func watchPaths(_ paths: [String]) -> AsyncStream<WatchEvent>

    /// `watchPaths`, but with the caller's own per-path signature memory.
    ///
    /// A polling watcher has to baseline before it can report a delta, so
    /// the FIRST poll after a (re)start is silent by construction — and a
    /// change that lands inside that window is swallowed forever. That is
    /// only tolerable while restarts are rare; when the caller restarts the
    /// poller because its watch set changed, the baseline belongs to the
    /// CALLER, not to the stream. Pass a store and a restart resumes from
    /// what the previous stream already knew: paths it has seen keep their
    /// signature (so a change during the gap is reported), paths it has not
    /// are seeded silently (so an added path is not a spurious delta).
    nonisolated func watchPaths(
        _ paths: [String], baseline: WatchBaselineStore?
    ) -> AsyncStream<WatchEvent>
}

/// Per-path signature memory shared between a watcher and the polling
/// streams it starts. Mutable across stream restarts on purpose — it is
/// the thing that must OUTLIVE them.
///
/// The signature is `mtime-seconds:size`, not mtime alone. One-second
/// mtime granularity is the resolution `stat` reports over SSH, so two
/// writes inside the same second are one signature; pairing size with it
/// catches the overwhelmingly common case of that pair (a file that grew
/// or shrank) at zero extra cost. It is not a hash and does not pretend
/// to be one — a same-second, same-size rewrite is still invisible until
/// the next poll that differs.
public final class WatchBaselineStore: @unchecked Sendable {
    private let lock = NSLock()
    private var signatures: [String: String] = [:]

    public init() {}

    /// The key a whole-reply blob signature is filed under when a poll's
    /// lines can't be matched to paths one-for-one. `\u{0}` cannot occur in
    /// a POSIX path, so this can never collide with a real one.
    public static let blobKey = "\u{0}blob"

    /// Is `key` one of ours rather than a watched path? Reserved keys are
    /// the store's own bookkeeping and outlive any single poll's path set.
    private static func isReserved(_ key: String) -> Bool { key.hasPrefix("\u{0}") }

    /// Fold a fresh poll into the baseline.
    ///
    /// - Returns: `true` when a path we ALREADY had a signature for now has
    ///   a different one. A path seen for the first time is recorded and
    ///   reported as no change; paths absent from `fresh` are forgotten so
    ///   a shrinking watch set can't keep answering for paths nobody
    ///   watches.
    ///
    ///   RESERVED KEYS SURVIVE. `fresh` is authoritative about PATHS — it
    ///   is a full poll — and about nothing else. Replacing the map
    ///   wholesale also erased ``blobKey``, so on a host that alternates
    ///   between aligned and misaligned replies the blob fallback was
    ///   re-seeded as first-sight on every aligned poll, and every change it
    ///   was the only witness to went unreported. The mirror image of the
    ///   bug `merge` exists to fix.
    @discardableResult
    public func apply(_ fresh: [String: String]) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        var changed = false
        for (path, signature) in fresh {
            if let known = signatures[path], known != signature { changed = true }
        }
        var next = fresh
        for (key, signature) in signatures where Self.isReserved(key) && next[key] == nil {
            next[key] = signature
        }
        signatures = next
        return changed
    }

    /// Fold a PARTIAL poll into the baseline, keeping everything it does
    /// not mention.
    ///
    /// `apply` is the authoritative form: it replaces the map, because a
    /// full poll knows about every path. A partial one does not, and using
    /// `apply` for it forgets the baselines it is silent about — after
    /// which the next full poll re-baselines those paths silently and the
    /// changes that landed in between are gone. That is exactly what a
    /// misaligned SSH reply did to the whole per-path map.
    ///
    /// - Returns: `true` when a key it DOES mention had a different
    ///   signature before.
    @discardableResult
    public func merge(_ fresh: [String: String]) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        var changed = false
        for (path, signature) in fresh {
            if let known = signatures[path], known != signature { changed = true }
            signatures[path] = signature
        }
        return changed
    }

    /// Test seam: the signature currently held for `path`, if any.
    public func signature(for path: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return signatures[path]
    }

    public func reset() {
        lock.lock()
        defer { lock.unlock() }
        signatures.removeAll()
    }
}

public extension ServerTransport {
    /// Default `async` seam: the synchronous run on a thread of its own.
    ///
    /// `OffPool.run`, never `Task.detached` — a detached task is still the
    /// cooperative pool, which is the defect this seam exists to remove
    /// (round-6 decision 11, lesson 15). `Result` because `OffPool.run` is
    /// non-throwing by design: the work always runs to completion and it is
    /// the AWAIT a cancelled caller abandons.
    nonisolated func asyncRunProcess(
        executable: String,
        args: [String],
        stdin: Data?,
        timeout: TimeInterval
    ) async throws -> ProcessResult {
        try await OffPool.run {
            Result {
                try self.runProcess(
                    executable: executable, args: args, stdin: stdin, timeout: timeout)
            }
        }.get()
    }

    /// Default: one `stat` per path. Correct everywhere and cheap on a
    /// local filesystem; `SSHTransport` overrides it with a single shell
    /// command so the remote case is one round-trip instead of N.
    ///
    /// Never `nil`: a per-path loop has nothing to line up, so every
    /// answer it gives is one it actually looked at.
    nonisolated func statAll(_ paths: [String]) -> [String: FileStat]? {
        var result: [String: FileStat] = [:]
        for path in paths where result[path] == nil {
            if let info = stat(path) { result[path] = info }
        }
        return result
    }

    /// Default: ignore the baseline and use the stream's own. Correct for
    /// the local FSEvents transport (which has no baseline — it is
    /// event-driven, not polled) and for test fakes.
    nonisolated func watchPaths(
        _ paths: [String], baseline: WatchBaselineStore?
    ) -> AsyncStream<WatchEvent> {
        watchPaths(paths)
    }
}

public extension ServerTransport {
    /// Default: backup-class binary streaming isn't implemented for
    /// every transport (notably the iOS `CitadelServerTransport`,
    /// which doesn't expose a raw stdout pipe). Concrete Mac
    /// transports override this. The fallback yields a stream that
    /// throws on first iteration so callers fail fast rather than
    /// hanging silently.
    nonisolated func streamRawBytes(
        executable: String,
        args: [String]
    ) -> AsyncThrowingStream<Data, Error> {
        AsyncThrowingStream { continuation in
            continuation.finish(throwing: TransportError.other(
                message: "streamRawBytes is not supported on this transport"
            ))
        }
    }

    #if !os(iOS)
    /// Default: ignore `cwd` and fall back to the 2-arg spawn. Concrete
    /// transports that can honor a working directory (Local, SSH) override
    /// this; test fakes + iOS inherit the no-op.
    nonisolated func makeProcess(executable: String, args: [String], cwd: String?) -> Process {
        makeProcess(executable: executable, args: args)
    }

    /// Default: ignore the hint and fall back to the 3-arg spawn. Local and
    /// SSH override; test fakes + iOS inherit the no-op.
    nonisolated func makeProcess(
        executable: String, args: [String], cwd: String?, environmentHint: EnvironmentHintRequest?
    ) -> Process {
        makeProcess(executable: executable, args: args, cwd: cwd)
    }
    #endif
}

/// Stat-style file metadata. `nil` (return value) means the file does not
/// exist or couldn't be queried.
public struct FileStat: Sendable, Hashable {
    public let size: Int64
    public let mtime: Date
    public let isDirectory: Bool
    /// The path itself is a symbolic link. Local and SSH `stat` describe
    /// the link, not its target, so a link to a directory reports
    /// `isDirectory == false`; a caller that wants to follow links (the
    /// skills walk, which mirrors Hermes's `os.walk(followlinks=True)`)
    /// needs to know to look again. Always `false` from a transport whose
    /// stat already follows links (SFTP STAT on iOS).
    public let isSymbolicLink: Bool

    public init(
        size: Int64,
        mtime: Date,
        isDirectory: Bool,
        isSymbolicLink: Bool = false
    ) {
        self.size = size
        self.mtime = mtime
        self.isDirectory = isDirectory
        self.isSymbolicLink = isSymbolicLink
    }
}

/// Result of a one-shot process invocation.
public struct ProcessResult: Sendable {
    public let exitCode: Int32
    public let stdout: Data
    public let stderr: Data


    public init(
        exitCode: Int32,
        stdout: Data,
        stderr: Data
    ) {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
    }
    public nonisolated var stdoutString: String { String(data: stdout, encoding: .utf8) ?? "" }
    public nonisolated var stderrString: String { String(data: stderr, encoding: .utf8) ?? "" }
}

public enum WatchEvent: Sendable {
    /// Any path in the watched set changed; implementations may coalesce
    /// rapid changes into one event. Consumers should treat this as "refresh
    /// whatever you were displaying" rather than expecting fine-grained
    /// per-path signals.
    case anyChanged
}

/// Outcome of ``ServerTransport/readRegularFile(_:maxBytes:)``.
public enum RegularFileRead: Sendable, Equatable {
    case data(Data)
    case refused(RegularFileRefusal)
}

public enum RegularFileRefusal: Sendable, Equatable {
    case notFound
    case symlink
    case notARegularFile
    case empty
    case tooLarge(bytes: Int64)
    /// The transport has no safe way to check before reading.
    case unsupported
}

extension ServerTransport {
    /// Conservative default for transports (and test doubles) without a
    /// safe pre-read check: refuse rather than read blind.
    public nonisolated func readRegularFile(_ path: String, maxBytes: Int64) throws -> RegularFileRead {
        .refused(.unsupported)
    }
}
