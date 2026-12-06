import Foundation
import Testing
@testable import ScarfCore

/// `hermes config set` on a platform key, from v0.23.5: after `✓ Set …` the
/// CLI asks the running gateway to apply it and prints what it did
/// (`hermes_cli/gateway_platform_live.py` @ v0.23.6). Every gateway line below
/// is that file's own text, interpolations filled in.
@Suite("`config set` — the running gateway's reply")
struct HermesConfigSetGatewayReplyTests {

    static let setLine = "✓ Set platforms.feishu.enabled = true in /Users/a/.hermes/config.yaml"

    static func output(_ gatewayLines: String...) -> String {
        ([setLine] + gatewayLines).joined(separator: "\n") + "\n"
    }

    /// The verdict is unchanged by the gateway lines.
    static func expectSameVerdict(_ output: String, sourceLocation: SourceLocation = #_sourceLocation) {
        let bare = setLine + "\n"
        #expect(HermesConfigSet.judge(output: output, exitCode: 0)
                == HermesConfigSet.judge(output: bare, exitCode: 0), sourceLocation: sourceLocation)
        #expect(HermesConfigSet.judge(output: output, exitCode: 0).succeeded, sourceLocation: sourceLocation)
    }

    // MARK: - applied

    /// `:111` — `f"  Running gateway applied it now: {'; '.join(parts)}"`.
    @Test func appliedNow() {
        let out = Self.output("  Running gateway applied it now: started qqbot; stopped slack")
        #expect(HermesConfigSet.gatewayReply(output: out) == .applied)
        Self.expectSameVerdict(out)
    }

    // MARK: - not applied

    /// `:112` — `f"  ⚠ Running gateway could not start {p}: {reasons.get(p) or 'see `hermes logs`'}"`,
    /// here after an applied line, as `_live_note` prints both.
    @Test func couldNotStart() {
        let out = Self.output(
            "  Running gateway applied it now: started qqbot",
            "  ⚠ Running gateway could not start feishu: the running gateway cannot import this platform's Python dependencies")
        #expect(HermesConfigSet.gatewayReply(output: out) == .notApplied(
            reason: "Running gateway could not start feishu: the running gateway cannot import this platform's Python dependencies"))
        Self.expectSameVerdict(out)
    }

    @Test func couldNotStartWithoutAReason() {
        let out = Self.output("  ⚠ Running gateway could not start feishu: see `hermes logs`")
        #expect(HermesConfigSet.gatewayReply(output: out) == .notApplied(
            reason: "Running gateway could not start feishu: see `hermes logs`"))
        Self.expectSameVerdict(out)
    }

    /// `:50` — `f"  ⚠ Running gateway did not apply it: {answer.get('error')}"`.
    @Test func didNotApply() {
        let out = Self.output("  ⚠ Running gateway did not apply it: config.yaml is not valid YAML")
        #expect(HermesConfigSet.gatewayReply(output: out) == .notApplied(
            reason: "Running gateway did not apply it: config.yaml is not valid YAML"))
        Self.expectSameVerdict(out)
    }

    /// `:71` — `f"  Running gateway does not serve {feature.label} yet{platform_install_hint(feature.platform)}."`,
    /// hint from `left_core_migration/hints.py:22-23`.
    @Test func doesNotServeYet() {
        let line = "Running gateway does not serve Feishu yet. Feishu moved out of core into the 'feishu' plugin: install it with `hermes plugins install feishu`."
        let out = Self.output("  " + line)
        #expect(HermesConfigSet.gatewayReply(output: out) == .notApplied(reason: line))
        Self.expectSameVerdict(out)
    }

    // MARK: - pending

    /// `:91-92`.
    @Test func installingThePlugin() {
        let out = Self.output("  Running gateway is installing the plugin this platform needs; it starts the platform when the install finishes (`hermes logs` shows the outcome)")
        #expect(HermesConfigSet.gatewayReply(output: out) == .pending)
        Self.expectSameVerdict(out)
    }

    /// `:97`.
    @Test func stillApplying() {
        let out = Self.output("  Running gateway is still applying it; `hermes logs` shows the outcome")
        #expect(HermesConfigSet.gatewayReply(output: out) == .pending)
        Self.expectSameVerdict(out)
    }

    /// `:99` — `f"  Running gateway is {'; '.join(parts)} ({still})"`, both `still` values.
    @Test func stillConnecting() {
        let out = Self.output("  Running gateway is starting telegram (still connecting)")
        #expect(HermesConfigSet.gatewayReply(output: out) == .pending)
        Self.expectSameVerdict(out)
    }

    @Test func stillInProgress() {
        let out = Self.output("  Running gateway is starting telegram; stopping slack (still in progress)")
        #expect(HermesConfigSet.gatewayReply(output: out) == .pending)
        Self.expectSameVerdict(out)
    }

    // MARK: - no reply

    @Test func noGatewayLineIsNil() {
        let out = Self.output()
        #expect(HermesConfigSet.gatewayReply(output: out) == nil)
        Self.expectSameVerdict(out)
    }

    /// v0.23.4 has no `gateway_platform_live.py`: the `.env` arm's success line,
    /// and nothing after it.
    @Test func aV0234OutputIsNil() {
        let out = "✓ Set FEISHU_APP_SECRET in /Users/a/.hermes/.env\n"
        #expect(HermesConfigSet.gatewayReply(output: out) == nil)
        #expect(HermesConfigSet.judge(output: out, exitCode: 0).succeeded)
    }

    /// A kept plugin-recovery notice (`:48`) alone is not a verdict.
    @Test func aRecoveryNoticeAloneIsNil() {
        let out = Self.output("  Installed the 'feishu' plugin for this profile.")
        #expect(HermesConfigSet.gatewayReply(output: out) == nil)
        Self.expectSameVerdict(out)
    }

    /// A managed host refuses and returns, and the live note still runs
    /// after it: the refusal stays a refusal.
    @Test func aManagedRefusalStaysARefusal() {
        let refusal = "Cannot set configuration values: this Hermes installation is managed by NixOS."
        let withGateway = refusal + "\n  Running gateway applied it now: restarted feishu\n"
        #expect(HermesConfigSet.judge(output: withGateway, exitCode: 0)
                == HermesConfigSet.judge(output: refusal + "\n", exitCode: 0))
        #expect(!HermesConfigSet.judge(output: withGateway, exitCode: 0).succeeded)
        #expect(HermesConfigSet.gatewayReply(output: withGateway) == nil)
    }

    // MARK: - captured from a real v0.23.6 host

    /// Whole outputs of `hermes config set` against a running gateway on a
    /// Hermes v0.23.6 installed by its own installer (2026-12-05). These are
    /// the env-file form (`✓ Set KEY in …/.env`), which the cases above do
    /// not use.
    @Test func realHostOutputs() {
        let pending = "✓ Set TELEGRAM_BOT_TOKEN in /Users/rig/.hermes/.env\n"
            + "  Running gateway is starting telegram (still connecting)\n"
        #expect(HermesConfigSet.gatewayReply(output: pending) == .pending)
        #expect(HermesConfigSet.judge(output: pending, exitCode: 0).succeeded)

        let couldNot = "✓ Set TELEGRAM_ALLOWED_USERS in /Users/rig/.hermes/.env\n"
            + "  ⚠ Running gateway could not start telegram: see `hermes logs`\n"
        #expect(HermesConfigSet.gatewayReply(output: couldNot)
                == .notApplied(reason: "Running gateway could not start telegram: see `hermes logs`"))
        #expect(HermesConfigSet.judge(output: couldNot, exitCode: 0).succeeded)

        let leftCore = "✓ Set FEISHU_APP_ID in /Users/rig/.hermes/.env\n"
            + "  Running gateway does not serve Feishu / Lark yet. Feishu / Lark moved out of core into the 'feishu' plugin: install it with `hermes plugins install feishu`.\n"
        #expect(HermesConfigSet.gatewayReply(output: leftCore) == .notApplied(reason:
            "Running gateway does not serve Feishu / Lark yet. Feishu / Lark moved out of core into the 'feishu' plugin: install it with `hermes plugins install feishu`."))

        // A key the gateway has nothing to do for prints the set line alone.
        #expect(HermesConfigSet.gatewayReply(output: "✓ Set platforms.telegram.enabled = False in /Users/rig/.hermes/config.yaml\n") == nil)
    }
}
