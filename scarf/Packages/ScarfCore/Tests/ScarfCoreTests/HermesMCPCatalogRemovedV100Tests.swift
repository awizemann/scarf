import Testing
import Foundation
@testable import ScarfCore

/// Hermes v1.0.0 deleted the MCP catalog (`mcp install`) and the
/// `--connect-timeout` option of `mcp add`
/// (`hermes_cli/subcommands/mcp.py:19-67` @ v1.0.0). v0.23.6 hosts keep
/// exactly what they had.
@Suite struct HermesMCPCatalogRemovedV100Tests {

    static let old = HermesCapabilitiesV100Tests.caps("0.23.6")
    static let new = HermesCapabilitiesV100Tests.caps("1.0.0")

    // MARK: - mcp add --connect-timeout

    @Test func stdioPlanSendsConnectTimeoutOnlyBeforeV100() throws {
        let before = try HermesMCPAdd.stdioPlan(
            name: "gh", command: "npx", args: ["server"], connectTimeout: 90, capabilities: Self.old
        )
        #expect(before.arguments == ["mcp", "add", "gh", "--command", "npx", "--connect-timeout", "90", "--args", "server"])

        let after = try HermesMCPAdd.stdioPlan(
            name: "gh", command: "npx", args: ["server"], connectTimeout: 90, capabilities: Self.new
        )
        #expect(after.arguments == ["mcp", "add", "gh", "--command", "npx", "--args", "server"])
        #expect(after.stdin == before.stdin)
    }

    @Test func urlPlanSendsConnectTimeoutOnlyBeforeV100() throws {
        let before = try HermesMCPAdd.urlPlan(
            name: "ink", url: "https://mcp.ml.ink/mcp", auth: .oauth, connectTimeout: 45, capabilities: Self.old
        )
        #expect(before.arguments == ["mcp", "add", "ink", "--url", "https://mcp.ml.ink/mcp", "--auth", "oauth", "--connect-timeout", "45"])

        let after = try HermesMCPAdd.urlPlan(
            name: "ink", url: "https://mcp.ml.ink/mcp", auth: .oauth, connectTimeout: 45, capabilities: Self.new
        )
        #expect(after.arguments == ["mcp", "add", "ink", "--url", "https://mcp.ml.ink/mcp", "--auth", "oauth"])
        #expect(after.stdin == before.stdin)
    }

    /// No capabilities passed is the pre-v1.0.0 argv, as it always was.
    @Test func undetectedHostKeepsTheFlag() throws {
        let plan = try HermesMCPAdd.urlPlan(name: "ink", url: "https://x.test/mcp", auth: .none, connectTimeout: 30)
        #expect(plan.arguments.suffix(2) == ["--connect-timeout", "30"])
        #expect(HermesMCPAdd.connectTimeoutArgs(nil, capabilities: Self.old).isEmpty)
        #expect(HermesMCPAdd.connectTimeoutArgs(nil, capabilities: Self.new).isEmpty)
    }

    // MARK: - Catalog roster

    @Test func v0236SeesTheFullRoster() {
        let roster = OptionalMCPCatalog.entries(for: Self.old)
        #expect(roster == OptionalMCPCatalog.entries)
        #expect(roster.count == 66)
        #expect(roster.contains { $0.name == "asana" })
        #expect(roster.contains { $0.name == "n8n-official" })
    }

    @Test func v100SeesOnlyEntriesScarfCanWriteItself() {
        let roster = OptionalMCPCatalog.entries(for: Self.new)
        #expect(!roster.isEmpty)
        #expect(roster.allSatisfy { !($0.url ?? "").isEmpty && $0.installPrompts.isEmpty })
        #expect(!roster.contains { $0.name == "asana" })
        #expect(!roster.contains { $0.name == "n8n-official" })
        #expect(!roster.contains { $0.transport == .stdio })
        // Everything dropped is something that needs `mcp install` or a
        // local install step; everything kept is unchanged and in order.
        let dropped = OptionalMCPCatalog.entries.filter { !roster.contains($0) }
        #expect(dropped.allSatisfy { $0.url == nil || !$0.installPrompts.isEmpty })
        #expect(roster.map(\.name) == OptionalMCPCatalog.entries
            .filter { !($0.url ?? "").isEmpty && $0.installPrompts.isEmpty }.map(\.name))
        #expect(roster.contains { $0.name == "figma" && $0.authKind == .oauth })
        #expect(roster.contains { $0.name == "alltrails" && $0.authKind == .none })
    }

    // MARK: - Install route

    @Test func catalogInstallIsUsedOnlyBeforeV100() {
        #expect(HermesMCPInstallVerdict.installIdentifier(
            catalogIdentifier: "figma", sse: false, capabilities: Self.old
        ) == "figma")
        #expect(HermesMCPInstallVerdict.installIdentifier(
            catalogIdentifier: "figma", sse: false, capabilities: Self.new
        ) == nil)
        // Unchanged rules on older hosts: SSE and custom servers never install.
        #expect(HermesMCPInstallVerdict.installIdentifier(
            catalogIdentifier: "figma", sse: true, capabilities: Self.old
        ) == nil)
        #expect(HermesMCPInstallVerdict.installIdentifier(
            catalogIdentifier: nil, sse: false, capabilities: Self.old
        ) == nil)
        #expect(HermesMCPInstallVerdict.installIdentifier(
            catalogIdentifier: "figma", sse: false, capabilities: .empty
        ) == "figma")
    }

    /// What a v1.0.0 host prints for the verb Scarf no longer sends: an
    /// argparse rejection is never an install.
    @Test func unknownInstallVerbIsNeverInstalled() {
        let output = "usage: hermes mcp [-h] {add,remove,rm,list,ls,get,test,configure,config,login,reauth,logout,enable,disable} ...\n"
            + "hermes mcp: error: argument mcp_action: invalid choice: 'install'"
        let verdict = HermesMCPInstallVerdict.judge(output: output, exitCode: 2, identifier: "figma")
        #expect(verdict != .installed)
        #expect(verdict != .notInCatalog)
    }
}
