import Testing
import Foundation
@testable import ScarfCore

/// `delegation.max_iterations` at Hermes v1.0.0: default `None` = unlimited
/// (`hermes_cli/config_defaults.py:1308`), migration 56→57 drops a stored 250
/// (`hermes_cli/config_migrations.py:1050`), and the key is parsed by
/// `resolve_turn_limit` (`agent/subagents/config.py:79`), where unset / null /
/// `<= 0` / "unlimited" all mean no cap and a positive int caps. Scarf
/// mirrors `agent.max_turns`: 0 is both the absent sentinel and the
/// unlimited value it writes. v0.23.6 keeps the 250 default.
@Suite struct HermesDelegationUnlimitedV100Tests {

    static let v0236 = HermesCapabilitiesV100Tests.caps("0.23.6")
    static let v100 = HermesCapabilitiesV100Tests.caps("1.0.0")

    static func config(_ maxIterationsLine: String?) -> HermesConfig {
        guard let line = maxIterationsLine else {
            return HermesConfig(yaml: "delegation:\n  model: m\n")
        }
        return HermesConfig(yaml: "delegation:\n  model: m\n  max_iterations: \(line)\n")
    }

    @Test func parsesMissingNullAndNumbers() {
        #expect(Self.config(nil).delegation.maxIterations == 0)
        #expect(Self.config("null").delegation.maxIterations == 0)
        #expect(Self.config("~").delegation.maxIterations == 0)
        #expect(Self.config("unlimited").delegation.maxIterations == 0)
        #expect(Self.config("0").delegation.maxIterations == 0)
        #expect(Self.config("250").delegation.maxIterations == 250)
        #expect(Self.config("40").delegation.maxIterations == 40)
    }

    /// Every spelling Hermes v1.0.0's `resolve_turn_limit` reads as no cap
    /// displays as Unlimited, not 250.
    @Test(arguments: [nil, "null", "~", "unlimited", "0", "-1"] as [String?])
    func unlimitedSpellingsDisplayUnlimitedAtV100(_ line: String?) {
        let cfg = Self.config(line)
        #expect(cfg.displayDelegationMaxIterations(capabilities: Self.v100) == HermesConfig.maxTurnsUnlimited)
    }

    /// Pre-v1.0.0 hosts keep the 250 default for the same spellings —
    /// unchanged from before.
    @Test(arguments: [nil, "null", "0"] as [String?])
    func absentStillShows250AtV0236(_ line: String?) {
        let cfg = Self.config(line)
        #expect(cfg.displayDelegationMaxIterations(capabilities: Self.v0236) == 250)
        #expect(cfg.displayDelegationMaxIterations(capabilities: HermesCapabilitiesV100Tests.caps("0.99.0")) == 250)
    }

    /// A stored number is a real cap on both sides of the floor; a stored 250
    /// that migration 57 has not yet removed still shows as 250 (it is what
    /// the host would run until it migrates).
    @Test func explicitNumbersWinOnBothSides() {
        for caps in [Self.v0236, Self.v100] {
            #expect(Self.config("40").displayDelegationMaxIterations(capabilities: caps) == 40)
            #expect(Self.config("250").displayDelegationMaxIterations(capabilities: caps) == 250)
            #expect(Self.config("500").displayDelegationMaxIterations(capabilities: caps) == 500)
        }
    }

    /// What `SettingsViewModel.setDelegationMaxIterations` sends: `String(value)`
    /// through `hermes config set`. Unlimited is 0, which v1.0.0's
    /// `_coerce_config_set_value` stores as int 0 and `resolve_turn_limit`
    /// reads as no cap; a number goes through verbatim.
    @Test func writesZeroForUnlimitedAndTheNumberOtherwise() {
        #expect(HermesConfigSet.argv(key: "delegation.max_iterations", value: String(HermesConfig.maxTurnsUnlimited))
                == ["config", "set", "--", "delegation.max_iterations", "0"])
        #expect(HermesConfigSet.argv(key: "delegation.max_iterations", value: String(40))
                == ["config", "set", "--", "delegation.max_iterations", "40"])
        // Round trip: what Scarf writes for Unlimited reads back as Unlimited.
        #expect(Self.config("0").displayDelegationMaxIterations(capabilities: Self.v100) == HermesConfig.maxTurnsUnlimited)
    }

    /// Older floors are untouched by the v1.0.0 branch.
    @Test func olderFloorsUnchanged() {
        let absent = HermesConfig(yaml: "")
        #expect(absent.displayDelegationMaxIterations(capabilities: HermesCapabilitiesV100Tests.caps("0.20.1")) == 50)
        #expect(absent.displayDelegationMaxIterations(capabilities: .empty) == 50)
        #expect(absent.displayDelegationMaxIterations(capabilities: Self.v100) == HermesConfig.maxTurnsUnlimited)
    }
}
