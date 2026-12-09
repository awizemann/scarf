import Testing
import Foundation
@testable import ScarfCore

/// The v1.0.0 floor: the MCP catalog that was deleted, the unlimited
/// sub-agent step default, and Google leaving core. Off at v0.23.6 and
/// below, on from v1.0.0.
@Suite struct HermesCapabilitiesV100Tests {

    static func caps(_ semver: String) -> HermesCapabilities {
        HermesCapabilitiesV0234Tests.caps(semver)
    }

    static var flags: [(String, KeyPath<HermesCapabilities, Bool>)] { [
        ("isV100OrLater", \.isV100OrLater),
        ("hasMCPCatalogRemoved", \.hasMCPCatalogRemoved),
        ("hasDelegationUnlimitedDefault", \.hasDelegationUnlimitedDefault),
        ("hasGoogleLeftCore", \.hasGoogleLeftCore),
    ] }

    /// The line `hermes --version` prints at the tag: the release date is
    /// still 2026.9.24 (`hermes_cli/__init__.py:5` @ v1.0.0), so only the
    /// semver tells v1.0.0 from v0.23.4–v0.23.6.
    @Test func parsesTheV100VersionLine() {
        let c = HermesCapabilities.parseLine("Hermes Agent v1.0.0 (2026.9.24)")
        #expect(c.semver == HermesCapabilities.SemVer(major: 1, minor: 0, patch: 0))
        #expect(c.isV100OrLater)
        #expect(c.isV0236OrLater)
    }

    @Test(arguments: flags.map(\.0))
    func flagTurnsOnAtV100(_ name: String) {
        let flag = Self.flags.first { $0.0 == name }!.1
        for v in ["0.23.5", "0.23.6", "0.99.0"] {
            #expect(!Self.caps(v)[keyPath: flag], "\(name) on at \(v)")
        }
        for v in ["1.0.0", "1.0.1", "1.1.0", "2.0.0"] {
            #expect(Self.caps(v)[keyPath: flag], "\(name) off at \(v)")
        }
        #expect(!HermesCapabilities.empty[keyPath: flag], "\(name) on when undetected")
    }

    @Test func mcpCatalogIsAWindowEndingAtV100() {
        #expect(!Self.caps("0.14.0").hasMCPCatalog)
        for v in ["0.15.0", "0.23.6", "0.99.0"] {
            #expect(Self.caps(v).hasMCPCatalog, "catalog missing at \(v)")
        }
        for v in ["1.0.0", "1.0.1", "1.1.0"] {
            #expect(!Self.caps(v).hasMCPCatalog, "catalog offered at \(v)")
        }
        #expect(!HermesCapabilities.empty.hasMCPCatalog)
    }

    /// A pre-catalog host and a post-catalog host both lack the catalog, but
    /// only the second had it removed.
    @Test func removedIsNotTheSameAsNeverHad() {
        let old = Self.caps("0.14.0")
        #expect(!old.hasMCPCatalog && !old.hasMCPCatalogRemoved)
        let new = Self.caps("1.0.0")
        #expect(!new.hasMCPCatalog && new.hasMCPCatalogRemoved)
    }

    @Test func v100KeepsEveryEarlierFloor() {
        let c = Self.caps("1.0.0")
        #expect(c.hasRetiredSlashCommands)
        #expect(c.hasV0236PlatformsLeftCore)
        #expect(c.hasCopilotLeftCore)
        #expect(c.platformPlugin(for: "feishu") == "feishu")
        #expect(c.hasMCPClientCerts)
    }
}
