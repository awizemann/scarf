import Testing
import Foundation
@testable import ScarfCore

/// The v0.23.6 floor: platforms and memory providers that left core, and the
/// retired slash commands. Off at v0.23.5 and below, on from v0.23.6.
@Suite struct HermesCapabilitiesV0236Tests {

    static func caps(_ semver: String) -> HermesCapabilities {
        HermesCapabilitiesV0234Tests.caps(semver)
    }

    static var flags: [(String, KeyPath<HermesCapabilities, Bool>)] { [
        ("isV0236OrLater", \.isV0236OrLater),
        ("hasV0236PlatformsLeftCore", \.hasV0236PlatformsLeftCore),
        ("hasCatalogRetainDBByteRover", \.hasCatalogRetainDBByteRover),
        ("hasRetiredSlashCommands", \.hasRetiredSlashCommands),
    ] }

    static let v0236Platforms = ["feishu", "qqbot", "weixin", "dingtalk", "wecom", "wecom_callback"]

    @Test func parsesV0236() {
        let c = Self.caps("0.23.6")
        #expect(c.semver == HermesCapabilities.SemVer(major: 0, minor: 23, patch: 6))
        #expect(c.isV0235OrLater)
        #expect(!Self.caps("0.23.4").isV0235OrLater)
    }

    @Test(arguments: flags.map(\.0))
    func flagTurnsOnAtV0236(_ name: String) {
        let flag = Self.flags.first { $0.0 == name }!.1
        for v in ["0.23.4", "0.23.5"] {
            #expect(!Self.caps(v)[keyPath: flag], "\(name) on at \(v)")
        }
        for v in ["0.23.6", "0.23.7", "0.24.0"] {
            #expect(Self.caps(v)[keyPath: flag], "\(name) off at \(v)")
        }
        #expect(!HermesCapabilities.empty[keyPath: flag], "\(name) on when undetected")
    }

    @Test func platformPluginOnV0236() {
        let c = Self.caps("0.23.6")
        for p in Self.v0236Platforms {
            #expect(c.platformPlugin(for: p) == (p == "wecom_callback" ? "wecom" : p), "\(p)")
        }
        #expect(c.platformPlugin(for: "yuanbao") == "yuanbao")
        #expect(c.platformPlugin(for: "homeassistant") == "homeassistant")
    }

    @Test func platformPluginOnV0235KeepsNewPlatformsInCore() {
        let c = Self.caps("0.23.5")
        for p in Self.v0236Platforms {
            #expect(c.platformPlugin(for: p) == nil, "\(p) left core at v0.23.5")
        }
        #expect(c.platformPlugin(for: "yuanbao") == "yuanbao")
        #expect(c.platformPlugin(for: "homeassistant") == "homeassistant")
    }

    @Test func olderFloorsStillApply() {
        let c = Self.caps("0.23.0")
        #expect(c.platformPlugin(for: "yuanbao") == nil)
        #expect(c.platformPlugin(for: "homeassistant") == "homeassistant")
        #expect(Self.caps("0.21.5").platformPlugin(for: "homeassistant") == nil)
    }

    @Test func corePlatformsNeverMapToAPlugin() {
        for v in ["0.21.5", "0.23.5", "0.23.6", "0.24.0"] {
            for p in ["telegram", "discord", "slack", ""] {
                #expect(Self.caps(v).platformPlugin(for: p) == nil, "\(p) at \(v)")
            }
        }
        #expect(HermesCapabilities.empty.platformPlugin(for: "feishu") == nil)
    }
}
