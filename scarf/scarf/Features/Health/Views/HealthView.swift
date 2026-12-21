import SwiftUI
import ScarfCore
import ScarfDesign

struct HealthView: View {
    @State private var viewModel: HealthViewModel
    @State private var expandedSection: UUID?
    @State private var selectedTab = 0
    @State private var showShareConfirm = false
    @State private var showForceOptimizeConfirm = false
    /// The light confirmation, for a refusal whose only holder was Scarf's
    /// own read-only view (`sessionsOptimizeForceIsOnlyScarf`).
    @State private var showOwnHolderOptimizeConfirm = false
    @State private var showDiagnostics = false
    /// v0.14 — when running `hermes acp --setup-browser`, swap the
    /// button copy + show a spinner so the user knows the long-running
    /// chromium/playwright install is in flight.
    @State private var isSettingUpBrowser = false
    @State private var browserSetupMessage: String?
    @Environment(\.hermesCapabilities) private var capabilitiesStore

    init(context: ServerContext) {
        // Capabilities arrive via environment after init runs, so the VM
        // is constructed with `.empty` and refreshed on first appear via
        // `attachCapabilitiesIfNeeded()`. Same pattern as
        // `MessagingGatewayViewModel.capabilities` / `GatewayView`.
        _viewModel = State(initialValue: HealthViewModel(context: context))
    }

    /// Re-create the VM with the resolved capabilities the first time the
    /// store hands us non-empty data. Same shape as `GatewayView`'s
    /// `attachCapabilitiesIfNeeded()`. Returns true when it actually
    /// swapped the VM, so the caller knows to re-run the load.
    @discardableResult
    private func attachCapabilitiesIfNeeded() -> Bool {
        guard let store = capabilitiesStore,
              store.capabilities.detected,
              !viewModel.capabilities.detected else { return false }
        viewModel.cancelLoad()
        viewModel.stopDashboardMonitoring()
        viewModel = HealthViewModel(
            context: viewModel.context,
            capabilities: store.capabilities
        )
        return true
    }


