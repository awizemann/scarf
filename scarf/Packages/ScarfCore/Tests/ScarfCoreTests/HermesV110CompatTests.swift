import Testing
import Foundation
@testable import ScarfCore

/// Hermes v1.1.0 surfaces outside `HermesCapabilities` itself: the new
/// `skills check` statuses, the plugin "running a profile elsewhere"
/// refusal, curator purge's partial-success exit, and the three new config
/// keys. Every fixture is the text the v1.1.0 source prints.
@Suite struct HermesV110CompatTests {

    static let v108 = HermesCapabilities.parseLine("Hermes Agent v1.0.8")
    static let v110 = HermesCapabilities.parseLine("Hermes Agent v1.1.0")

    // MARK: - skills check: revoked / source_unsearched

    /// `do_check` prints Name / Source / Status rows
    /// (`hermes_cli/skills_hub.py:1248-1251` @ v1.1.0); the two new words
    /// parse into rows instead of being dropped, and neither is actionable.
    @Test func checkTableParsesRevokedAndSourceUnsearched() throws {
        let table = """
                          Skill Updates
        ┏━━━━━━━━━━━━━┳━━━━━━━━━━━┳━━━━━━━━━━━━━━━━━━━┓
        ┃ Name        ┃ Source    ┃ Status            ┃
        ┡━━━━━━━━━━━━━╇━━━━━━━━━━━╇━━━━━━━━━━━━━━━━━━━┩
        │ bad-skill   │ github    │ revoked           │
        │ pdf-tools   │ skills-sh │ source_unsearched │
        │ 1password   │ official  │ update_available  │
        └─────────────┴───────────┴───────────────────┘
        1 update(s) available across 3 checked skill(s)
        'bad-skill' was not updated: listed as malicious
        Not checked: pdf-tools — skills.sh is no longer searched
        """
        let rows = HermesSkillsHubParser.parseUpdateList(table)
        try #require(rows.count == 3)
        #expect(rows[0].identifier == "bad-skill")
        #expect(rows[0].status == .revoked)
        #expect(rows[1].identifier == "pdf-tools")
        #expect(rows[1].source == "skills-sh")
        #expect(rows[1].status == .sourceUnsearched)
        #expect(rows.filter(\.status.isActionable).map(\.identifier) == ["1password"])
    }

    /// Revoked must never be offered as an update, and both new statuses
    /// show a reason in the faults list.
    @Test func revokedIsAFaultNeverAnUpdate() {
        #expect(!HermesSkillUpdateStatus.revoked.isActionable)
        #expect(!HermesSkillUpdateStatus.sourceUnsearched.isActionable)
        #expect(HermesSkillUpdateStatus.revoked.faultDescription?.contains("Revoked") == true)
        #expect(HermesSkillUpdateStatus.sourceUnsearched.faultDescription?.contains("skills.sh") == true)
        #expect(HermesSkillUpdateStatus(rawValue: "source_unsearched") == .sourceUnsearched)
    }

    // MARK: - plugins disable / remove refusal

    /// `_refuse_while_running_profiles` (`hermes_cli/plugins_cmd.py:147-149`)
    /// through `_fail` (exit 1). Judged the way `PluginsViewModel.disable`
    /// judges it, the run is a failure carrying the refusal line.
    @Test func pluginDisableRunningElsewhereIsAFailure() {
        let output = """
        Error: Cannot disable plugin 'telegram-bridge' while it is running profile 'work' elsewhere. \
        Turn it off for profile 'work' first, or pass --force.
        """
        let out = HermesCLIVerdict.judge(
            output: output,
            exitCode: 1,
            successMarkers: HermesCLIMarkers.pluginsDisableSuccess,
            failureMarkers: HermesCLIMarkers.pluginsDisableFailure,
            anchoredFailureMarkers: HermesCLIMarkers.managedRefusalAnchored,
            failureWins: true,
            successLine: HermesCLIMarkers.isPluginsDisabledLine)
        #expect(out.succeeded == false)
        #expect(out.detail?.contains(HermesCLIMarkers.pluginsRunningElsewhereRefusal) == true)
    }

    /// The marker is a positive failure signal even at exit 0, so a refusal
    /// can never read as success; and it matches the `remove` wording too.
    @Test func runningElsewhereMarkerWinsAtExitZeroAndMatchesRemove() {
        let out = HermesCLIVerdict.judge(
            output: "Error: Cannot disable plugin 'x' while it is running profile 'a' elsewhere. Turn it off for profile 'a' first, or pass --force.",
            exitCode: 0,
            successMarkers: HermesCLIMarkers.pluginsDisableSuccess,
            failureMarkers: HermesCLIMarkers.pluginsDisableFailure,
            failureWins: true,
            successLine: HermesCLIMarkers.isPluginsDisabledLine)
        #expect(out.succeeded == false)
        let remove = "Error: Cannot remove plugin 'x' while it is running profiles 'a', 'b' elsewhere. Turn it off for profiles 'a', 'b' first, or pass --force."
        #expect(remove.contains(HermesCLIMarkers.pluginsRunningElsewhereRefusal))
    }

    // MARK: - curator purge partial success

    static let partialPurge = """
    Archived skills older than 90d:
      old-helper
      scratch-pad
      locked-one
    curator: failed to purge locked-one: [Errno 13] Permission denied
      restore any removed files with: hermes curator rollback 42
    curator: purged 2 archived skill(s). Ledger entries recorded.
    """

    /// v1.1.0 exits 1 after `curator: purged N` when some candidates stayed
    /// (`hermes_cli/curator.py:521-528`); that reads as a partial success.
    @Test func partialPurgeOnV110IsReportedAsPartial() throws {
        let summary = try #require(CuratorService.partialPurge(Self.partialPurge, days: 90, capabilities: Self.v110))
        #expect(summary.isPartial)
        #expect(summary.purgedCount == 2)
        #expect(summary.count == 3)
    }

    /// On v1.0.8 the same exit stays a failure (nil → the caller throws),
    /// and a v1.1.0 failure with no `purged N` line is not a partial.
    @Test func partialPurgeNeedsV110AndAPurgedLine() {
        #expect(CuratorService.partialPurge(Self.partialPurge, days: 90, capabilities: Self.v108) == nil)
        #expect(CuratorService.partialPurge(
            "Traceback (most recent call last):\n  boom", days: 90, capabilities: Self.v110) == nil)
        #expect(!CuratorService.parsePurge(Self.partialPurge, days: 90).isPartial)
    }

    // MARK: - v1.1.0 config keys

    @Test func newConfigKeysDefaultLikeHermes() {
        let c = HermesConfig(yaml: "model:\n  default: x\n")
        #expect(c.cronProactive)                 // unset = on (suggestions.py:107-110)
        #expect(!c.privateAccountUsage)          // config_defaults.py:1043
        #expect(c.approvalSharedChatAlways)      // config_defaults.py:1628
    }

    @Test func newConfigKeysReadExplicitValues() {
        let yaml = """
        cron:
          proactive: 'off'
        privacy:
          redact_pii: false
          private_account_usage: true
        approvals:
          shared_chat_always: false
        """
        let c = HermesConfig(yaml: yaml)
        #expect(!c.cronProactive)
        #expect(c.privateAccountUsage)
        #expect(!c.approvalSharedChatAlways)
    }
}
