import Testing
import Foundation
@testable import ScarfCore

/// M5 iOS feature ViewModels: Memory (read/write), Cron (read-only
/// JSON), Skills (read-only directory scan). All exercised through
/// `LocalTransport` against tmpfs paths so the suite runs on Linux
/// CI with the same file-I/O codepaths iOS hits (just without SFTP
/// in front).
@Suite(.serialized) struct M5FeatureVMTests {

    /// Build a context rooted at a fresh tmp directory. Also pre-
    /// creates the Hermes subfolders so the VMs' `paths.*` resolve
    /// to real locations.
    @MainActor
    private func makeFakeHermes() throws -> (context: ServerContext, home: URL) {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("scarf-m5-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        // We can't easily override ServerContext.paths without building
        // a new ServerKind, and HermesPathSet is keyed on "home". So
        // we LIE to ServerContext.local by symlinking? No — too risky.
        // Instead: construct a remote-kind context whose remoteHome
        // points at our tmp dir, then install a custom transport
        // factory that returns a LocalTransport pointed at local
        // files. LocalTransport ignores the path's "remote-ness"
        // since on Linux everything resolves to the actual FS.
        // hermesBinaryHint points at a path that can't exist so the
        // gh#112 CLI fallbacks (`hermes config path` / `config show`)
        // fail hermetically instead of finding the developer machine's
        // real hermes install through the LocalTransport shim.
        let kind = ServerKind.ssh(SSHConfig(
            host: "fake.invalid",
            remoteHome: tmp.path,
            hermesBinaryHint: "/nonexistent/scarf-test-hermes"
        ))
        let ctx = ServerContext(id: UUID(), displayName: "fake", kind: kind)
        // Pre-create subdirs the VMs look for.
        try FileManager.default.createDirectory(
            at: tmp.appendingPathComponent("memories"),
            withIntermediateDirectories: true
        )
        try FileManager.default.createDirectory(
            at: tmp.appendingPathComponent("cron"),
            withIntermediateDirectories: true
        )
        try FileManager.default.createDirectory(
            at: tmp.appendingPathComponent("skills"),
            withIntermediateDirectories: true
        )
        return (ctx, tmp)
    }

    /// Wrap each test body in a factory override so `ctx.makeTransport()`
    /// returns a `LocalTransport` instead of trying to spawn a real SSH
    /// subprocess. The `.serialized` suite trait guarantees no other test
    /// in *this* suite races on the factory static. Cross-suite races used
    /// to bite us when M3TransportTests ran in parallel — fixed by moving
    /// every factory-touching test into this suite.
    @MainActor
    private func withLocalTransportFactory<T>(
        _ body: @MainActor () async throws -> T
    ) async throws -> T {
        let previous = ServerContext.sshTransportFactory
        defer { ServerContext.sshTransportFactory = previous }
        ServerContext.sshTransportFactory = { id, _, _ in
            LocalTransport(contextID: id)
        }
        return try await body()
    }

    // MARK: - Memory

    @Test @MainActor func memoryLoadsEmptyWhenFileMissing() async throws {
        try await withLocalTransportFactory { [self] in
            let (ctx, _) = try makeFakeHermes()
            let vm = IOSMemoryViewModel(kind: .memory, context: ctx)
            await vm.load()
            #expect(vm.text == "")
            #expect(vm.originalText == "")
            #expect(vm.isLoading == false)
            #expect(vm.hasUnsavedChanges == false)
        }
    }

    @Test @MainActor func memoryRoundTripsFileContent() async throws {
        try await withLocalTransportFactory { [self] in
            let (ctx, home) = try makeFakeHermes()
            // Seed a MEMORY.md file.
            let seed = "# Known facts\n\n- scarf is a Hermes companion\n"
            try seed.write(
                to: home.appendingPathComponent("memories/MEMORY.md"),
                atomically: true,
                encoding: .utf8
            )

            let vm = IOSMemoryViewModel(kind: .memory, context: ctx)
            await vm.load()
            #expect(vm.text == seed)
            #expect(vm.originalText == seed)
            #expect(!vm.hasUnsavedChanges)

            vm.text = seed + "- also does iOS now\n"
            #expect(vm.hasUnsavedChanges)

            let saved = await vm.save()
            #expect(saved)
            #expect(!vm.hasUnsavedChanges)

            // Re-load via a fresh VM to confirm persistence.
            let vm2 = IOSMemoryViewModel(kind: .memory, context: ctx)
            await vm2.load()
            #expect(vm2.text.contains("iOS"))
        }
    }

    @Test @MainActor func memoryRevertRestoresOriginal() async throws {
        try await withLocalTransportFactory { [self] in
            let (ctx, home) = try makeFakeHermes()
            try "seed".write(
                to: home.appendingPathComponent("memories/USER.md"),
                atomically: true,
                encoding: .utf8
            )
            let vm = IOSMemoryViewModel(kind: .user, context: ctx)
            await vm.load()
            vm.text = "scratch edit"
            #expect(vm.hasUnsavedChanges)
            vm.revert()
            #expect(vm.text == "seed")
            #expect(!vm.hasUnsavedChanges)
        }
    }

    @Test func memoryKindPathRouting() {
        // Pin that .memory → memoryMD, .user → userMD.
        let ctx = ServerContext.local
        #expect(IOSMemoryViewModel.Kind.memory.path(on: ctx) == ctx.paths.memoryMD)
        #expect(IOSMemoryViewModel.Kind.user.path(on: ctx) == ctx.paths.userMD)
    }

    // MARK: - Cron

    @Test @MainActor func cronEmptyWhenJobsFileMissing() async throws {
        try await withLocalTransportFactory { [self] in
            let (ctx, _) = try makeFakeHermes()
            let vm = IOSCronViewModel(context: ctx)
            await vm.load()
            #expect(vm.jobs.isEmpty)
            #expect(vm.lastError == nil) // "missing file" is not an error
            #expect(vm.isLoading == false)
        }
    }

    /// S08-F3: iOS names the host's zone next to a time-of-day phrase,
    /// read from the same `config.yaml` key Hermes reads (`timezone`,
    /// `hermes_time.py:83-106` @ v2026.9.24).
    @Test @MainActor func cronSchedulePhraseNamesTheConfiguredHostZone() async throws {
        try await withLocalTransportFactory { [self] in
            let (ctx, home) = try makeFakeHermes()
            try "model:\n  default: m\ntimezone: Pacific/Kiritimati\n".write(
                to: home.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
            let vm = IOSCronViewModel(context: ctx)
            await vm.load()
            #expect(vm.scheduleZoneNote == "Pacific/Kiritimati")
            let job = HermesCronJob(id: "j1", name: "N", prompt: "p", model: nil,
                                    schedule: CronSchedule(kind: "cron", display: "0 9 * * *", expression: "0 9 * * *"),
                                    enabled: true, state: "scheduled")
            #expect(vm.schedulePhrase(for: job) == "Daily at 9 AM (Pacific/Kiritimati)")
        }
    }

    /// No `timezone` key on a remote host: Hermes uses the server's local
    /// time, which the phone can't see.
    @Test @MainActor func cronSchedulePhraseSaysHostTimeWithoutAConfiguredZone() async throws {
        try await withLocalTransportFactory { [self] in
            let (ctx, _) = try makeFakeHermes()
            let vm = IOSCronViewModel(context: ctx)
            await vm.load()
            #expect(vm.scheduleZoneNote == "host time")
        }
    }

    @Test @MainActor func cronLoadsAndSortsJobs() async throws {
        try await withLocalTransportFactory { [self] in
            let (ctx, home) = try makeFakeHermes()
            // Two enabled, one disabled — verify disabled sinks to bottom.
            let json = #"""
            {
              "jobs": [
                {
                  "id": "b",
                  "name": "Late riser",
                  "prompt": "brief me",
                  "skills": null,
                  "model": null,
                  "schedule": {"kind": "cron", "run_at": null, "display": "9am weekdays", "expression": "0 9 * * 1-5"},
                  "enabled": true,
                  "state": "scheduled",
                  "deliver": null,
                  "next_run_at": "2026-04-24T09:00:00Z",
                  "last_run_at": null,
                  "last_error": null,
                  "pre_run_script": null,
                  "delivery_failures": 0,
                  "last_delivery_error": null,
                  "timeout_type": null,
                  "timeout_seconds": null,
                  "silent": false
                },
                {
                  "id": "a",
                  "name": "Early bird",
                  "prompt": "wake me",
                  "skills": null,
                  "model": null,
                  "schedule": {"kind": "cron", "run_at": null, "display": "6am daily", "expression": "0 6 * * *"},
                  "enabled": true,
                  "state": "scheduled",
                  "deliver": "discord:general",
                  "next_run_at": "2026-04-23T06:00:00Z",
                  "last_run_at": null,
                  "last_error": null,
                  "pre_run_script": null,
                  "delivery_failures": 0,
                  "last_delivery_error": null,
                  "timeout_type": null,
                  "timeout_seconds": null,
                  "silent": false
                },
                {
                  "id": "c",
                  "name": "Off",
                  "prompt": "quiet",
                  "skills": null,
                  "model": null,
                  "schedule": {"kind": "interval", "run_at": null, "display": "every hour", "expression": null},
                  "enabled": false,
                  "state": "scheduled",
                  "deliver": null,
                  "next_run_at": null,
                  "last_run_at": null,
                  "last_error": null,
                  "pre_run_script": null,
                  "delivery_failures": 0,
                  "last_delivery_error": null,
                  "timeout_type": null,
                  "timeout_seconds": null,
                  "silent": false
                }
              ],
              "updated_at": "2026-04-22T12:00:00Z"
            }
            """#
            try json.write(
                to: home.appendingPathComponent("cron/jobs.json"),
                atomically: true,
                encoding: .utf8
            )
            let vm = IOSCronViewModel(context: ctx)
            await vm.load()
            #expect(vm.lastError == nil)
            try #require(vm.jobs.count == 3)
            // Enabled + next_run_at earlier → first
            #expect(vm.jobs[0].name == "Early bird")
            #expect(vm.jobs[1].name == "Late riser")
            // Disabled → last
            #expect(vm.jobs[2].name == "Off")
            #expect(vm.jobs[0].deliveryDisplay?.contains("Discord") == true)
        }
    }

    @Test @MainActor func cronSurfacesDecodeErrors() async throws {
        try await withLocalTransportFactory { [self] in
            let (ctx, home) = try makeFakeHermes()
            try "garbage, not json".write(
                to: home.appendingPathComponent("cron/jobs.json"),
                atomically: true,
                encoding: .utf8
            )
            let vm = IOSCronViewModel(context: ctx)
            await vm.load()
            #expect(vm.lastError != nil)
            #expect(vm.jobs.isEmpty)
        }
    }

    // MARK: - Skills

    @Test @MainActor func skillsEmptyWhenDirMissing() async throws {
        try await withLocalTransportFactory { [self] in
            let (ctx, home) = try makeFakeHermes()
            // Remove the skills/ dir we pre-created.
            try FileManager.default.removeItem(
                at: home.appendingPathComponent("skills")
            )
            let vm = SkillsViewModel(context: ctx)
            // Before any load the view must be able to tell "not asked yet"
            // from "asked, nothing there": `isLoading` alone starts false.
            #expect(vm.hasLoaded == false)
            #expect(vm.isLoading == false)
            await vm.load()
            #expect(vm.categories.isEmpty)
            #expect(vm.lastError == nil)
            #expect(vm.hasLoaded)
            #expect(vm.isLoading == false)
            // The home is there, only `skills/` is not: that is "nothing
            // installed", not "could not read".
            #expect(vm.couldNotReadHome == false)
        }
    }

    /// A home that cannot be seen at all (an unreachable server reads the
    /// same way: every `fileExists` is false) must not be reported as
    /// "nothing installed".
    @Test @MainActor func skillsEmptyBecauseTheHomeIsGoneIsNotNothingInstalled() async throws {
        try await withLocalTransportFactory { [self] in
            let (ctx, home) = try makeFakeHermes()
            try FileManager.default.removeItem(at: home)
            let vm = SkillsViewModel(context: ctx)
            await vm.load()
            #expect(vm.categories.isEmpty)
            #expect(vm.hasLoaded)
            #expect(vm.couldNotReadHome)
        }
    }

    /// Two loads at once — first appearance plus the capability re-run —
    /// must leave `isLoading` false only when both are done, and must not
    /// leave it stuck on.
    @Test @MainActor func skillsOverlappingLoadsEndNotLoading() async throws {
        try await withLocalTransportFactory { [self] in
            let (ctx, _) = try makeFakeHermes()
            let vm = SkillsViewModel(context: ctx)
            async let first: Void = vm.load()
            async let second: Void = vm.load()
            _ = await (first, second)
            #expect(vm.isLoading == false)
            #expect(vm.hasLoaded)
        }
    }

    @Test @MainActor func skillsScansCategoryAndSkillStructure() async throws {
        try await withLocalTransportFactory { [self] in
            let (ctx, home) = try makeFakeHermes()
            let skills = home.appendingPathComponent("skills")
            let dev = skills.appendingPathComponent("dev")
            let personal = skills.appendingPathComponent("personal")
            try FileManager.default.createDirectory(at: dev, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: personal, withIntermediateDirectories: true)
            // dev/git/
            let devGit = dev.appendingPathComponent("git")
            try FileManager.default.createDirectory(at: devGit, withIntermediateDirectories: true)
            try "".write(to: devGit.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
            try "".write(to: devGit.appendingPathComponent("helpers.sh"), atomically: true, encoding: .utf8)
            // personal/journaling/
            let pJournal = personal.appendingPathComponent("journaling")
            try FileManager.default.createDirectory(at: pJournal, withIntermediateDirectories: true)
            try "".write(to: pJournal.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
            // Dotfile should be filtered
            try "".write(to: pJournal.appendingPathComponent(".DS_Store"), atomically: true, encoding: .utf8)

            let vm = SkillsViewModel(context: ctx)
            await vm.load()
            try #require(vm.categories.count == 2)
            #expect(vm.categories[0].name == "dev")
            #expect(vm.categories[1].name == "personal")
            try #require(vm.categories[0].skills.count == 1)
            #expect(vm.categories[0].skills[0].name == "git")
            #expect(vm.categories[0].skills[0].files.sorted() == ["SKILL.md", "helpers.sh"])
            // Dotfile filtered out
            try #require(vm.categories[1].skills.count == 1)
            #expect(vm.categories[1].skills[0].files == ["SKILL.md"])
        }
    }

    @Test @MainActor func skillsSkipsEmptyCategories() async throws {
        try await withLocalTransportFactory { [self] in
            let (ctx, home) = try makeFakeHermes()
            // Empty category shouldn't appear in the list.
            try FileManager.default.createDirectory(
                at: home.appendingPathComponent("skills/empty-cat"),
                withIntermediateDirectories: true
            )
            let vm = SkillsViewModel(context: ctx)
            await vm.load()
            #expect(vm.categories.isEmpty)
        }
    }

    // MARK: - RichChatViewModel PendingPermission public init

    #if canImport(SQLite3)
    @Test func pendingPermissionMemberwise() throws {
        let p = RichChatViewModel.PendingPermission(
            requestId: 99,
            title: "write_file: /etc/hosts",
            kind: "edit",
            options: [("allow", "Allow once"), ("deny", "Deny")]
        )
        #expect(p.requestId == 99)
        #expect(p.title == "write_file: /etc/hosts")
        #expect(p.kind == "edit")
        try #require(p.options.count == 2)
        #expect(p.options[0].optionId == "allow")
    }
    #endif

    // MARK: - M0b default SSH transport factory path
    //
    // Moved here from M0bTransportTests because it asserts the
    // default-factory (nil) behavior — which any other test in a
    // parallel suite installing a custom factory would clobber.
    // Living in a .serialized suite + explicitly resetting the
    // factory makes the assertion race-free.

    @Test @MainActor func defaultFactoryProducesSSHTransportForRemoteContext() {
        let previous = ServerContext.sshTransportFactory
        defer { ServerContext.sshTransportFactory = previous }
        ServerContext.sshTransportFactory = nil

        let remoteCtx = ServerContext(
            id: UUID(),
            displayName: "r",
            kind: .ssh(SSHConfig(host: "h"))
        )
        let remote = remoteCtx.makeTransport()
        #expect(remote is SSHTransport)
        #expect(remote.isRemote == true)
        #expect(remote.contextID == remoteCtx.id)
    }

    // MARK: - M3 sshTransportFactory injection + HermesLogService remote tail
    //
    // Moved from M3TransportTests in v2.5. Both suites had `.serialized`
    // internally but ran in parallel with each other, clobbering the
    // `ServerContext.sshTransportFactory` static. Co-locating them in a
    // single `.serialized` suite fixes the race; logic is unchanged.

    @Test @MainActor func sshTransportFactoryOverridesDefault() {
        // Set up a mock factory that returns a `LocalTransport` regardless
        // of the ServerKind — easy way to prove the injection point
        // routes to our override.
        final class CountingBox: @unchecked Sendable {
            var count = 0
            func bump() { count += 1 }
        }
        let box = CountingBox()
        let previous = ServerContext.sshTransportFactory
        defer { ServerContext.sshTransportFactory = previous }

        ServerContext.sshTransportFactory = { id, _, _ in
            box.bump()
            return LocalTransport(contextID: id)
        }

        let ctx = ServerContext(
            id: UUID(),
            displayName: "test",
            kind: .ssh(SSHConfig(host: "h"))
        )
        let transport = ctx.makeTransport()
        #expect(transport is LocalTransport)
        #expect(box.count == 1)
    }

    @Test @MainActor func sshTransportFactoryNilFallsBackToSSHTransport() {
        let previous = ServerContext.sshTransportFactory
        defer { ServerContext.sshTransportFactory = previous }
        ServerContext.sshTransportFactory = nil

        let ctx = ServerContext(
            id: UUID(),
            displayName: "test",
            kind: .ssh(SSHConfig(host: "h"))
        )
        let transport = ctx.makeTransport()
        #expect(transport is SSHTransport)
    }

    @Test @MainActor func sshTransportFactoryIgnoredForLocalContext() {
        let previous = ServerContext.sshTransportFactory
        defer { ServerContext.sshTransportFactory = previous }
        // Even if set, the factory is ONLY consulted for `.ssh` kinds —
        // `.local` always gets a `LocalTransport` directly.
        ServerContext.sshTransportFactory = { _, _, _ in
            Issue.record("factory called for local context")
            return LocalTransport()
        }

        let transport = ServerContext.local.makeTransport()
        #expect(transport is LocalTransport)
    }

    /// Minimal `ServerTransport` test double: `isRemote == true`, all
    /// file I/O throws, `streamLines` returns a scripted sequence of
    /// lines. Exists to verify HermesLogService's remote-tail path
    /// pumps scripted output into the ring buffer without a real SSH
    /// subprocess.
    final class ScriptedTransport: ServerTransport, @unchecked Sendable {
        public let contextID: ServerID = UUID()
        public let isRemote: Bool = true
        private let lines: [String]
        /// The argv of the last `streamLines` call (the remote follow).
        private(set) var lastStreamArgs: [String]?

        init(lines: [String]) { self.lines = lines }

        func readFile(_ path: String) throws -> Data { throw TransportError.other(message: "N/A") }
        func unguardedWriteFile(_ path: String, data: Data) throws { throw TransportError.other(message: "N/A") }
        func fileExists(_ path: String) -> Bool { true }
        func stat(_ path: String) -> FileStat? { FileStat(size: 0, mtime: Date(), isDirectory: false) }
        func listDirectory(_ path: String) throws -> [String] { [] }
        func createDirectory(_ path: String) throws {}
        func removeFile(_ path: String) throws {}
        func runProcess(executable: String, args: [String], stdin: Data?, timeout: TimeInterval) throws -> ProcessResult {
            // For readLastLines' one-shot tail — return all scripted lines joined.
            let content = lines.joined(separator: "\n") + "\n"
            return ProcessResult(exitCode: 0, stdout: Data(content.utf8), stderr: Data())
        }
        #if !os(iOS)
        func makeProcess(executable: String, args: [String]) -> Process {
            // Required by protocol on non-iOS; not exercised in tests below.
            Process()
        }
        #endif
        func streamLines(executable: String, args: [String]) -> AsyncThrowingStream<String, Error> {
            lastStreamArgs = args
            return AsyncThrowingStream { continuation in
                Task {
                    for line in lines {
                        continuation.yield(line)
                    }
                    continuation.finish()
                }
            }
        }
        func streamScript(_ script: String, timeout: TimeInterval) async throws -> ProcessResult {
            ProcessResult(exitCode: 0, stdout: Data(), stderr: Data())
        }
        func watchPaths(_ paths: [String]) -> AsyncStream<WatchEvent> {
            AsyncStream { $0.finish() }
        }
    }

    @Test @MainActor func hermesLogServiceRemoteTailPumpsThroughStreamLines() async throws {
        let scripted = ScriptedTransport(lines: [
            "2026-04-22 12:00:00,001 INFO hermes.agent: starting",
            "2026-04-22 12:00:01,002 WARNING hermes.gateway: low disk",
            "2026-04-22 12:00:02,003 ERROR hermes.agent: boom",
        ])

        let previous = ServerContext.sshTransportFactory
        defer { ServerContext.sshTransportFactory = previous }
        ServerContext.sshTransportFactory = { _, _, _ in scripted }

        let ctx = ServerContext(
            id: UUID(),
            displayName: "t",
            kind: .ssh(SSHConfig(host: "h"))
        )
        let service = HermesLogService(context: ctx)
        await service.openLog(path: "/fake/agent.log")
        defer { Task { await service.closeLog() } }

        // Poll the pump rather than napping a fixed 50 ms: drain until the
        // three scripted lines have arrived, or a bounded deadline expires.
        var entries: [LogEntry] = []
        let deadline = Date().addingTimeInterval(5)
        while entries.count < 3, Date() < deadline {
            entries += await service.readNewLines()
            if entries.count < 3 { try await Task.sleep(nanoseconds: 5_000_000) }
        }
        try #require(entries.count == 3)
        #expect(entries[0].level == .info)
        #expect(entries[1].level == .warning)
        #expect(entries[2].level == .error)
        #expect(entries[2].message == "boom")
    }

    /// S14-F6: the follow must start at the end of the file. It used to be
    /// `tail -n 200 -F`, whose first 200 lines repeated the window
    /// `readLastLines` had just shown.
    @Test @MainActor func hermesLogServiceRemoteFollowStartsAtTheEnd() async throws {
        let scripted = ScriptedTransport(lines: [])
        let previous = ServerContext.sshTransportFactory
        defer { ServerContext.sshTransportFactory = previous }
        ServerContext.sshTransportFactory = { _, _, _ in scripted }

        let ctx = ServerContext(id: UUID(), displayName: "t", kind: .ssh(SSHConfig(host: "h")))
        let service = HermesLogService(context: ctx)
        await service.openLog(path: "/fake/agent.log")
        defer { Task { await service.closeLog() } }
        #expect(scripted.lastStreamArgs == ["-n", "0", "-F", "/fake/agent.log"])
    }

    @Test @MainActor func hermesLogServiceReadLastLinesUsesOneShotTail() async throws {
        let scripted = ScriptedTransport(lines: ["x", "y", "z"])
        let previous = ServerContext.sshTransportFactory
        defer { ServerContext.sshTransportFactory = previous }
        ServerContext.sshTransportFactory = { _, _, _ in scripted }

        let ctx = ServerContext(
            id: UUID(),
            displayName: "t",
            kind: .ssh(SSHConfig(host: "h"))
        )
        let service = HermesLogService(context: ctx)
        // Doesn't need openLog first for the one-shot, but currentPath
        // has to be set — openLog does both.
        await service.openLog(path: "/fake/agent.log")
        defer { Task { await service.closeLog() } }

        let entries = await service.readLastLines(count: 100)
        try #require(entries.count == 3)
        #expect(entries[0].message == "x")
        #expect(entries[2].message == "z")
    }

    // MARK: - M6 Cron editing (write paths)
    //
    // Live in this suite (rather than M6ConfigCronTests) because they
    // install the `ServerContext.sshTransportFactory` static — same
    // pattern as the Memory/Cron/Skills read-path tests above. Mixing
    // factory-users across multiple `.serialized` suites races on
    // the static, so M6's factory-touching tests merge here.

    @Test @MainActor func cronUpsertCreatesFileFromScratch() async throws {
        try await withLocalTransportFactory { [self] in
            let (ctx, _) = try makeFakeHermes()
            let vm = IOSCronViewModel(context: ctx)
            await vm.load()
            #expect(vm.jobs.isEmpty)

            let job = HermesCronJob(
                id: "job_abc",
                name: "Morning brief",
                prompt: "summarize my calendar",
                skills: ["calendar"],
                model: nil,
                schedule: CronSchedule(kind: "cron", display: "9am", expression: "0 9 * * *"),
                enabled: true,
                state: "scheduled"
            )
            let ok = await vm.upsert(job)
            #expect(ok)
            try #require(vm.jobs.count == 1)
            #expect(vm.jobs[0].name == "Morning brief")

            let vm2 = IOSCronViewModel(context: ctx)
            await vm2.load()
            try #require(vm2.jobs.count == 1)
            #expect(vm2.jobs[0].id == "job_abc")
            #expect(vm2.jobs[0].prompt == "summarize my calendar")
            #expect(vm2.jobs[0].skills == ["calendar"])
        }
    }

    @Test @MainActor func cronToggleEnabledPersists() async throws {
        try await withLocalTransportFactory { [self] in
            let (ctx, _) = try makeFakeHermes()
            let vm = IOSCronViewModel(context: ctx)
            await vm.upsert(HermesCronJob(
                id: "j1", name: "A", prompt: "p",
                schedule: CronSchedule(kind: "cron"),
                enabled: true, state: "scheduled"
            ))
            #expect(vm.jobs[0].enabled)
            let ok = await vm.toggleEnabled(id: "j1")
            #expect(ok)
            #expect(vm.jobs[0].enabled == false)

            let vm2 = IOSCronViewModel(context: ctx)
            await vm2.load()
            #expect(vm2.jobs[0].enabled == false)
        }
    }

    @Test @MainActor func cronDeleteRemovesJob() async throws {
        try await withLocalTransportFactory { [self] in
            let (ctx, _) = try makeFakeHermes()
            let vm = IOSCronViewModel(context: ctx)
            await vm.upsert(HermesCronJob(id: "a", name: "A", prompt: "p", schedule: CronSchedule(kind: "cron"), enabled: true, state: "scheduled"))
            await vm.upsert(HermesCronJob(id: "b", name: "B", prompt: "q", schedule: CronSchedule(kind: "cron"), enabled: true, state: "scheduled"))
            #expect(vm.jobs.count == 2)

            let ok = await vm.delete(id: "a")
            #expect(ok)
            try #require(vm.jobs.count == 1)
            #expect(vm.jobs[0].id == "b")

            let vm2 = IOSCronViewModel(context: ctx)
            await vm2.load()
            try #require(vm2.jobs.count == 1)
            #expect(vm2.jobs[0].id == "b")
        }
    }

    @Test @MainActor func cronUpsertReplacesMatchingId() async throws {
        try await withLocalTransportFactory { [self] in
            let (ctx, _) = try makeFakeHermes()
            let vm = IOSCronViewModel(context: ctx)
            await vm.upsert(HermesCronJob(
                id: "j1", name: "Original", prompt: "p1",
                schedule: CronSchedule(kind: "cron"),
                enabled: true, state: "scheduled"
            ))
            await vm.upsert(HermesCronJob(
                id: "j1", name: "Renamed", prompt: "p2",
                schedule: CronSchedule(kind: "interval"),
                enabled: false, state: "scheduled"
            ))
            try #require(vm.jobs.count == 1)
            #expect(vm.jobs[0].name == "Renamed")
            #expect(vm.jobs[0].prompt == "p2")
            #expect(vm.jobs[0].enabled == false)
        }
    }

    @Test @MainActor func cronPreservesRuntimeFieldsAcrossReloads() async throws {
        try await withLocalTransportFactory { [self] in
            let (ctx, _) = try makeFakeHermes()
            let vm = IOSCronViewModel(context: ctx)
            await vm.upsert(HermesCronJob(
                id: "j1", name: "Kept", prompt: "p",
                skills: nil, model: "gpt-4",
                schedule: CronSchedule(kind: "cron", display: "midnight"),
                enabled: true,
                state: "completed",
                deliver: "discord:general",
                nextRunAt: "2026-04-25T00:00:00Z",
                lastRunAt: "2026-04-24T00:00:00Z",
                deliveryFailures: 3,
                lastDeliveryError: "rate limited",
                timeoutType: "soft",
                timeoutSeconds: 600,
                silent: false
            ))

            let vm2 = IOSCronViewModel(context: ctx)
            await vm2.load()
            let j = vm2.jobs[0]
            #expect(j.nextRunAt == "2026-04-25T00:00:00Z")
            #expect(j.lastRunAt == "2026-04-24T00:00:00Z")
            #expect(j.deliveryFailures == 3)
            #expect(j.lastDeliveryError == "rate limited")
            #expect(j.timeoutSeconds == 600)
            #expect(j.state == "completed")
        }
    }

    // MARK: - Cron resume semantics (Hermes `resume_job` parity)

    /// Read the raw persisted jobs.json so we can assert on key PRESENCE,
    /// not just decoded values (`next_run_at: nil` decodes the same whether
    /// the key is absent or explicitly null — but only ABSENT triggers
    /// Hermes's recompute-on-load recovery).
    @MainActor
    private func rawJob(_ home: URL, id: String) throws -> [String: Any] {
        let data = try Data(contentsOf: home.appendingPathComponent("cron/jobs.json"))
        let file = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let jobs = try #require(file["jobs"] as? [[String: Any]])
        return try #require(jobs.first { $0["id"] as? String == id })
    }

    /// When the `hermes cron resume` CLI is unreachable (here: a
    /// nonexistent binary hint), the JSON fallback must NOT leave a stale
    /// past `next_run_at` behind. Hermes's scheduler would read it as
    /// "overdue", fire a catch-up run on the very next tick, and that fire
    /// flows through `mark_job_run` — consuming one of the job's
    /// `repeat.times` (`mark_job_run` at `cron/jobs.py:2239` calls
    /// `_advance_after_run` at `:2266`, which bumps `repeat.completed` at
    /// `:2203-2217` @ `v2026.9.7`). Clearing the key hands the recompute to
    /// Hermes: `_evaluate_due_job:2925` falls through to
    /// `_recover_missing_next_run` (`:2690-2705`), which writes exactly the
    /// "next future run from now" `resume_job` would have written.
    @Test @MainActor func cronResumeFallbackClearsStaleNextRunAt() async throws {
        try await withLocalTransportFactory { [self] in
            let (ctx, home) = try makeFakeHermes()
            let vm = IOSCronViewModel(context: ctx)
            await vm.upsert(HermesCronJob(
                id: "j1", name: "Recurring", prompt: "p",
                schedule: CronSchedule(kind: "cron", expression: "0 9 * * *"),
                enabled: false, state: "paused",
                nextRunAt: "2020-01-01T09:00:00Z",
                extra: ["paused_at": .string("2020-01-01T08:00:00Z")]
            ))

            #expect(await vm.toggleEnabled(id: "j1"))
            #expect(vm.lastToggleRoute == .jsonFallback)
            #expect(vm.lastError == nil)

            let raw = try rawJob(home, id: "j1")
            #expect(raw["enabled"] as? Bool == true)
            #expect(raw["state"] as? String == "scheduled")
            // The key must be ABSENT, not null-valued.
            #expect(raw["next_run_at"] == nil)
            #expect(raw["paused_at"] == nil)
            // enabled=true with a pause marker is the contradiction Hermes
            // self-heals by force-disabling (cron/jobs.py:3161-3183).
            #expect(vm.jobs[0].effectiveState == "scheduled")
        }
    }

    /// Pausing is the other direction and must keep `next_run_at` — Hermes's
    /// `pause_job` doesn't touch it, and resume recomputes it anyway.
    @Test @MainActor func cronPauseKeepsNextRunAtAndStampsTheMarker() async throws {
        try await withLocalTransportFactory { [self] in
            let (ctx, home) = try makeFakeHermes()
            let vm = IOSCronViewModel(context: ctx)
            await vm.upsert(HermesCronJob(
                id: "j1", name: "Recurring", prompt: "p",
                schedule: CronSchedule(kind: "cron", expression: "0 9 * * *"),
                enabled: true, state: "scheduled",
                nextRunAt: "2030-01-01T09:00:00Z"
            ))

            #expect(await vm.toggleEnabled(id: "j1"))
            #expect(vm.lastToggleRoute == .jsonFallback)
            let raw = try rawJob(home, id: "j1")
            #expect(raw["enabled"] as? Bool == false)
            #expect(raw["state"] as? String == "paused")
            #expect(raw["next_run_at"] as? String == "2030-01-01T09:00:00Z")
            #expect(raw["paused_at"] as? String != nil)
            #expect(vm.jobs[0].effectiveState == "paused")
        }
    }

    /// `resume_job` RAISES for a one-shot whose deadline has passed beyond
    /// the grace window (cron/jobs.py:2217-2222) — the record it would
    /// write can never fire. Scarf must refuse rather than persist a state
    /// Hermes's own CLI declines to produce.
    @Test @MainActor func cronRefusesResumingAPastDeadlineOneShot() async throws {
        try await withLocalTransportFactory { [self] in
            let (ctx, home) = try makeFakeHermes()
            let vm = IOSCronViewModel(context: ctx)
            // P38: the past-deadline / terminal refusals are now DOORS in the
            // shared `CronRecoveryOffer`, each behind its Hermes floor —
            // `resume_job`'s past-one-shot raise is v0.18.1+
            // (`cron/jobs.py:1991-1996`, absent at v2026.7.1) and the
            // terminal-activation refusal is v0.20.6+. These fixtures predate
            // the flags; a defaulted VM correctly refuses nothing and lets the
            // CLI decide (charter C1).
            vm.isV0181OrLater = true
            vm.isV0206OrLater = true
            await vm.upsert(HermesCronJob(
                id: "j1", name: "One shot", prompt: "p",
                schedule: CronSchedule(kind: "once", runAt: "2020-01-01T09:00:00Z"),
                enabled: false, state: "paused"
            ))

            #expect(await vm.toggleEnabled(id: "j1") == false)
            #expect(vm.lastToggleRoute == .refused)
            #expect(vm.lastError?.contains("One shot") == true)
            // Nothing was written: the job is still paused on disk.
            #expect(try rawJob(home, id: "j1")["enabled"] as? Bool == false)
            #expect(vm.jobs[0].enabled == false)
        }
    }

    /// A spent one-shot is refused even with a future `run_at` — but (P18)
    /// because its record is TERMINAL, not because `last_run_at` is set.
    /// `_advance_after_run` retires every `kind == "once"` with no next run
    /// via `_complete_job_record`, and `update_job`'s
    /// `_reject_terminal_activation` is what then refuses the re-activation.
    /// `resume_job` itself passes no `last_run_at` to `compute_next_run`
    /// (`cron/jobs.py:1991`), so that timestamp alone decides nothing — see
    /// `HermesP18RemediationTests.aReArmedOneShotWithAFutureDeadlineResumes`.
    @Test @MainActor func cronRefusesResumingATerminalOneShot() async throws {
        try await withLocalTransportFactory { [self] in
            let (ctx, _) = try makeFakeHermes()
            let vm = IOSCronViewModel(context: ctx)
            vm.isV0181OrLater = true
            vm.isV0206OrLater = true
            await vm.upsert(HermesCronJob(
                id: "j1", name: "Done", prompt: "p",
                schedule: CronSchedule(kind: "once", runAt: "2030-01-01T09:00:00Z"),
                enabled: false, state: "completed",
                lastRunAt: "2026-01-01T09:00:00Z"
            ))
            #expect(await vm.toggleEnabled(id: "j1") == false)
            #expect(vm.lastToggleRoute == .refused)
            // P38: a terminal ONE-SHOT is re-armable, so iOS now says what
            // the Mac says — `rearm_oneshot` accepts it — instead of the old
            // "duplicate it" dead end that `oneShotIsUnresumable` produced by
            // running ahead of the shared offer.
            #expect(vm.lastError?.contains("Resume & Run Now") == true)
        }
    }

    /// Inside the 120-second grace window the one-shot is still eligible,
    /// so the resume goes through.
    @Test @MainActor func cronResumesAOneShotInsideTheGraceWindow() async throws {
        try await withLocalTransportFactory { [self] in
            let (ctx, _) = try makeFakeHermes()
            let vm = IOSCronViewModel(context: ctx)
            vm.isV0181OrLater = true
            vm.isV0206OrLater = true
            let now = Date(timeIntervalSince1970: 1_800_000_000)
            let iso = ISO8601DateFormatter()
            iso.formatOptions = [.withInternetDateTime]
            await vm.upsert(HermesCronJob(
                id: "j1", name: "Just late", prompt: "p",
                schedule: CronSchedule(
                    kind: "once",
                    runAt: iso.string(from: now.addingTimeInterval(-30))
                ),
                enabled: false, state: "paused"
            ))
            #expect(await vm.setEnabled(id: "j1", enabled: true, now: now))
            #expect(vm.lastToggleRoute == .jsonFallback)
            #expect(vm.jobs[0].enabled)

            // …and just outside it, the same job is refused.
            let vm2 = IOSCronViewModel(context: ctx)
            vm2.isV0181OrLater = true
            vm2.isV0206OrLater = true
            await vm2.load()
            #expect(await vm2.setEnabled(
                id: "j1", enabled: false, now: now
            ))
            #expect(await vm2.setEnabled(
                id: "j1", enabled: true, now: now.addingTimeInterval(200)
            ) == false)
            #expect(vm2.lastToggleRoute == .refused)
        }
    }

    /// Pausing a past-deadline one-shot is always allowed — only the
    /// resume direction has the precondition.
    @Test @MainActor func cronPausingAPastDeadlineOneShotIsAllowed() async throws {
        try await withLocalTransportFactory { [self] in
            let (ctx, _) = try makeFakeHermes()
            let vm = IOSCronViewModel(context: ctx)
            await vm.upsert(HermesCronJob(
                id: "j1", name: "One shot", prompt: "p",
                schedule: CronSchedule(kind: "once", runAt: "2020-01-01T09:00:00Z"),
                enabled: true, state: "scheduled"
            ))
            #expect(await vm.toggleEnabled(id: "j1"))
            #expect(vm.jobs[0].enabled == false)
        }
    }

    /// The CLI-outcome classifier decides fallback vs. refusal. A shell
    /// that can't find `hermes` is "unavailable" (fall back); anything
    /// Hermes itself printed is a refusal we must surface, never paper
    /// over with a JSON write.
    @Test @MainActor func cronCLIOutcomeClassification() {
        #expect(IOSCronViewModel.looksLikeMissingBinary("bash: hermes: command not found"))
        #expect(IOSCronViewModel.looksLikeMissingBinary("sh: 1: hermes: not found"))
        #expect(IOSCronViewModel.looksLikeMissingBinary(
            "/bin/sh: /nope/hermes: No such file or directory"))
        #expect(IOSCronViewModel.looksLikeMissingBinary(
            "ValueError: Cannot resume: one-shot time 2020-01-01T09:00:00 is in the past") == false)
        // Hermes's own wording is what the user sees.
        #expect(IOSCronViewModel.refusalMessage(
            verb: "resume",
            output: "Traceback…\nValueError: Cannot resume: one-shot time is in the past\n",
            exitCode: 1
        ) == "ValueError: Cannot resume: one-shot time is in the past")
        // …with a generic fallback when it printed nothing.
        #expect(IOSCronViewModel.refusalMessage(verb: "pause", output: "  \n", exitCode: 2)
            == "hermes cron pause failed (exit 2).")
    }

    // MARK: - M6 Settings

    @Test @MainActor func settingsLoadsFromConfigYAML() async throws {
        try await withLocalTransportFactory { [self] in
            let (ctx, home) = try makeFakeHermes()
            let yaml = """
            model:
              default: gpt-4o
              provider: openai
            display:
              skin: solarized
              compact: true
            """
            try yaml.write(
                to: home.appendingPathComponent("config.yaml"),
                atomically: true,
                encoding: .utf8
            )
            let vm = IOSSettingsViewModel(context: ctx)
            await vm.load()
            #expect(vm.isLoading == false)
            #expect(vm.config.model == "gpt-4o")
            #expect(vm.config.provider == "openai")
            #expect(vm.config.display.skin == "solarized")
            #expect(vm.config.display.compact == true)
            #expect(vm.rawYAML.contains("gpt-4o"))
            #expect(vm.lastError == nil)
        }
    }

    @Test @MainActor func settingsSurfacesMissingFile() async throws {
        try await withLocalTransportFactory { [self] in
            let (ctx, _) = try makeFakeHermes()
            let vm = IOSSettingsViewModel(context: ctx)
            await vm.load()
            #expect(vm.isLoading == false)
            #expect(vm.lastError != nil)
            #expect(vm.config.model == "unknown")
        }
    }

    // MARK: - P38: iOS's resume gate is the shared offer, nothing ahead of it

    /// The P38 HIGH on this surface: `setEnabled` used to consult
    /// `oneShotIsUnresumable` BEFORE the offer, and that predicate is true
    /// for every terminal one-shot — so the offer's `canRearm` branch was
    /// dead code and iOS said "duplicate it" where the Mac said
    /// "Resume & Run Now" for the same job on the same host.
    // MARK: - P42 · decision 6 — iOS has the re-arm door, not a pointer

    /// `cron resume <id> --run-now` on a terminal ONE-SHOT: the door
    /// `rearm_oneshot` opens (`cron/jobs.py:2036-2075` @ `v2026.9.7`), gated
    /// by the SHARED offer's `canRearm` so iOS cannot grow its own rule.
    /// The CLI is unreachable in this harness (`hermesBinaryHint` points at a
    /// path that cannot exist), and that is the POINT of the assertion: a
    /// re-arm rewrites a terminal record's schedule, claims and repeat
    /// counter, so an unreachable CLI must be a refusal and never the JSON
    /// fallback `setEnabled` uses.
    @Test @MainActor func p42IOSRearmsAOneShotThroughTheSharedOffer() async throws {
        try await withLocalTransportFactory { [self] in
            let (ctx, _) = try makeFakeHermes()
            let vm = IOSCronViewModel(context: ctx)
            vm.isV0206OrLater = true
            vm.isV021OrLater = true
            vm.isV0181OrLater = true
            await vm.upsert(HermesCronJob(
                id: "j1", name: "Once", prompt: "p",
                schedule: CronSchedule(kind: "once", runAt: "2020-01-01T09:00:00+00:00"),
                enabled: false, state: "completed"
            ))
            // The offer opens the door...
            #expect(vm.recoveryOffer(for: try #require(vm.jobs.first)).canRearm)
            // ...so the refusal below is the TRANSPORT's, not the gate's.
            #expect(await vm.resumeAndRunNow(id: "j1") == false)
            #expect(vm.lastToggleRoute == .refused)
            let message = try #require(vm.lastError)
            #expect(message.contains("re-arm"), Comment(rawValue: message))
            // And the record was NOT rewritten behind Hermes's back.
            let after = try #require(vm.jobs.first)
            #expect(after.effectiveState == "completed")
            #expect(!after.enabled)
        }
    }

    /// The gate: a terminal RECURRING job. `rearm_oneshot` raises
    /// `_REARM_RECURRING_ERROR` for anything but `once`
    /// (`cron/jobs.py:2040-2042`, `:2065-2066` @ `v2026.9.7`), so the offer
    /// never opens `canRearm` and the verb must not be sent at all.
    @Test @MainActor func p42IOSRefusesARearmTheSharedOfferDoesNotOpen() async throws {
        try await withLocalTransportFactory { [self] in
            let (ctx, _) = try makeFakeHermes()
            let vm = IOSCronViewModel(context: ctx)
            vm.isV0206OrLater = true
            vm.isV021OrLater = true
            vm.isV0181OrLater = true
            await vm.upsert(HermesCronJob(
                id: "j1", name: "Nightly", prompt: "p",
                schedule: CronSchedule(kind: "cron", expression: "0 9 * * *"),
                enabled: false, state: "completed"
            ))
            #expect(await vm.resumeAndRunNow(id: "j1") == false)
            #expect(vm.lastToggleRoute == .refused)
            let message = try #require(vm.lastError)
            #expect(!message.contains("Resume & Run Now"), Comment(rawValue: message))
            #expect(message.lowercased().contains("duplicate"), Comment(rawValue: message))
        }
    }

    /// C1: on a host below `hasCronResumeRunNow` (v0.20.6) `--run-now` does
    /// not exist, `offer.canRearm` is false for every job, and iOS must never
    /// put the flag on a command line that host's argparse would reject.
    @Test @MainActor func p42IOSSendsNoRunNowBelowTheReArmFloor() async throws {
        try await withLocalTransportFactory { [self] in
            let (ctx, _) = try makeFakeHermes()
            let vm = IOSCronViewModel(context: ctx)
            vm.isV0206OrLater = false
            await vm.upsert(HermesCronJob(
                id: "j1", name: "Once", prompt: "p",
                schedule: CronSchedule(kind: "once", runAt: "2020-01-01T09:00:00+00:00"),
                enabled: false, state: "completed"
            ))
            #expect(!vm.recoveryOffer(for: try #require(vm.jobs.first)).canRearm)
            #expect(await vm.resumeAndRunNow(id: "j1") == false)
        }
    }

    @Test @MainActor func p38TerminalOneShotGetsTheRearmWordingOnIOS() async throws {
        try await withLocalTransportFactory { [self] in
            let (ctx, _) = try makeFakeHermes()
            let vm = IOSCronViewModel(context: ctx)
            vm.isV0206OrLater = true
            vm.isV021OrLater = true
            vm.isV0181OrLater = true
            await vm.upsert(HermesCronJob(
                id: "j1", name: "Once", prompt: "p",
                schedule: CronSchedule(kind: "once", runAt: "2020-01-01T09:00:00+00:00"),
                enabled: false, state: "completed"
            ))

            #expect(await vm.setEnabled(id: "j1", enabled: true) == false)
            #expect(vm.lastToggleRoute == .refused)
            let message = try #require(vm.lastError)
            #expect(message.contains("Resume & Run Now"), Comment(rawValue: message))
            #expect(!message.contains("Duplicate it"), Comment(rawValue: message))
        }
    }

    /// The other half of the same door: a one-shot that is merely PAST its
    /// deadline (not terminal) is re-armable too, so iOS must point at
    /// `--run-now` rather than telling the user to duplicate it.
    @Test @MainActor func p38PastDeadlineOneShotPointsAtRearmOnIOS() async throws {
        try await withLocalTransportFactory { [self] in
            let (ctx, _) = try makeFakeHermes()
            let vm = IOSCronViewModel(context: ctx)
            vm.isV0206OrLater = true
            vm.isV0181OrLater = true
            await vm.upsert(HermesCronJob(
                id: "j1", name: "Once", prompt: "p",
                schedule: CronSchedule(kind: "once", runAt: "2020-01-01T09:00:00+00:00"),
                enabled: false, state: "paused"
            ))

            #expect(await vm.setEnabled(id: "j1", enabled: true) == false)
            #expect(vm.lastToggleRoute == .refused)
            let message = try #require(vm.lastError)
            #expect(message.contains("is in the past"), Comment(rawValue: message))
            #expect(message.contains("Resume & Run Now"), Comment(rawValue: message))
        }
    }

    /// C1: below v0.18.1 `resume_job` carries no past-one-shot raise, so the
    /// same job must round-trip instead of being pre-refused.
    @Test @MainActor func p38PastDeadlineOneShotIsNotPreRefusedBelowTheFloor() async throws {
        try await withLocalTransportFactory { [self] in
            let (ctx, _) = try makeFakeHermes()
            let vm = IOSCronViewModel(context: ctx)
            vm.isV0206OrLater = true
            vm.isV0181OrLater = false
            await vm.upsert(HermesCronJob(
                id: "j1", name: "Once", prompt: "p",
                schedule: CronSchedule(kind: "once", runAt: "2020-01-01T09:00:00+00:00"),
                enabled: false, state: "paused"
            ))

            #expect(await vm.setEnabled(id: "j1", enabled: true))
            #expect(vm.lastToggleRoute == .jsonFallback)
            #expect(vm.lastError == nil)
        }
    }

    /// `refusesResume`, not `!canResume`: an already-enabled healthy job gets
    /// `CronRecoveryOffer.none`, which has no resume door either — reading
    /// that as a refusal would break `setEnabled`'s documented idempotence.
    @Test @MainActor func p38EnablingAnAlreadyEnabledJobStillRoundTrips() async throws {
        try await withLocalTransportFactory { [self] in
            let (ctx, _) = try makeFakeHermes()
            let vm = IOSCronViewModel(context: ctx)
            vm.isV0206OrLater = true
            vm.isV021OrLater = true
            vm.isV0181OrLater = true
            await vm.upsert(HermesCronJob(
                id: "j1", name: "Recurring", prompt: "p",
                schedule: CronSchedule(kind: "cron", expression: "0 9 * * *"),
                enabled: true, state: "scheduled",
                nextRunAt: "2030-01-01T09:00:00Z"
            ))

            #expect(await vm.setEnabled(id: "j1", enabled: true))
            #expect(vm.lastToggleRoute == .jsonFallback)
            #expect(vm.lastError == nil)
        }
    }

    // MARK: - B03: Project Doctor on a `~`-rooted SSH host

    /// A "remote" whose `~` is a temp dir, the way the remote shell expands
    /// it: file paths and process arguments starting `~/` are mapped in (the
    /// real `SSHTransport` rewrites a `~/` argument to `"$HOME/…"`).
    final class TildeHomeTransport: ServerTransport, @unchecked Sendable {
        let inner: LocalTransport
        let home: String
        init(id: ServerID, home: String) {
            self.inner = LocalTransport(contextID: id)
            self.home = home
        }
        func map(_ p: String) -> String {
            if p == "~" { return home }
            return p.hasPrefix("~/") ? home + p.dropFirst(1) : p
        }
        var contextID: ServerID { inner.contextID }
        var isRemote: Bool { true }
        func readFile(_ path: String) throws -> Data { try inner.readFile(map(path)) }
        func unguardedWriteFile(_ path: String, data: Data) throws {
            try inner.unguardedWriteFile(map(path), data: data)
        }
        func fileExists(_ path: String) -> Bool { inner.fileExists(map(path)) }
        func stat(_ path: String) -> FileStat? { inner.stat(map(path)) }
        func statAll(_ paths: [String]) -> [String: FileStat]? { nil }
        func listDirectory(_ path: String) throws -> [String] { try inner.listDirectory(map(path)) }
        func createDirectory(_ path: String) throws { try inner.createDirectory(map(path)) }
        func removeFile(_ path: String) throws { try inner.removeFile(map(path)) }
        func runProcess(
            executable: String, args: [String], stdin: Data?, timeout: TimeInterval
        ) throws -> ProcessResult {
            try inner.runProcess(executable: executable, args: args.map(map), stdin: stdin, timeout: timeout)
        }
        func makeProcess(executable: String, args: [String]) -> Process { Process() }
        func makeProcess(executable: String, args: [String], cwd: String?) -> Process { Process() }
        func watchPaths(_ paths: [String]) -> AsyncStream<WatchEvent> { AsyncStream { $0.finish() } }
        func streamScript(_ script: String, timeout: TimeInterval) async throws -> ProcessResult {
            try await inner.streamScript(script, timeout: timeout)
        }
        func streamLines(executable: String, args: [String]) -> AsyncThrowingStream<String, Error> {
            AsyncThrowingStream { $0.finish() }
        }
    }

    /// S12 follow-up: with the default remote home (`~/.hermes`) the doctor's
    /// orphan exclusion compared absolute, Hermes-resolved cron workdirs with
    /// the literal `~/.hermes` and never matched, so a profile folder that
    /// carried `.scarf/` files was offered as an orphan project. A listed
    /// `~`-rooted project (an older remote template install) must also be
    /// recognised in the resolved spelling Hermes stores as its `workdir`.
    @Test @MainActor func doctorResolvesTheTildeHomeAndTildeRowsOnARemote() async throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("scarf-b03-remote-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let home = tmp.path
        let ctx = ServerContext(
            id: UUID(), displayName: "droplet",
            kind: .ssh(SSHConfig(host: "fake.invalid", hermesBinaryHint: "/nonexistent/scarf-test-hermes"))
        )
        #expect(ctx.paths.home == "~/.hermes")
        let fm = FileManager.default
        func write(_ text: String, _ rel: String) throws {
            let url = tmp.appendingPathComponent(rel)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        func resolved(_ rel: String) -> String {
            guard let c = realpath(home + "/" + rel, nil) else { return home + "/" + rel }
            defer { free(c) }
            return String(cString: c)
        }
        let id = UUID()
        try write(#"{"id":"x","version":"1.0.0"}"#, ".hermes/profiles/p1/.scarf/manifest.json")
        try write(#"{"id":"y","version":"1.0.0"}"#, "projects/listed/.scarf/manifest.json")
        try write("""
        { "projects": [ { "name": "Listed", "path": "~/projects/listed", "uuid": "\(id.uuidString)" } ] }
        """, ".hermes/scarf/projects.json")
        try write("""
        { "jobs": [
          { "id": "j1", "name": "profile", "prompt": "p",
            "schedule": {"kind": "cron", "expr": "0 3 * * *"},
            "enabled": true, "state": "idle", "workdir": "\(resolved(".hermes/profiles/p1"))" },
          { "id": "j2", "name": "[proj:\(id.uuidString)] nightly", "prompt": "p",
            "schedule": {"kind": "cron", "expr": "0 3 * * *"},
            "enabled": true, "state": "idle", "workdir": "\(resolved("projects/listed"))" }
        ] }
        """, ".hermes/cron/jobs.json")

        let previous = ServerContext.sshTransportFactory
        defer { ServerContext.sshTransportFactory = previous }
        ServerContext.sshTransportFactory = { id, _, _ in TildeHomeTransport(id: id, home: home) }

        let report = await Task.detached { ProjectDoctorService(context: ctx).diagnose() }.value
        #expect(report.projectCount == 1)
        #expect(report.findings.filter { $0.kind == .orphanProjectDir }.isEmpty,
                "\(report.findings.map(\.title))")
        #expect(report.findings.filter { $0.kind == .pathReuseSuspicion }.isEmpty)
    }
}