    var body: some View {
        VStack(spacing: 0) {
            pageHeader
            headerBar
            HStack {
                // An empty label leaves the segmented control unnamed.
                Picker("View", selection: $selectedTab) {
                    Text("Status").tag(0)
                    Text("Diagnostics").tag(1)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(maxWidth: 300)
                Spacer()
                if capabilitiesStore?.capabilities.hasACPSetupBrowser == true {
                    Button {
                        runBrowserSetup()
                    } label: {
                        if isSettingUpBrowser {
                            HStack(spacing: 6) {
                                ProgressView().controlSize(.small)
                                Text("Setting up…")
                            }
                        } else {
                            Text("Set up browser tools")
                        }
                    }
                    .buttonStyle(ScarfGhostButton())
                    .disabled(isSettingUpBrowser)
                    .help("Runs `hermes acp --setup-browser` to install Chromium and provision Playwright.")
                }
                if capabilitiesStore?.capabilities.hasHermesAudit == true {
                    Button {
                        viewModel.runAudit()
                    } label: {
                        if viewModel.isRunningAudit {
                            HStack(spacing: 6) {
                                ProgressView().controlSize(.small)
                                Text("Auditing…")
                            }
                        } else {
                            Text("Run supply-chain audit")
                        }
                    }
                    .buttonStyle(ScarfGhostButton())
                    .disabled(viewModel.isRunningAudit)
                    .help("Runs `hermes security audit` to check installed packages against the OSV.dev advisory database.")
                }
                if capabilitiesStore?.capabilities.hasSessionsOptimize == true {
                    Button {
                        viewModel.runSessionsOptimize()
                    } label: {
                        if viewModel.isRunningSessionsOptimize {
                            HStack(spacing: 6) {
                                ProgressView().controlSize(.small)
                                Text("Optimizing…")
                            }
                        } else {
                            Text("Optimize sessions database")
                        }
                    }
                    .buttonStyle(ScarfGhostButton())
                    .disabled(viewModel.isRunningSessionsOptimize)
                    .help("Runs `hermes sessions optimize` to compact the FTS index and VACUUM the sessions database.")
                }
                Button("Run Dump") {
                    viewModel.runDump()
                    showDiagnostics = true
                }
                .buttonStyle(ScarfGhostButton())
                .disabled(viewModel.isRunningDump)
                Button("Share Debug Report…") {
                    showShareConfirm = true
                }
                .buttonStyle(ScarfSecondaryButton())
                .disabled(viewModel.isSharingDebug)
            }
            .padding(.horizontal, ScarfSpace.s6)
            .padding(.vertical, ScarfSpace.s2)
            if let msg = browserSetupMessage {
                Text(msg)
                    .scarfStyle(.caption)
                    .foregroundStyle(ScarfColor.foregroundMuted)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, ScarfSpace.s6)
                    .padding(.bottom, ScarfSpace.s2)
            }
            if let msg = viewModel.auditMessage {
                Text(msg)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(ScarfColor.foregroundMuted)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, ScarfSpace.s6)
                    .padding(.bottom, ScarfSpace.s2)
            }
            if let msg = viewModel.sessionsOptimizeMessage {
                Text(msg)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(ScarfColor.foregroundMuted)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, ScarfSpace.s6)
                    .padding(.bottom, ScarfSpace.s2)
            }
            // v0.21.4+: only after Hermes REFUSED because another process
            // holds state.db, and only where `--force` parses. Never a
            // default — the confirmation says what the override risks.
            if viewModel.sessionsOptimizeCanForce {
                HStack {
                    Button("Optimize anyway…") {
                        // Only Scarf's own reader held it → the light
                        // confirmation; any other holder → the risk dialog.
                        if viewModel.sessionsOptimizeForceIsOnlyScarf {
                            showOwnHolderOptimizeConfirm = true
                        } else {
                            showForceOptimizeConfirm = true
                        }
                    }
                        .buttonStyle(ScarfGhostButton())
                        .disabled(viewModel.isRunningSessionsOptimize)
                        .help("Runs `hermes sessions optimize --force` while other processes have the database open.")
                    Spacer()
                }
                .padding(.horizontal, ScarfSpace.s6)
                .padding(.bottom, ScarfSpace.s2)
            }
            if capabilitiesStore?.capabilities.hasXAIModelRetirement == true
                && viewModel.configuredModelIsRetiredXAI {
                xaiRetirementBanner
            }
            if showDiagnostics && !viewModel.diagnosticsOutput.isEmpty {
                Divider()
                diagnosticsPanel
            }
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: ScarfSpace.s4) {
                    HermesCapabilitiesPanel(store: capabilitiesStore)
                    sectionGrid(selectedTab == 0 ? viewModel.statusSections : viewModel.doctorSections)
                }
                .padding(.horizontal, ScarfSpace.s6)
                .padding(.vertical, ScarfSpace.s5)
            }
        }
        .background(ScarfColor.backgroundPrimary)
        .navigationTitle("Health")
        .loadingOverlay(
            viewModel.isLoading,
            label: "Running health checks…",
            isEmpty: viewModel.statusSections.isEmpty && viewModel.doctorSections.isEmpty
        )
        .onAppear {
            attachCapabilitiesIfNeeded()
            viewModel.load()
            viewModel.startDashboardMonitoring()
        }
        // The capability store probes `hermes --version` asynchronously, so
        // `onAppear` routinely runs before the answer lands and snapshots
        // `.empty`. Without this re-attach a cold launch keeps the whole
        // session's Health pane on default-off capabilities — which on a
        // pre-0.20.6 host hides the Tool Gateway's Web Extract row that
        // `hasWebExtractAux` should have shown. Same pattern CronView uses
        // for its gated probes.
        .onChange(of: capabilitiesStore?.capabilities.detected ?? false) { _, resolved in
            guard resolved, attachCapabilitiesIfNeeded() else { return }
            viewModel.load()
            viewModel.startDashboardMonitoring()
        }
        .onDisappear {
            viewModel.cancelLoad()
            viewModel.stopDashboardMonitoring()
        }
        .gatewayInterruptConfirmation(
            viewModel.pendingInterrupt,
            onConfirm: { viewModel.confirmInterrupt($0) },
            onCancel: { viewModel.pendingInterrupt = nil }
        )
        .confirmationDialog("Upload debug report?", isPresented: $showShareConfirm) {
            Button("Upload", role: .destructive) {
                viewModel.runDebugShare()
                showDiagnostics = true
            }
            // `--local` collects the identical bundle and prints it with no
            // network I/O — the honest alternative for someone who wants to
            // read the report before deciding to share anything.
            Button("Show Report Without Uploading") {
                viewModel.runDebugShare(local: true)
                showDiagnostics = true
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Upload sends logs, config (with secrets redacted), and system info to Nous Research support infrastructure, and prints paste URLs. Showing the report keeps everything on this machine. Review the output below before sharing anything.")
        }
        // Copy follows Hermes's own `--force` help
        // (`hermes_cli/subcommands/sessions.py:131-132` @ v2026.9.21) and the
        // refusal's "Nothing is lost" (`hermes_state_holders.py:506-507`).
        .confirmationDialog("Optimize while the database is in use?", isPresented: $showForceOptimizeConfirm) {
            Button("Optimize Anyway", role: .destructive) {
                viewModel.runSessionsOptimize(force: true)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Hermes rewrites the sessions database (VACUUM) even though other processes have it open. If one of them is writing — a running gateway, cron, or the Hermes desktop app — every agent can start refusing turns until all of them are restarted. No conversation data is lost. Safest: stop the gateway and other Hermes apps first.")
        }
        // Nothing but Scarf's own read-only connection held the database
        // (the strip above says so), so there is no live writer for the
        // override to endanger — still a deliberate click, never automatic,
        // and still `--force` because Hermes counts Scarf's reader.
        .confirmationDialog("Optimize sessions database", isPresented: $showOwnHolderOptimizeConfirm) {
            Button("Optimize Anyway") {
                viewModel.runSessionsOptimize(force: true)
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    /// Run `hermes acp --setup-browser --yes` off MainActor.
    /// Updates the inline message strip with success/failure so the
    /// user gets feedback without an alert sheet. v0.14+.
    private func runBrowserSetup() {
        guard !isSettingUpBrowser else { return }
        isSettingUpBrowser = true
        browserSetupMessage = String(localized: "Installing browser tools…")
        let ctx = viewModel.context
        Task.detached(priority: .userInitiated) {
            // `--yes` skips the interactive consent prompt that the setup verb
            // pops without a TTY. (The flag is `--yes`/`-y`, not `--assume-yes`.)
            let result = HermesFileService(context: ctx).runHermesCLI(
                args: ["acp", "--setup-browser", "--yes"],
                timeout: 600   // chromium download + playwright install can be slow
            )
            await MainActor.run {
                isSettingUpBrowser = false
                if result.exitCode == 0 {
                    browserSetupMessage = String(localized: "Browser tools ready.")
                } else {
                    let trimmed = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
                    let tail = trimmed.split(separator: "\n").suffix(2).joined(separator: " · ")
                    browserSetupMessage = String(localized: "Browser setup failed (exit \(result.exitCode)). \(tail)")
                }
            }
        }
    }

    /// v0.15 — surfaced when the configured model is one of the May-15-retired
    /// xAI models. Offers a one-tap `hermes migrate xai`. Inline result strip
    /// mirrors the browser-setup pattern — no modal alert.
    private var xaiRetirementBanner: some View {
        VStack(alignment: .leading, spacing: ScarfSpace.s2) {
            HStack(alignment: .top, spacing: ScarfSpace.s2) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(ScarfColor.warning)
                    .font(.system(size: 13))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Retired xAI model in use")
                        .scarfStyle(.captionStrong)
                        .foregroundStyle(ScarfColor.foregroundPrimary)
                    Text("\(viewModel.configuredModel) was retired on May 15. Migrate to its successor to keep this provider working.")
                        .scarfStyle(.caption)
                        .foregroundStyle(ScarfColor.foregroundMuted)
                }
                Spacer()
                Button {
                    viewModel.migrateXAI()
                } label: {
                    if viewModel.isMigratingXAI {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("Migrating…")
                        }
                    } else {
                        Text("Migrate")
                    }
                }
                .buttonStyle(ScarfPrimaryButton())
                .disabled(viewModel.isMigratingXAI)
                .help("Runs `hermes migrate xai` to move your selection onto the supported successor model.")
            }
            if let msg = viewModel.migrateXAIMessage {
                Text(msg)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(ScarfColor.foregroundMuted)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(ScarfSpace.s3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: ScarfRadius.md, style: .continuous)
                .fill(ScarfColor.warningTint.opacity(0.67))
        )
        .overlay(
            RoundedRectangle(cornerRadius: ScarfRadius.md, style: .continuous)
                .strokeBorder(ScarfColor.warningHue.opacity(0.4), lineWidth: 1)
        )
        .padding(.horizontal, ScarfSpace.s6)
        .padding(.bottom, ScarfSpace.s2)
    }

    private var diagnosticsPanel: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Diagnostic Output")
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Hide") { showDiagnostics = false }
                    .controlSize(.mini)
            }
            ScrollView {
                Text(viewModel.diagnosticsOutput)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 240)
            .background(.quaternary.opacity(0.5))
            .clipShape(RoundedRectangle(cornerRadius: 6))
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
    }

    // MARK: - Header

    private var pageHeader: some View {
        HStack(alignment: .top, spacing: ScarfSpace.s3) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Health")
                    .scarfStyle(.title2)
                    .foregroundStyle(ScarfColor.foregroundPrimary)
                Text("Hermes process status, diagnostics, and the local web dashboard.")
                    .scarfStyle(.footnote)
                    .foregroundStyle(ScarfColor.foregroundMuted)
            }
            Spacer()
            HStack(spacing: 12) {
                MiniCount(count: viewModel.okCount, label: "Passing", color: ScarfColor.success, icon: "checkmark.circle.fill")
                MiniCount(count: viewModel.warningCount, label: "Warnings", color: ScarfColor.warning, icon: "exclamationmark.triangle.fill")
                MiniCount(count: viewModel.issueCount, label: "Failing", color: ScarfColor.danger, icon: "xmark.circle.fill")
            }
            Button("Refresh") { viewModel.load() }
                .buttonStyle(ScarfSecondaryButton())
        }
        .padding(.horizontal, ScarfSpace.s6)
        .padding(.top, ScarfSpace.s5)
        .padding(.bottom, ScarfSpace.s4)
        .overlay(
            Rectangle().fill(ScarfColor.border).frame(height: 1),
            alignment: .bottom
        )
    }

    private var headerBar: some View {
        VStack(spacing: 0) {
            HStack(spacing: ScarfSpace.s4) {
                HStack(spacing: 6) {
                    // Redundant with the "Hermes Running"/"Stopped" text
                    // right beside it.
                    Circle()
                        .fill(viewModel.hermesRunning ? ScarfColor.success : ScarfColor.danger)
                        .frame(width: 8, height: 8)
                        .accessibilityHidden(true)
                    (viewModel.hermesRunning ? Text("Hermes Running") : Text("Hermes Stopped"))
                        .scarfStyle(.captionStrong)
                        .foregroundStyle(ScarfColor.foregroundPrimary)
                    if let pid = viewModel.hermesPID {
                        Text("PID \(pid)")
                            .font(ScarfFont.monoSmall)
                            .foregroundStyle(ScarfColor.foregroundMuted)
                    }
                }
                if !viewModel.version.isEmpty {
                    Text(viewModel.version)
                        .font(ScarfFont.monoSmall)
                        .foregroundStyle(ScarfColor.foregroundFaint)
                }
                if viewModel.hasUpdate {
                    Label(viewModel.updateInfo, systemImage: "arrow.triangle.2.circlepath")
                        .scarfStyle(.caption)
                        .foregroundStyle(ScarfColor.warning)
                } else if viewModel.updateStatusUnknown {
                    // Offline / fetch failed — Hermes couldn't confirm
                    // currentness at all. Distinct, muted presentation so
                    // this never reads as "confirmed up to date".
                    Label("Update status unknown (offline?)", systemImage: "questionmark.circle")
                        .scarfStyle(.caption)
                        .foregroundStyle(ScarfColor.foregroundMuted)
                }
                if let msg = viewModel.actionMessage {
                    Label(msg, systemImage: "arrow.triangle.2.circlepath")
                        .scarfStyle(.caption)
                        .foregroundStyle(ScarfColor.warning)
                }
                Spacer()
                HStack(spacing: ScarfSpace.s2) {
                    if viewModel.isControlBusy {
                        ProgressView().controlSize(.small)
                    }
                    Button("Start") { viewModel.startHermes() }
                        .buttonStyle(ScarfPrimaryButton())
                        .disabled(viewModel.hermesRunning || viewModel.isControlBusy)
                    Button("Stop") { viewModel.stopHermes() }
                        .buttonStyle(ScarfSecondaryButton())
                        .disabled(!viewModel.hermesRunning || viewModel.isControlBusy)
                    Button("Restart") { viewModel.restartHermes() }
                        .buttonStyle(ScarfGhostButton())
                        .disabled(!viewModel.hermesRunning || viewModel.isControlBusy)
                }
                .fixedSize(horizontal: true, vertical: false)
            }
            .padding(.horizontal, ScarfSpace.s6)
            .padding(.vertical, ScarfSpace.s3)
            // C1 + C5: `hermes dashboard` does not exist below v0.9.0 — the
            // string `dashboard` occurs nowhere in `hermes_cli/main.py` at
            // `v2026.4.8` (0.8.0), and `def cmd_dashboard(args)` first
            // appears at `:4458` of `v2026.4.13` (0.9.0), registered at
            // `:4180` / `:5978`. On 0.6.0-0.8.x this row spawned a verb
            // argparse does not know, which Hermes routes to the AGENT, so
            // "Start" looked like it worked and nothing ever bound the port.
            // Hosts at 0.9.0 and later render byte-identically to the
            // previous release; the only range that changes is the one where
            // the control could never have worked.
            if !viewModel.context.isRemote,
               capabilitiesStore?.capabilities.hasDashboardCommand == true {
                Divider()
                webDashboardRow
            }
        }
    }

    /// Status + controls for `hermes dashboard` (the web UI introduced in
    /// v0.10.x). Hidden for remote contexts — the dashboard binds 127.0.0.1
    /// and remote tunneling is deferred.
    private var webDashboardRow: some View {
        HStack(spacing: ScarfSpace.s4) {
            HStack(spacing: 6) {
                Image(systemName: "safari")
                    .foregroundStyle(viewModel.dashboardStatus.running ? ScarfColor.success : ScarfColor.foregroundMuted)
                    .font(.system(size: 12))
                if viewModel.dashboardStatus.running {
                    Text("Web Dashboard on :\(viewModel.dashboardStatus.port)")
                        .scarfStyle(.captionStrong)
                        .foregroundStyle(ScarfColor.foregroundPrimary)
                } else {
                    Text("Web Dashboard")
                        .scarfStyle(.captionStrong)
                        .foregroundStyle(ScarfColor.foregroundPrimary)
                    Text("not running")
                        .scarfStyle(.caption)
                        .foregroundStyle(ScarfColor.foregroundMuted)
                }
            }
            Spacer()
            HStack(spacing: ScarfSpace.s2) {
                if viewModel.dashboardStatus.running {
                    Button("Open in Browser") { viewModel.openDashboardInBrowser() }
                        .buttonStyle(ScarfPrimaryButton())
                        .disabled(viewModel.dashboardStatus.busy
                                  && viewModel.capabilities.hasDashboardLaunchLink)
                    Button("Stop") { viewModel.stopDashboard() }
                        .buttonStyle(ScarfGhostButton())
                        .disabled(viewModel.dashboardStatus.busy)
                } else {
                    Button("Launch Dashboard") { viewModel.launchDashboard() }
                        .buttonStyle(ScarfPrimaryButton())
                        .disabled(viewModel.dashboardStatus.busy)
                }
                if viewModel.dashboardStatus.busy {
                    ProgressView().controlSize(.small)
                }
            }
        }
        .padding(.horizontal, ScarfSpace.s6)
        .padding(.vertical, ScarfSpace.s3)
    }

    // MARK: - Grid

    private func sectionGrid(_ sections: [HealthSection]) -> some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
            ForEach(sections) { section in
                SectionCard(
                    section: section,
                    isExpanded: expandedSection == section.id,
                    onTap: {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            expandedSection = expandedSection == section.id ? nil : section.id
                        }
                    }
                )
            }
        }
    }
}

