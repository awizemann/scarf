import SwiftUI
import ScarfCore
import ScarfDesign

struct SkillsView: View {
    @State private var viewModel: SkillsViewModel
    @State private var showSpotifySignIn: Bool = false
    /// Result of the npx prereq probe for the design-md skill, when
    /// selected. Re-fetched on each skill change. Nil while the probe
    /// is in flight; populated with `.present` / `.missing(...)` /
    /// `.unknown(...)` on completion.
    @State private var designMdNpxStatus: SkillPrereqService.Status?
    /// Diff between the current skill list and the last-seen snapshot
    /// for the active server. Drives the v2.5 "What's New" pill at
    /// the top of the Skills list. Nil before first compute.
    @State private var snapshotDiff: SkillSnapshotDiff?
    /// Sheet for v0.12 direct-URL skill install. Capability-gated so
    /// the trigger button only appears on hosts that support it.
    @State private var showInstallFromURLSheet = false
    @Environment(\.serverContext) private var serverContext
    @Environment(\.hermesCapabilities) private var capabilitiesStore
    @State private var currentTab: Tab = .installed
    /// Skill awaiting confirmation for a destructive `--force` update.
    @State private var forceUpdateTarget: String?

    init(context: ServerContext) {
        _viewModel = State(initialValue: SkillsViewModel(context: context))
    }


    enum Tab: String, CaseIterable, Identifiable, ScarfTabStripTab {
        case installed = "Installed"
        case bundles = "Bundles"
        case hub = "Browse Hub"
        case updates = "Updates"
        var id: String { rawValue }

        var displayName: LocalizedStringResource {
            switch self {
            case .installed: return "Installed"
            case .bundles: return "Bundles"
            case .hub: return "Browse Hub"
            case .updates: return "Updates"
            }
        }
    }

    /// The tabs to render. `.bundles` only appears when the connected
    /// host advertises Hermes v0.15 skill bundles — pre-v0.15 hosts
    /// don't have `~/.hermes/skill-bundles/` so the surface would always
    /// be empty.
    private var visibleTabs: [Tab] {
        let hasBundles = capabilitiesStore?.capabilities.hasSkillBundles ?? false
        return Tab.allCases.filter { $0 != .bundles || hasBundles }
    }

    var body: some View {
        VStack(spacing: 0) {
            ScarfPageHeader(
                "Skills",
                subtitle: "Pre-packaged prompt collections the agent can call into. \(viewModel.totalSkillCount) installed."
            ) {
                HStack(spacing: 6) {
                    Button {
                        Task { await viewModel.rescanSkills() }
                    } label: {
                        Label("Re-scan skills", systemImage: "checkmark.shield")
                    }
                    .buttonStyle(ScarfGhostButton())
                    // `/reload-skills` is retired for `/reload skills` from v0.23.6
                    // (`RETIRED_COMMANDS`, hermes_cli/commands.py:394 @ v0.23.6).
                    .help(capabilitiesStore?.capabilities.hasRetiredSlashCommands == true
                          ? "Re-run Hermes's security scanner over every hub-installed skill (hermes skills audit). It does not reload a running agent — that's the /reload skills chat command."
                          : "Re-run Hermes's security scanner over every hub-installed skill (hermes skills audit). It does not reload a running agent — that's the /reload-skills chat command.")
                    .accessibilityLabel("Re-scan installed skills with the security scanner")

                    if capabilitiesStore?.capabilities.hasSkillURLInstall ?? false {
                        Button {
                            showInstallFromURLSheet = true
                        } label: {
                            Label("Install from URL…", systemImage: "link.badge.plus")
                        }
                        .buttonStyle(ScarfPrimaryButton())
                    }
                }
            }
            modePicker
            // v2.5 "What's New" pill — only renders when the diff has
            // changes against a non-empty prior snapshot (first launch
            // is silent so users aren't drowned in "everything is
            // new!" noise).
            //
            // Issue #78: keep the pill scoped to the Installed tab.
            // It describes local file deltas in the installed-skill
            // tree; surfacing it above the Hub or Updates tab read as
            // a contradiction with the Updates body's separate
            // upstream-version check.
            if currentTab == .installed,
               let diff = snapshotDiff,
               diff.hasChanges,
               !diff.previousSnapshotEmpty {
                whatsNewPill(diff: diff)
            }
            Divider()
            switch currentTab {
            case .installed: installedContent
            case .bundles:   bundlesContent
            case .hub:       hubContent
            case .updates:   updatesContent
            }
        }
        .background(ScarfColor.backgroundPrimary)
        .navigationTitle("Skills")
        // SkillsViewModel.load() is async after the v2.5 ScarfCore
        // promotion. Wrap in a Task here so the existing onAppear
        // contract (fire-and-forget) keeps working without making
        // the Mac UI care about the new isolation.
        .onAppear {
            let essential = capabilitiesStore?.capabilities.hasEssentialHermesAgentSkill ?? false
            Task { await viewModel.load(essentialHermesAgentSkill: essential) }
        }
        // The store's `hermes --version` probe is async, so `onAppear` can
        // (and on a cold launch usually does) read `false` before the real
        // answer arrives. Re-run the load when it flips, or the pane spends
        // the session treating `hermes-agent` as a removable skill on a
        // v0.20.6+ host where it's essential. Mirrors CronView's re-attach.
        .onChange(of: capabilitiesStore?.capabilities.hasEssentialHermesAgentSkill ?? false) { _, essential in
            guard essential else { return }
            Task { await viewModel.load(essentialHermesAgentSkill: true) }
        }
        // v2.5: re-probe `npx` whenever the selected skill changes;
        // only the design-md skill cares about the result, but binding
        // to the selection makes the probe automatic across switches.
        .onChange(of: viewModel.selectedSkill?.name) { _, newName in
            guard newName?.lowercased() == "design-md" else {
                designMdNpxStatus = nil
                return
            }
            designMdNpxStatus = nil
            let svc = SkillPrereqService(context: serverContext)
            Task { @MainActor in
                designMdNpxStatus = await svc.probe(binary: "npx")
            }
        }
        // Snapshot diff: recompute whenever the loaded skill list
        // changes. First-load with no prior snapshot silently primes
        // the snapshot — subsequent changes show the pill.
        .onChange(of: viewModel.totalSkillCount) { _, _ in
            recomputeSnapshotDiff()
        }
        .task {
            recomputeSnapshotDiff()
        }
        .sheet(isPresented: $showInstallFromURLSheet) {
            InstallFromURLSheet(viewModel: viewModel)
        }
    }

