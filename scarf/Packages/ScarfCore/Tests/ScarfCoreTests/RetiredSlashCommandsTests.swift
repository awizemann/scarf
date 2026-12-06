import Testing
import Foundation
@testable import ScarfCore

/// v0.23.6 retired slash-command names (`RETIRED_COMMANDS`,
/// hermes_cli/commands.py:382-410 @ v0.23.6). Over gateway-backed ACP a
/// retired name reaches the model as prompt text, so Scarf intercepts it and
/// shows Hermes's own rename line instead — on v0.23.6+ only.
@Suite struct RetiredSlashCommandsTests {

    static let v0235 = HermesCapabilitiesV0234Tests.caps("0.23.5")
    static let v0236 = HermesCapabilitiesV0234Tests.caps("0.23.6")

    static let hermesCommandsPy = NSHomeDirectory() + "/.hermes/hermes-agent-v0.23.6-audit/hermes_cli/commands.py"
    static let hermesRefAvailable = FileManager.default.fileExists(atPath: hermesCommandsPy)

    /// The `RETIRED_COMMANDS` literal, read line by line from the tagged source.
    static func hermesRetiredCommands() throws -> [String: String] {
        let source = try String(contentsOfFile: hermesCommandsPy, encoding: .utf8)
        let start = try #require(source.range(of: "RETIRED_COMMANDS: dict[str, str] = {\n"))
        let body = source[start.upperBound...]
        let end = try #require(body.range(of: "\n}"))
        var table: [String: String] = [:]
        for line in body[..<end.lowerBound].split(separator: "\n") {
            let quoted = line.split(separator: "\"", omittingEmptySubsequences: false)
            guard quoted.count >= 5 else { continue }
            table[String(quoted[1])] = String(quoted[3])
        }
        return table
    }

    @Test(.enabled(if: hermesRefAvailable, "needs ~/.hermes/hermes-agent-v0.23.6-audit"))
    func tableMatchesHermesV0236() throws {
        #expect(RichChatViewModel.retiredSlashCommands == (try Self.hermesRetiredCommands()))
    }

    @Test func tableHasTheV0236Pairs() {
        let table = RichChatViewModel.retiredSlashCommands
        #expect(table.count == 27)
        #expect(table["subgoal"] == "goal add")
        #expect(table["sessions"] == "resume")
        #expect(table["reload-skills"] == "reload skills")
        #expect(table["reload-mcp"] == "reload mcp")
        #expect(table["codex-runtime"] == "model --runtime")
        #expect(table["hb"] == "loop … --later --forever")
    }

    @Test(arguments: [
        ("subgoal", "`/subgoal` is now `/goal add`."),
        ("/sessions", "`/sessions` is now `/resume`."),
        ("reload_skills", "`/reload-skills` is now `/reload skills`."),
        ("Reload-MCP", "`/reload-mcp` is now `/reload mcp`."),
        ("Codex_Runtime", "`/codex-runtime` is now `/model --runtime`."),
    ])
    func noticeMatchesHermesFormat(typed: String, notice: String) {
        #expect(RichChatViewModel.retiredSlashNotice(name: typed, capabilities: Self.v0236) == notice)
    }

    @Test func noNoticeBelowV0236() {
        for name in RichChatViewModel.retiredSlashCommands.keys {
            #expect(RichChatViewModel.retiredSlashNotice(name: name, capabilities: Self.v0235) == nil, "\(name)")
            #expect(RichChatViewModel.retiredSlashNotice(name: name, capabilities: .empty) == nil, "\(name)")
        }
    }

    @Test(arguments: ["goal", "title", "model", "sub/goal", ""])
    func nonRetiredNamesHaveNoNotice(name: String) {
        #expect(RichChatViewModel.retiredSlashNotice(name: name, capabilities: Self.v0236) == nil)
    }

    @Test func subgoalIsInterceptedOnlyFromV0236() throws {
        let intercept = RichChatViewModel.clientSideSlashCommand(for: "/subgoal ship it", capabilities: Self.v0236)
        #expect(intercept == .cliOnly(name: "subgoal"))
        #expect(RichChatViewModel.cliOnlySlashNotice(name: "subgoal") == "`/subgoal` is now `/goal add`.")
        #expect(RichChatViewModel.clientSideSlashCommand(for: "/Reload_Skills", capabilities: Self.v0236)
                == .cliOnly(name: "reload-skills"))
        #expect(RichChatViewModel.clientSideSlashCommand(for: "/subgoal ship it", capabilities: Self.v0235) == nil)
        #expect(RichChatViewModel.clientSideSlashCommand(for: "/subgoal ship it") == nil)
    }

    /// `/retry`/`/undo` follow the gateway-rewind gate and `/goal` is never
    /// intercepted — on both sides of the v0.23.6 floor.
    @Test func existingNamesUnchanged() {
        for caps in [Self.v0235, Self.v0236] {
            #expect(RichChatViewModel.clientSideSlashCommand(for: "/goal x", capabilities: caps) == nil)
            for name in ["retry", "undo"] {
                #expect(RichChatViewModel.clientSideSlashCommand(for: "/\(name)", capabilities: caps) == nil,
                        "gateway rewind serves /\(name) at \(caps.versionLine)")
                #expect(RichChatViewModel.clientSideSlashCommand(for: "/\(name)") == .cliOnly(name: name))
            }
        }
        #expect(RichChatViewModel.acpUnhandledSlashNotice(name: "goal", capabilities: Self.v0236) == nil)
    }

    /// A project or global Scarf command that shares a retired name is
    /// expanded by Scarf, so it is not intercepted.
    @Test func aScarfCommandOfTheSameNameIsNotIntercepted() {
        let isScarf: (String) -> Bool = { $0 == "export" }
        #expect(RichChatViewModel.clientSideSlashCommand(
            for: "/export notes", capabilities: Self.v0236, isScarfCommand: isScarf) == nil)
        #expect(RichChatViewModel.clientSideSlashCommand(
            for: "/snapshot", capabilities: Self.v0236, isScarfCommand: isScarf) == .cliOnly(name: "snapshot"))
        #expect(RichChatViewModel.clientSideSlashCommand(
            for: "/export notes", capabilities: Self.v0236) == .cliOnly(name: "export"))
    }
}