// MARK: - Section Card

struct SectionCard: View {
    let section: HealthSection
    let isExpanded: Bool
    let onTap: () -> Void

    private var okCount: Int { section.checks.filter { $0.status == .ok }.count }
    private var warnCount: Int { section.checks.filter { $0.status == .warning }.count }
    private var errorCount: Int { section.checks.filter { $0.status == .error }.count }

    private var accentColor: Color {
        if errorCount > 0 { return ScarfColor.danger }
        if warnCount > 0 { return ScarfColor.warning }
        // Nothing passing and only rows that are off (a `hermes status`
        // inventory with nothing set up) is not a success.
        if okCount == 0, section.checks.contains(where: { $0.status == .off }) {
            return ScarfColor.foregroundMuted
        }
        return ScarfColor.success
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: onTap) {
                HStack(spacing: 10) {
                    Image(systemName: section.icon)
                        .font(.title3)
                        .foregroundStyle(accentColor)
                        .frame(width: 24)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(section.title)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.primary)
                        HStack(spacing: 8) {
                            if okCount > 0 {
                                HStack(spacing: 2) {
                                    Circle().fill(ScarfColor.success).frame(width: 5, height: 5)
                                    Text("\(okCount)").font(ScarfFont.caption2).foregroundStyle(ScarfColor.foregroundMuted)
                                }
                                // Colour is the only thing separating these
                                // three counts on screen.
                                .accessibilityElement(children: .ignore)
                                .accessibilityLabel(Text("\(okCount) passing"))
                            }
                            if warnCount > 0 {
                                HStack(spacing: 2) {
                                    Circle().fill(ScarfColor.warning).frame(width: 5, height: 5)
                                    Text("\(warnCount)").font(ScarfFont.caption2).foregroundStyle(ScarfColor.foregroundMuted)
                                }
                                // Colour is the only thing separating these
                                // three counts on screen.
                                .accessibilityElement(children: .ignore)
                                .accessibilityLabel(Text("\(warnCount) warnings"))
                            }
                            if errorCount > 0 {
                                HStack(spacing: 2) {
                                    Circle().fill(ScarfColor.dangerFill).frame(width: 5, height: 5)
                                    Text("\(errorCount)").font(ScarfFont.caption2).foregroundStyle(ScarfColor.foregroundMuted)
                                }
                                // Colour is the only thing separating these
                                // three counts on screen.
                                .accessibilityElement(children: .ignore)
                                .accessibilityLabel(Text("\(errorCount) failing"))
                            }
                        }
                    }
                    Spacer()
                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
                .padding(12)
            }
            .buttonStyle(.plain)

            if isExpanded {
                Divider()
                    .padding(.horizontal, 12)
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(section.checks) { check in
                        CheckRow(check: check)
                    }
                }
                .padding(12)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: ScarfRadius.lg, style: .continuous)
                .fill(ScarfColor.backgroundSecondary)
        )
        .overlay(
            RoundedRectangle(cornerRadius: ScarfRadius.lg, style: .continuous)
                .strokeBorder(accentColor.opacity(0.3), lineWidth: 1)
        )
    }
}