    /// Snapshot service scoped to this server AND its selected Hermes
    /// profile (#120). The profile is derived from `paths.home`: a server
    /// whose home points at `<root>/profiles/<name>` keys its baseline per
    /// profile; a local/root home yields a nil profile → the unchanged
    /// per-server key. Without this, switching profiles would diff one
    /// profile's skills against another's baseline ("What's New" lies).
    private var snapshotService: SkillSnapshotService {
        SkillSnapshotService(
            serverID: serverContext.id,
            profile: HermesProfileScope.profileName(forHome: serverContext.paths.home)
        )
    }

    /// Compute the snapshot diff against the active server's last-seen
    /// state. On a first-ever load (empty snapshot) we silently mark
    /// the current set as seen so the next load shows real deltas.
    private func recomputeSnapshotDiff() {
        let allSkills = viewModel.categories.flatMap(\.skills)
        let svc = snapshotService
        let diff = svc.diff(against: allSkills)
        if diff.previousSnapshotEmpty {
            // Silent prime — don't show the pill; just record what
            // we've seen so future diffs are honest.
            svc.markSeen(allSkills)
            snapshotDiff = nil
        } else {
            snapshotDiff = diff
        }
    }

    /// Tappable pill rendering "2 new, 4 updated since you last looked".
    /// Tap → mark current set as seen + dismiss the pill.
    private func whatsNewPill(diff: SkillSnapshotDiff) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "sparkles")
                .foregroundStyle(.tint)
            Text(diff.label)
                .font(.callout)
            Spacer()
            Button("Mark as seen") {
                snapshotService.markSeen(viewModel.categories.flatMap(\.skills))
                snapshotDiff = nil
            }
            .controlSize(.small)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.tint.opacity(0.1))
    }

    private var modePicker: some View {
        HStack {
            // A `.pickerStyle(.segmented)` Picker's selection is not
            // drivable by XCUITest on macOS (segments surface as
            // RadioButtons whose click never moves the binding — see the
            // XCUITest input/click reliability memory note), so this uses
            // the same button-strip pattern as SettingsView.tabStrip.
            ScarfTabStrip(
                tabs: visibleTabs,
                selection: $currentTab,
                identifierPrefix: "skills.tab"
            )
            .fixedSize(horizontal: true, vertical: false)
            Spacer()
            if let msg = viewModel.hubMessage {
                Label(msg, systemImage: "info.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if viewModel.isHubLoading {
                ProgressView().controlSize(.small)
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
    }

    // MARK: - Installed

    private var installedContent: some View {
        HSplitView {
            skillsList
                .frame(minWidth: 250, idealWidth: 300)
            skillDetail
                .frame(minWidth: 400)
        }
        .searchable(text: $viewModel.searchText, prompt: "Filter skills...")
    }

    private var skillsList: some View {
        List(selection: Binding(
            get: { viewModel.selectedSkill?.id },
            set: { id in
                if let id {
                    for category in viewModel.filteredCategories {
                        if let skill = category.skills.first(where: { $0.id == id }) {
                            // PERF H1: the guarded read now runs on a
                            // detached task, so the selection action
                            // returns immediately.
                            Task { await viewModel.selectSkill(skill) }
                            return
                        }
                    }
                }
                viewModel.clearSelection()
            }
        )) {
            ForEach(viewModel.filteredCategories) { category in
                // Flat skills (`skills/<name>/`, the hub default) have no
                // category folder; give their group a heading anyway.
                Section(category.name.isEmpty ? String(localized: "Uncategorized") : category.name) {
                    ForEach(category.skills) { skill in
                        skillRow(skill)
                            .tag(skill.id)
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .overlay { installedListPlaceholder }
    }

    /// What the Installed list says while it has no rows. The scan waits for
    /// the `hermes --version` probe (up to 35.5 s on a slow or failing host,
    /// `HermesVersionCache`), and a blank pane for that long read as "no
    /// skills" — to a person, and to the UI gate on 2026-12-06.
    @ViewBuilder
    private var installedListPlaceholder: some View {
        if viewModel.filteredCategories.isEmpty {
            if viewModel.isLoading || !viewModel.hasLoaded {
                ProgressView("Loading skills…")
                    .controlSize(.small)
                    .accessibilityIdentifier("skills.loading")
            } else if !viewModel.searchText.isEmpty {
                ContentUnavailableView.search(text: viewModel.searchText)
            } else if viewModel.couldNotReadHome {
                // Not "no skills": the Hermes home itself was not visible
                // (server unreachable, or no Hermes home there).
                ContentUnavailableView(
                    "Couldn't Read Skills",
                    systemImage: "exclamationmark.triangle",
                    description: Text("Scarf could not find the Hermes home on this server.")
                )
                .accessibilityIdentifier("skills.unreadable")
            } else {
                ContentUnavailableView(
                    "No Skills Installed",
                    systemImage: "lightbulb",
                    description: Text("Skills you install appear here.")
                )
                .accessibilityIdentifier("skills.empty")
            }
        }
    }

    /// Sidebar row with enabled/disabled visual state + pin badge.
    /// Disabled skills render at .secondary opacity so the user can see
    /// they exist but Hermes won't load them.
    @ViewBuilder
    private func skillRow(_ skill: HermesSkill) -> some View {
        HStack(spacing: 4) {
            Image(systemName: "lightbulb")
                .frame(width: 14)
                .foregroundStyle(skill.enabled ? .primary : .secondary)
            Text(skill.name)
                .foregroundStyle(skill.enabled ? .primary : .secondary)
                .strikethrough(!skill.enabled, color: .secondary)
            Spacer(minLength: 0)
            if skill.pinned {
                Image(systemName: "pin.fill")
                    .font(.system(size: 9))
                    .foregroundStyle(ScarfColor.accent)
                    .help("Pinned by curator")
            }
            if viewModel.lockedSkillNames.contains(skill.name) {
                Image(systemName: "lock.fill")
                    .font(.system(size: 9))
                    .foregroundStyle(ScarfColor.foregroundMuted)
                    .help("Locked — the agent can't change this skill")
            }
            if !skill.enabled {
                Text("OFF")
                    .scarfStyle(.captionUppercase)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(ScarfColor.backgroundTertiary)
                    .clipShape(RoundedRectangle(cornerRadius: 3))
                    .foregroundStyle(ScarfColor.foregroundMuted)
                    .help("Disabled in skills.disabled — Hermes won't load this one")
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(skillRowLabel(skill))
        // Keyed on the skill NAME, not the id: the id is a filesystem
        // path on some hosts, and the name is what a journey knows
        // ("openhue" from the fixture).
        .accessibilityIdentifier("skills.row.\(skill.name)")
    }

    /// Spoken row label: skill name first, then the state the icons and
    /// badge carry visually (pinned, disabled).
    private func skillRowLabel(_ skill: HermesSkill) -> String {
        var parts = [skill.name]
        if skill.pinned { parts.append(String(localized: "pinned")) }
        if viewModel.lockedSkillNames.contains(skill.name) { parts.append(String(localized: "locked")) }
        if !skill.enabled { parts.append(String(localized: "disabled")) }
        return parts.joined(separator: ", ")
    }

    @ViewBuilder
    private var skillDetail: some View {
        if let skill = viewModel.selectedSkill {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text(skill.name)
                        .font(.title2.bold())
                    HStack {
                        if !skill.category.isEmpty {
                            Label(skill.category, systemImage: "folder")
                        }
                        Label("\(skill.files.count) files", systemImage: "doc")
                        if !skill.requiredConfig.isEmpty {
                            Label("^[\(skill.requiredConfig.count) setting](inflect: true)", systemImage: "gearshape")
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    if capabilitiesStore?.capabilities.hasCuratorLock ?? false {
                        skillLockRow(skill)
                    }
                    RefreshPromptsHint(context: viewModel.context, isVisible: viewModel.contentSaveCount > 0)
                        .id(viewModel.contentSaveCount)
                    if !viewModel.missingConfig.isEmpty {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.triangle")
                            VStack(alignment: .leading, spacing: 2) {
                                // Hermes stores skill settings under
                                // `skills.config.<key>` (hermes_cli/config.py:897-899).
                                Text("Settings not set in config.yaml:")
                                    .font(.caption.bold())
                                Text(viewModel.missingConfig.map { "skills.config.\($0)" }.joined(separator: ", "))
                                    .font(.caption.monospaced())
                            }
                        }
                        .foregroundStyle(ScarfColor.warning)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(ScarfColor.warningTint.opacity(0.56))
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                    }
                    // v2.5 Spotify auth affordance — only when this skill
                    // is the spotify one. We don't probe auth.json here
                    // (transport read is async); the button always shows
                    // and the sheet itself handles the "already signed in?"
                    // case (token present → succeeds immediately on retry).
                    if skill.name.lowercased() == "spotify" {
                        spotifyAuthRow
                    }
                    // v2.5 design-md prereq surface. The skill needs
                    // `npx` (Node.js 18+) on the host; show a yellow
                    // banner with an install hint when it's missing.
                    if skill.name.lowercased() == "design-md",
                       case .missing(let hint) = designMdNpxStatus {
                        designMdNpxBanner(hint: hint)
                    }
                    // v0.13 `[[as_document]]` directive — informational
                    // only. Rendered when the skill body contains the
                    // marker AND the host advertises Google Chat support
                    // (cheap proxy: the directive shipped in v0.13
                    // alongside Google Chat — see WS-5 plan §Q5/Q6).
                    if (capabilitiesStore?.capabilities.hasGoogleChatPlatform ?? false),
                       skillContentMentionsAsDocument {
                        asDocumentInfoRow
                    }

                    // v2.5 SKILL.md frontmatter chips. Render only the
                    // sections that are populated — old skills without
                    // this metadata show no extra rows.
                    if let tools = skill.allowedTools, !tools.isEmpty {
                        skillChipSection(title: "Allowed tools", items: tools)
                    }
                    if let related = skill.relatedSkills, !related.isEmpty {
                        skillChipSection(title: "Related skills", items: related)
                    }
                    if let deps = skill.dependencies, !deps.isEmpty {
                        skillChipSection(title: "Dependencies", items: deps)
                    }
                    Divider()
                    if !skill.files.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Files")
                                .font(.caption.bold())
                                .foregroundStyle(.secondary)
                            ForEach(skill.files, id: \.self) { file in
                                Button {
                                    Task { await viewModel.selectFile(file) }
                                } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: viewModel.selectedFileName == file ? "doc.fill" : "doc")
                                            .font(.caption)
                                        Text(file)
                                            .font(.caption.monospaced())
                                    }
                                    .foregroundStyle(viewModel.selectedFileName == file ? .primary : .secondary)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    // The guarded read runs on a detached task (GW-F6), which
                    // over SSH is several timeout-bounded spawns. Without this
                    // the viewer was a blank pane with a greyed-out Edit and
                    // nothing saying why — indistinguishable from "read and
                    // refused", which is the state the row below describes.
                    if viewModel.isLoadingContent {
                        Divider()
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text(String(localized: "Reading file…"))
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(
                            Text(String(localized: "Reading the selected skill file"))
                        )
                    }
                    if let contentError = viewModel.contentError {
                        Divider()
                        // `Label(someStringVariable, systemImage:)` binds the
                        // StringProtocol overload, which is never extracted
                        // for translation. The reason text is already
                        // localized where it is built; the explicit `Text`
                        // keeps the door open for one that isn't.
                        Label {
                            Text(contentError)
                                .fixedSize(horizontal: false, vertical: true)
                        } icon: {
                            Image(systemName: "exclamationmark.triangle")
                        }
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("Skill file problem: \(contentError)")
                    }
                    // AX M1: the action row used to be gated on non-empty
                    // content, so in the ONE case the disabled Edit exists
                    // for — a file the guarded reader refused, leaving
                    // `skillContent` empty — the row was hidden and the
                    // `.disabled` below was dead code for its own case.
                    // Now the row renders whenever a file is selected and
                    // something is known about it, and the notice above
                    // explains the greyed-out Edit.
                    if !viewModel.skillContent.isEmpty || viewModel.contentError != nil {
                        Divider()
                        HStack {
                            Spacer()
                            Button("Edit") { viewModel.startEditing() }
                                .disabled(!viewModel.canEditSelectedFile)
                                .controlSize(.small)
                                .accessibilityHint(
                                    viewModel.canEditSelectedFile
                                        ? Text("")
                                        : Text("Editing is off because this file couldn’t be read.")
                                )
                            Button("Uninstall", role: .destructive) {
                                // The CLI's positional is the BARE skill
                                // name; `skill.id` is the path below skills/,
                                // which `skills uninstall` rejects — and it
                                // rejects with exit 0 (t-ec6d2e6d).
                                viewModel.uninstallHubSkill(skill)
                            }
                            .controlSize(.small)
                            .accessibilityIdentifier("skills.detail.uninstall")
                        }
                        if viewModel.isMarkdownFile {
                            MarkdownContentView(content: viewModel.skillContent)
                        } else {
                            Text(viewModel.skillContent)
                                .font(.system(.body, design: .monospaced))
                                .textSelection(.enabled)
                        }
                    }
                }
                .padding()
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            .sheet(isPresented: $viewModel.isEditing) {
                skillEditorSheet
            }
            .sheet(isPresented: $showSpotifySignIn) {
                SpotifySignInSheet(onSignedIn: {
                    // No state to refresh in this view yet — chat picks
                    // up the new token on next session start. Keep the
                    // hook so a future "auth status" indicator can rebind.
                })
            }
        } else {
            ContentUnavailableView("Select a Skill", systemImage: "lightbulb", description: Text("Choose a skill from the list"))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// v0.22.6+ content lock (`hermes curator lock|unlock`). State comes
    /// from `skills/.usage.json`'s `locked` field, re-read after each toggle.
    @ViewBuilder
    private func skillLockRow(_ skill: HermesSkill) -> some View {
        let isLocked = viewModel.lockedSkillNames.contains(skill.name)
        let busy = viewModel.lockInFlight == skill.name
        HStack(spacing: 8) {
            Toggle(isOn: Binding(
                get: { isLocked },
                set: { newValue in Task { await viewModel.setLocked(skill, locked: newValue) } }
            )) {
                Label("Locked against agent edits", systemImage: isLocked ? "lock.fill" : "lock.open")
                    .font(.caption)
            }
            .toggleStyle(.switch)
            .controlSize(.mini)
            .disabled(viewModel.lockInFlight != nil)
            .help("When locked, skill_manage, write_file, patch and terminal refuse to change this skill; you can still edit it yourself.")
            .accessibilityIdentifier("skills.detail.lock")
            if busy { ProgressView().controlSize(.small) }
            if let msg = viewModel.lockMessage {
                Text(msg)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// Render a labelled chip row for v2.5 SKILL.md frontmatter
    /// sections (allowed_tools, related_skills, dependencies). Items
    /// flow horizontally with wrapping; the row hides itself when
    /// there's nothing to show (caller already gates on `!isEmpty`).
    private func skillChipSection(title: String, items: [String]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption.bold())
                .foregroundStyle(.secondary)
            HStack(spacing: 4) {
                ForEach(items, id: \.self) { item in
                    Text(item)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.secondary.opacity(0.12), in: Capsule())
                }
            }
        }
    }

    /// Returns true when the loaded skill body contains the v0.13
    /// `[[as_document]]` directive. Substring scan over `skillContent`
    /// — `[[as_document]]` is a literal token Hermes pattern-matches at
    /// runtime, not a frontmatter key, so the body is the right place
    /// to look. // TODO(WS-5-Q6): if Hermes ever moves the directive
    /// into frontmatter, switch to `SkillFrontmatterParser` instead.
    private var skillContentMentionsAsDocument: Bool {
        viewModel.skillContent.contains("[[as_document]]")
    }

    /// Compact informational row about the `[[as_document]]` directive.
    /// Does not block any action — it's a label so users understand why
    /// images in the skill might land as document attachments on certain
    /// platforms (Google Chat, Microsoft Teams) rather than inline.
    private var asDocumentInfoRow: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "doc.badge.gearshape")
                .foregroundStyle(ScarfColor.info)
            VStack(alignment: .leading, spacing: 2) {
                Text("Document-attachment directive present (v0.13+)")
                    .font(.caption.bold())
                Text("Media in this skill marked with `[[as_document]]` is sent as document attachments instead of inline images on platforms that distinguish (Google Chat, Microsoft Teams).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ScarfColor.infoTint.opacity(0.5))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    /// Yellow banner surfaced on the design-md skill detail when the
    /// host's `npx` probe came back missing. Reuses the same color
    /// language as the missing-config banner.
    private func designMdNpxBanner(hint: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle")
            VStack(alignment: .leading, spacing: 2) {
                Text("`npx` not found on the Hermes host.")
                    .font(.caption.bold())
                Text(hint)
                    .font(.caption)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .foregroundStyle(ScarfColor.warning)
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ScarfColor.warningTint.opacity(0.56))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    /// Renders the v2.5 Spotify auth row when the user has the
    /// `spotify` skill selected. Tapping opens `SpotifySignInSheet`
    /// which drives `hermes auth spotify` end-to-end in-app.
    private var spotifyAuthRow: some View {
        HStack(spacing: 10) {
            Image(systemName: "music.note")
                .foregroundStyle(ScarfColor.success)
            VStack(alignment: .leading, spacing: 2) {
                Text("Sign in to Spotify")
                    .font(.callout.weight(.medium))
                Text("Authorise Hermes to control playback, search, and library actions.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Sign In") { showSpotifySignIn = true }
                .buttonStyle(ScarfPrimaryButton())
                .controlSize(.small)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ScarfColor.successTint.opacity(0.62))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private var skillEditorSheet: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Edit \(viewModel.selectedFileName ?? "File")")
                    .font(.headline)
                Spacer()
                Button("Cancel") { viewModel.cancelEditing() }
                Button("Save") { Task { await viewModel.saveEdit() } }
                    .buttonStyle(ScarfPrimaryButton())
                    .disabled(viewModel.isSavingContent)
            }
            .padding()
            Divider()
            HSplitView {
                TextEditor(text: $viewModel.editText)
                    .font(.system(.body, design: .monospaced))
                    .padding(8)
                if viewModel.isMarkdownFile {
                    ScrollView {
                        MarkdownContentView(content: viewModel.editText)
                            .padding()
                            .frame(maxWidth: .infinity, alignment: .topLeading)
                    }
                }
            }
        }
        .frame(minWidth: 800, minHeight: 500)
    }

    // MARK: - Hub

    private var hubContent: some View {
        VStack(spacing: 0) {
            hubToolbar
            Divider()
            if viewModel.hubResults.isEmpty {
                ContentUnavailableView(
                    "Browse the Hub",
                    systemImage: "books.vertical",
                    // v1.1.0 no longer searches skills.sh (`hermes_cli/subcommands/skills.py:22-26`).
                    description: (capabilitiesStore?.capabilities.hasSkillsSHClawHubUnsearched ?? false)
                        ? Text("Search or browse skills published to registries like GitHub, well-known endpoints, and the official hub.")
                        : Text("Search or browse skills published to registries like skills.sh, GitHub, and the official hub.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 1) {
                        ForEach(viewModel.hubResults) { hub in
                            hubRow(hub)
                        }
                    }
                    .padding()
                }
            }
        }
    }

    private var hubToolbar: some View {
        HStack(spacing: 8) {
            TextField("Search registries", text: $viewModel.hubQuery)
                .accessibilityLabel("Search registries")
                .textFieldStyle(.roundedBorder)
                .onSubmit { viewModel.searchHub() }
            Picker("Source", selection: $viewModel.hubSource) {
                ForEach(viewModel.hubSources, id: \.self) { src in
                    Text(src).tag(src)
                }
            }
            .frame(maxWidth: 160)
            Button("Search") { viewModel.searchHub() }
                .controlSize(.small)
            Button("Browse") { viewModel.browseHub() }
                .controlSize(.small)
                .accessibilityIdentifier("skills.hub.browse")
        }
        .padding()
    }

    /// Spoken row label for a hub search result: name, registry it came
    /// from, the fully-qualified identifier used to install it, then the
    /// description. The description is part of the label because
    /// `.combine` collapses the row into a single element — leaving it
    /// out would make it unreachable to VoiceOver.
    private func hubRowLabel(_ hub: HermesHubSkill) -> String {
        var parts = [hub.name]
        if !hub.source.isEmpty { parts.append(String(localized: "from \(hub.source)")) }
        parts.append(hub.identifier)
        if !hub.description.isEmpty { parts.append(hub.description) }
        return parts.joined(separator: ", ")
    }

    private func hubRow(_ hub: HermesHubSkill) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "books.vertical")
                .foregroundStyle(.blue)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(hub.name)
                        .font(.system(.body, design: .monospaced, weight: .medium))
                    if !hub.source.isEmpty {
                        Text(hub.source)
                            .font(.caption2.bold())
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(.quaternary)
                            .clipShape(Capsule())
                    }
                }
                Text(hub.identifier)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                if !hub.description.isEmpty {
                    Text(hub.description)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(hubRowLabel(hub))
            Spacer()
            Button {
                viewModel.installHubSkill(hub)
            } label: {
                Label("Install", systemImage: "arrow.down.to.line")
            }
            .controlSize(.small)
            .accessibilityLabel("Install \(hub.name)")
            .accessibilityIdentifier("skills.hub.install.\(hub.name)")
            .disabled(viewModel.isHubLoading)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.quaternary.opacity(0.3))
    }

    // MARK: - Bundles

    /// v0.15 skill-bundles surface. Read-only list of the bundle YAMLs
    /// found in `~/.hermes/skill-bundles/`. Each card shows the bundle
    /// name, optional description, the member-skill chip row, and the
    /// `/<slug>` command that invokes it.
    private var bundlesContent: some View {
        Group {
            if viewModel.bundles.isEmpty {
                ContentUnavailableView(
                    "No Skill Bundles",
                    systemImage: "square.stack.3d.up",
                    description: Text("Bundles group several skills under one `/<name>` command. Create them with `hermes bundles create`; they live in ~/.hermes/skill-bundles/.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: ScarfSpace.s3) {
                        ForEach(viewModel.bundles) { bundle in
                            bundleCard(bundle)
                        }
                    }
                    .padding(ScarfSpace.s4)
                }
            }
        }
    }

    private func bundleCard(_ bundle: HermesSkillBundle) -> some View {
        ScarfCard {
            VStack(alignment: .leading, spacing: ScarfSpace.s2) {
                HStack(spacing: ScarfSpace.s2) {
                    Image(systemName: "square.stack.3d.up.fill")
                        .foregroundStyle(ScarfColor.accent)
                    Text(bundle.name)
                        .scarfStyle(.headline)
                    Spacer(minLength: 0)
                    ScarfBadge("/\(bundle.slug)", kind: .brand)
                }
                if let description = bundle.description, !description.isEmpty {
                    Text(description)
                        .scarfStyle(.body)
                        .foregroundStyle(ScarfColor.foregroundMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !bundle.skills.isEmpty {
                    VStack(alignment: .leading, spacing: ScarfSpace.s1) {
                        Text("\(bundle.skills.count) skill\(bundle.skills.count == 1 ? "" : "s")")
                            .scarfStyle(.captionUppercase)
                            .foregroundStyle(ScarfColor.foregroundFaint)
                        BundleChipFlowLayout(spacing: ScarfSpace.s1) {
                            ForEach(bundle.skills, id: \.self) { skill in
                                Text(skill)
                                    .scarfStyle(.caption)
                                    .foregroundStyle(ScarfColor.foregroundMuted)
                                    .padding(.horizontal, ScarfSpace.s2)
                                    .padding(.vertical, 2)
                                    .background(ScarfColor.backgroundTertiary, in: Capsule())
                            }
                        }
                    }
                }
                if let instruction = bundle.instruction, !instruction.isEmpty {
                    VStack(alignment: .leading, spacing: ScarfSpace.s1) {
                        Text("Instruction")
                            .scarfStyle(.captionUppercase)
                            .foregroundStyle(ScarfColor.foregroundFaint)
                        Text(instruction)
                            .scarfStyle(.caption)
                            .foregroundStyle(ScarfColor.foregroundMuted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: - Updates

    private var updatesContent: some View {
        VStack(spacing: 0) {
            HStack {
                Button("Check for Updates") { viewModel.checkForUpdates() }
                    .controlSize(.small)
                if !viewModel.updates.isEmpty {
                    Button("Update All") { viewModel.updateAll() }
                        .controlSize(.small)
                        .buttonStyle(ScarfPrimaryButton())
                }
                Spacer()
            }
            .padding()
            Divider()
            // Hermes v0.20.4+ leaves locally-edited skills alone. Empty
            // on older hosts (they never skip), so this section is
            // invisible there and the tab renders exactly as before.
            if !viewModel.skippedLocalEdits.isEmpty {
                keptLocalEditsSection
                Divider()
            }
            // Rows `skills check` returned as orphaned / unavailable /
            // invalid_install. "Update All" cannot act on any of them, so
            // they are listed as faults rather than counted as updates.
            if !viewModel.updateFaults.isEmpty {
                updateFaultsSection
                Divider()
            }
            if viewModel.updates.isEmpty {
                ContentUnavailableView(
                    "No Updates",
                    systemImage: "checkmark.circle",
                    description: Text("All installed hub skills are up to date.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 1) {
                        ForEach(viewModel.updates) { update in
                            HStack {
                                Image(systemName: "arrow.triangle.2.circlepath")
                                    .foregroundStyle(.orange)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(update.identifier)
                                        .font(.system(.body, design: .monospaced, weight: .medium))
                                    // Hermes compares CONTENT HASHES, not
                                    // versions (`bundle_content_hash`), so
                                    // there is no "1.0 → 1.1" to render. The
                                    // source registry is what it does report.
                                    Text(update.source)
                                        .font(.caption.monospaced())
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                            }
                            .accessibilityElement(children: .combine)
                            .accessibilityLabel(
                                "\(update.identifier), update available from \(update.source)"
                            )
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(.quaternary.opacity(0.3))
                        }
                    }
                    .padding()
                }
            }
        }
    }

    /// Skills whose `skills check` row reported a fault the user has to fix
    /// by hand: a missing install directory, an unreachable registry, or an
    /// unresolvable recorded path. Each carries Hermes's own remedy.
    private var updateFaultsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(
                "\(viewModel.updateFaults.count) skill(s) could not be checked",
                systemImage: "exclamationmark.triangle"
            )
            .font(.subheadline.weight(.medium))
            .foregroundStyle(.orange)
            ForEach(viewModel.updateFaults) { fault in
                VStack(alignment: .leading, spacing: 2) {
                    Text(fault.identifier)
                        .font(.system(.body, design: .monospaced))
                    if let detail = fault.status.faultDescription {
                        Text(detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    /// Skills the last "Update All" deliberately did not touch because
    /// the user has edited them on disk. The per-skill override re-runs
    /// `skills update <name> --force` for that one skill only — it is
    /// destructive, so it's never applied in bulk and only appears on
    /// hosts that understand `--force` in this sense (v0.20.4+).
    private var keptLocalEditsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(
                "\(viewModel.skippedLocalEdits.count) skill(s) kept your local edits",
                systemImage: "pencil.and.outline"
            )
            .font(.subheadline.weight(.medium))
            .foregroundStyle(.orange)
            ForEach(viewModel.skippedLocalEdits, id: \.self) { name in
                HStack {
                    Text(name)
                        .font(.system(.body, design: .monospaced))
                        .accessibilityLabel("\(name), local edits kept")
                    Spacer()
                    if capabilitiesStore?.capabilities.hasSkillsUpdateForce ?? false {
                        Button("Update anyway…") {
                            forceUpdateTarget = name
                        }
                        .controlSize(.small)
                        .accessibilityLabel("Update \(name) anyway, discarding local edits")
                    }
                }
            }
            Text("Updating these would overwrite your edits, so Hermes skipped them.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .alert(
            "Discard local edits to \(forceUpdateTarget ?? "")?",
            isPresented: Binding(
                get: { forceUpdateTarget != nil },
                set: { if !$0 { forceUpdateTarget = nil } }
            )
        ) {
            Button("Cancel", role: .cancel) { forceUpdateTarget = nil }
            Button("Update & Discard", role: .destructive) {
                if let name = forceUpdateTarget {
                    viewModel.forceUpdateSkill(name)
                }
                forceUpdateTarget = nil
            }
        } message: {
            Text("The upstream version will replace your edited copy. This can't be undone.")
        }
    }
}

/// Wrapping chip layout for a bundle's member-skill list. Custom layout
/// keeps the wrap behaviour predictable across window widths without a
/// fixed-column `LazyVGrid`. Mirrors the `FlowLayout` used by CuratorView
/// (scoped privately there; copied here to avoid a cross-feature import).
private struct BundleChipFlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x + size.width > maxWidth {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: maxWidth, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}