// MARK: - Check Row

struct CheckRow: View {
    let check: HealthCheck

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: statusIcon)
                .foregroundStyle(statusColor)
                .font(.system(size: 9))
                .frame(width: 12, alignment: .center)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 0) {
                Text(check.label)
                    .font(.caption)
                if let detail = check.detail {
                    Text(detail)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
        // The status is an icon+colour pair with no text of its own.
        .accessibilityElement(children: .combine)
        .accessibilityValue(Text(statusLabel))
    }

    private var statusLabel: LocalizedStringKey {
        switch check.status {
        case .ok: return "OK"
        case .warning: return "Warning"
        case .error: return "Failing"
        case .off: return "Off"
        }
    }

    private var statusIcon: String {
        switch check.status {
        case .ok: return "checkmark.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .error: return "xmark.circle.fill"
        case .off: return "xmark.circle"
        }
    }

    private var statusColor: Color {
        switch check.status {
        case .ok: return ScarfColor.success
        case .warning: return ScarfColor.warning
        case .error: return ScarfColor.danger
        case .off: return ScarfColor.foregroundMuted
        }
    }
}

// MARK: - Mini Count

struct MiniCount: View {
    let count: Int
    /// What the count is OF. The three of these render as glyph + numeral
    /// distinguished only by icon and colour, so without this VoiceOver
    /// read the header as three bare numbers.
    let label: LocalizedStringKey
    let color: Color
    let icon: String

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: icon)
                .foregroundStyle(color)
                .font(.caption2)
            Text("\(count)")
                .font(.caption.monospaced().bold())
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(label))
        .accessibilityValue(Text("\(count)"))
    }
}
