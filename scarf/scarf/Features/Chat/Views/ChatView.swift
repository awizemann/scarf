import SwiftUI
import ScarfDesign
import ScarfCore

struct ChatView: View {
    @Environment(ChatViewModel.self) private var viewModel
    @Environment(HermesFileWatcher.self) private var fileWatcher
    @Environment(AppCoordinator.self) private var coordinator
    /// Capabilities store for the active server (injected on
    /// `ContextBoundRoot`). Forwarded into `ChatViewModel` so the
    /// rich-chat slash menu can gate v0.13 surfaces (`/goal`, `/queue`,
    /// `/steer` on idle). Nil during harness scenarios; treated the
    /// same as `.empty` capabilities.
    @Environment(\.hermesCapabilities) private var capabilitiesStore
    @State private var showErrorDetails = false

    /// Side-pane visibility toggles (issue #58). Drive the new
    /// sidebar.left / sidebar.right toolbar buttons; `RichChatView.body`
    /// reads the same `@AppStorage` keys and conditionally renders the
    /// panes with a slide animation.
    @AppStorage(ChatDensityKeys.showSessionsList)
    private var showSessionsList: Bool = true
    @AppStorage(ChatDensityKeys.showInspector)
    private var showInspector: Bool = true

    var body: some View {
        // ScarfMon body-evaluation counter — tracks how many times
        // SwiftUI re-evaluates this view per second during streaming.
        // High counts here usually mean state is fanning out further
        // than necessary; pair with `mac.RichMessageBubble.body` to
        // see whether the churn lives in the parent or the bubbles.
        let _: Void = ScarfMon.event(.chatRender, "mac.ChatView.body")
        @Bindable var vm = viewModel
        @Bindable var coord = coordinator
        VStack(spacing: 0) {
            toolbar
            Divider()
            parkedKickoffBanner
            errorBanner
            chatArea
        }
        // Clamp the outer VStack to the detail column's offered
        // space. Without this, the chat area's intrinsic height (a
        // RichChatView whose message list grows with content) can
        // bubble up through NavigationSplitView's detail slot and
        // push the whole window past the screen. Same pattern as
        // the Sessions tab fix in the v2.3 branch.
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // v2.3: reflect the active Scarf project in the nav title
        // so the user can see at a glance that the chat is scoped
        // (complements the folder chip in SessionInfoBar). Falls
        // back to the plain "Chat" label for global chats.
        .navigationTitle(
            viewModel.currentProjectName.map { "Chat · \($0)" } ?? "Chat"
        )
        // Forward the env-injected capabilities store into the chat VM
        // on every refresh tick so the rich-chat slash menu picks up
        // v0.13 surfaces the moment the host advertises them. The id
        // value is the capabilities-line string — a stable identity
        // that flips exactly when the detector fires. Nil store ↔
        // `.empty` capabilities, which is what the VM defaults to.
        .task(id: capabilitiesStore?.capabilities.versionLine ?? "") {
            viewModel.attachCapabilitiesStore(capabilitiesStore)
        }
        .task {
            await viewModel.loadRecentSessions()
            viewModel.refreshCredentialPreflight()
            viewModel.refreshConfigDiagnostics()
            // Surface the `/scarf-*` global slash commands in the chat
            // input's menu BEFORE the user opens a session. Without this
            // the menu collapses to `/new` + greyed agent commands at
            // cold launch, which was the original "slash commands not
            // loading" complaint. Same loader fires again at session
            // start so any version bump applied this launch lands.
            viewModel.richChatViewModel.loadGlobalScopedCommands()
            // Cold-launch handoff: a project's "New Chat", a session row
            // or the Dashboard's New Session asked for this before ChatView
            // had a chance to render. The onChanges below handle the live
            // case.
            viewModel.consumePendingOpen(from: coordinator)
        }
        .onChange(of: fileWatcher.lastChangeDate) {
            // Debounced rather than immediate. During an active ACP
            // message stream the watcher fires many times per second
            // (every persisted message bumps `state.db-wal`'s mtime);
            // an unconditional reload on each tick caused the chat
            // sidebar to visibly flicker as `recentSessions` was
            // reassigned over and over with the same data. The
            // debounced helper coalesces bursts into one trailing
            // fetch ~500 ms after the last tick. New sessions still
            // appear immediately because the create/resume paths
            // call `loadRecentSessions()` synchronously themselves.
            viewModel.scheduleSessionsRefresh()
            // Debounced + off-main (see `scheduleCredentialPreflightRefresh`):
            // keeps the missing-credential banner live on an external `.env`
            // edit without the per-message, on-main read that caused the
            // gh#102 typing-lag.
            viewModel.scheduleCredentialPreflightRefresh()
        }
        // Live handoffs, drained in one place. A project's "New Chat" sets
        // `pendingProjectChat` (the wizard and Upgrade Project add
        // `pendingInitialPrompt`, the kickoff the agent gets without the
        // user typing one); the Projects Sessions tab sets
        // `selectedSessionId`; the Dashboard sets `pendingNewChat`.
        // ChatViewModel.resumeSession recovers a session's project from the
        // attribution sidecar and threads it through startACPSession, so the
        // respawned `hermes acp` gets the project cwd (AGENTS.md + tool dirs)
        // and the header chip — not just the chip. t-24594c4a.
        .onChange(of: coord.pendingProjectChat) { _, _ in
            viewModel.consumePendingOpen(from: coordinator)
        }
        .onChange(of: coord.selectedSessionId) { _, _ in
            viewModel.consumePendingOpen(from: coordinator)
        }
        .onChange(of: coord.pendingNewChat) { _, _ in
            viewModel.consumePendingOpen(from: coordinator)
        }
    }

    /// A kickoff prompt the budget dialog's Wait kept: it stays offered until
    /// the user opens it (the dialog asks again if every chat is still in
    /// use) or discards it.
    @ViewBuilder
    private var parkedKickoffBanner: some View {
        if let kickoff = viewModel.parkedKickoffs.first {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "clock")
                    .foregroundStyle(ScarfColor.warning)
                VStack(alignment: .leading, spacing: 2) {
                    if let project = viewModel.projectName(forKickoff: kickoff) {
                        Text("The first message for \(project) hasn't been sent")
                            .font(.callout)
                    } else {
                        Text("A first message hasn't been sent")
                            .font(.callout)
                    }
                    Text("It's waiting for a free chat on \(viewModel.context.displayName). Open it when a chat has finished.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Open Now") { viewModel.openParkedKickoff(kickoff) }
                    .buttonStyle(ScarfPrimaryButton())
                    .controlSize(.small)
                Button("Discard") { viewModel.discardParkedKickoff(kickoff) }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
            .padding(10)
            .background(ScarfColor.warningTint.opacity(0.44))
            .overlay(
                Rectangle()
                    .fill(ScarfColor.warningHue.opacity(0.25))
                    .frame(height: 1),
                alignment: .bottom
            )
        }
    }

    /// Banner rendered between the toolbar and the chat area when either
    /// Status string surfaced in the toolbar pill. When the agent's
    /// thought stream is in flight without any visible message bytes
    /// (Hermes reasoning models routinely take 3–8 s here), promote
    /// the generic "Agent working..." to "Thinking…" so the user
    /// sees the model is reasoning rather than stalled. v2.7.
    private var displayedStatus: String {
        if viewModel.richChatViewModel.isStreamingThoughtsOnly {
            return "Thinking…"
        }
        // v2.8 — promote the otherwise-ready status to a more honest
        // "Loading tool details…" while the two-phase loader's
        // background hydration is still pulling tool_calls JSON and
        // tool result rows. The bare conversation transcript is
        // already on screen; this just tells the user that the
        // missing tool cards / result bodies are on their way.
        if viewModel.richChatViewModel.isHydratingTools {
            return "Loading tool details…"
        }
        return viewModel.acpStatus.isEmpty ? "Active" : viewModel.acpStatus
    }

    /// (a) a preflight credential check failed, or (b) the ACP subprocess
    /// returned an error we captured. Shows a short hint + expandable raw
    /// details (stderr tail) that the user can copy to the clipboard.
    @ViewBuilder
    private var errorBanner: some View {
        if let err = viewModel.acpError {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(ScarfColor.warning)
                    VStack(alignment: .leading, spacing: 2) {
                        if let hint = viewModel.acpErrorHint {
                            Text(hint)
                                .font(.callout)
                                .textSelection(.enabled)
                        }
                        Text(err)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .lineLimit(showErrorDetails ? nil : 2)
                    }
                    Spacer()
                    if let provider = viewModel.acpErrorOAuthProvider {
                        Button("Re-authenticate") {
                            coordinator.pendingOAuthReauth = provider
                            coordinator.selectedSection = .credentialPools
                        }
                        .buttonStyle(ScarfPrimaryButton())
                        .controlSize(.small)
                        .help("Open Credential Pools and re-authenticate \(provider).")
                    }
                    if !viewModel.richChatViewModel.acpErrorDiscardIDs.isEmpty, viewModel.isACPConnected {
                        Button("Discard Lost Turn") {
                            viewModel.discardLostTurn()
                        }
                        .buttonStyle(ScarfPrimaryButton())
                        .controlSize(.small)
                        .help("Send \(viewModel.richChatViewModel.acpErrorDiscardIDs.map { "/discard \($0)" }.joined(separator: " and ")) so Hermes takes messages in this chat again.")
                    }
                    if viewModel.acpErrorDetails != nil {
                        Button(showErrorDetails ? "Hide details" : "Show details") {
                            showErrorDetails.toggle()
                        }
                        .buttonStyle(.borderless)
                        .controlSize(.small)
                    }
                    Button {
                        let payload = [viewModel.acpErrorHint, err, viewModel.acpErrorDetails]
                            .compactMap { $0 }
                            .joined(separator: "\n\n")
                        let pb = NSPasteboard.general
                        pb.clearContents()
                        pb.setString(payload, forType: .string)
                    } label: {
                        Image(systemName: "doc.on.doc")
                    }
                    .buttonStyle(.borderless)
                    .help("Copy error details")
                }
                if showErrorDetails, let details = viewModel.acpErrorDetails {
                    ScrollView {
                        Text(details)
                            .font(.system(.caption2, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 160)
                    .padding(8)
                    .background(Color(nsColor: .textBackgroundColor))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                }
            }
            .padding(10)
            .background(ScarfColor.warningTint.opacity(0.44))
            .overlay(
                Rectangle()
                    .fill(ScarfColor.warningHue.opacity(0.25))
                    .frame(height: 1),
                alignment: .bottom
            )
        } else if viewModel.missingCredentials && !viewModel.hasActiveProcessInWindow {
            HStack(spacing: 8) {
                Image(systemName: "key.fill")
                    .foregroundStyle(ScarfColor.warning)
                VStack(alignment: .leading, spacing: 2) {
                    Text("No AI provider credentials detected")
                        .font(.callout)
                    Text("Add credentials in **Configure → Credential Pools**, set `ANTHROPIC_API_KEY` (or similar) in `~/.hermes/.env`, or export it in your shell profile, then restart Scarf.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(10)
            .background(ScarfColor.warningTint.opacity(0.44))
            .overlay(
                Rectangle()
                    .fill(ScarfColor.warningHue.opacity(0.25))
                    .frame(height: 1),
                alignment: .bottom
            )
        } else if viewModel.llamaCppBaseURLIgnored && !viewModel.hasActiveProcessInWindow {
            // S06-F2: on Hermes v0.21.1+ provider `llamacpp` ignores
            // model.base_url and only reaches its own managed server (or
            // 127.0.0.1:8080). Offer the switch; never migrate silently.
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(ScarfColor.warning)
                VStack(alignment: .leading, spacing: 4) {
                    Text("llama.cpp server address is ignored")
                        .font(.callout)
                    Text("This version of Hermes ignores `model.base_url` for provider `llamacpp` and only connects to its own llama.cpp server or 127.0.0.1:8080. Switch to a custom endpoint to use the address in config.yaml.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                    Button("Switch to Custom endpoint") {
                        viewModel.switchLlamaCppToCustom()
                    }
                    .buttonStyle(ScarfPrimaryButton())
                    .controlSize(.small)
                    .help("Set model.provider = custom and keep model.base_url and model.default.")
                    .padding(.top, 2)
                }
                Spacer()
            }
            .padding(10)
            .background(ScarfColor.warningTint.opacity(0.44))
            .overlay(
                Rectangle()
                    .fill(ScarfColor.warningHue.opacity(0.25))
                    .frame(height: 1),
                alignment: .bottom
            )
        } else if let provider = viewModel.unroutableProvider, let plugin = viewModel.unroutableProviderNeedsPlugin,
                  !viewModel.hasActiveProcessInWindow {
            // From Hermes v0.22.6 GitHub Copilot is the `github-copilot`
            // plugin, from v1.0.0 Google is `google`; config.yaml still names
            // the provider but the plugin isn't installed
            // (`HermesLeftCorePlugin`). Offer the install instead of the
            // generic "unknown provider" warning.
            PluginRequiredNote(
                pluginID: plugin.pluginID,
                feature: "\(plugin.label) (`model.provider: \(provider)`)"
            )
            .background(ScarfColor.warningTint.opacity(0.44))
        } else if let provider = viewModel.unroutableProvider, !viewModel.hasActiveProcessInWindow {
            // S06-F1: config.yaml names a provider this Hermes can't route
            // (older Scarf pickers offered every models.dev provider).
            // Warn and offer the picker; never rewrite config silently.
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(ScarfColor.warning)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Hermes can't use provider \(provider)")
                        .font(.callout)
                    Text("`model.provider` is `\(provider)`, which this version of Hermes doesn't recognize. Chats will fail with \"Unknown provider\" (or use another provider) until you choose a supported one.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                    Button("Choose model…") {
                        viewModel.chooseModelForUnroutableProvider(provider)
                    }
                    .buttonStyle(ScarfPrimaryButton())
                    .controlSize(.small)
                    .help("Pick a model and provider Hermes supports — Scarf saves both to config.yaml.")
                    .padding(.top, 2)
                }
                Spacer()
            }
            .padding(10)
            .background(ScarfColor.warningTint.opacity(0.44))
            .overlay(
                Rectangle()
                    .fill(ScarfColor.warningHue.opacity(0.25))
                    .frame(height: 1),
                alignment: .bottom
            )
        } else if let mismatch = viewModel.modelProviderMismatch, !viewModel.hasActiveProcessInWindow {
            // Provider/model mismatch — `model.default` carries one
            // provider prefix while `model.provider` names another.
            // Hermes can't reconcile and the chat dies with -32603 at
            // first prompt. v2.8 surfaces a one-click fix for both
            // directions: align provider to the model's prefix
            // (likely the user just authed against `prefixProvider`),
            // or strip the prefix to keep the active provider intact.
            // t-79569a15 adds the third path: open the full model
            // picker and replace both keys with a valid pair.
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(ScarfColor.warning)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Model/provider mismatch in config.yaml")
                        .font(.callout)
                    Text("`model.default` is `\(mismatch.modelDefault)` but `model.provider` is `\(mismatch.activeProvider)`. Chats will fail at first prompt until this is reconciled.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                    if !mismatch.prefixIsKnownProvider {
                        // The prefix isn't a provider Hermes has, so
                        // "Use \(prefix)" would write a nonexistent
                        // provider into config.yaml — offer only the
                        // strip fix and point at the likely intent.
                        Text("`\(mismatch.prefixProvider)` isn't a provider Hermes knows. If this model ID came from an aggregator (e.g. OpenRouter), set `model.provider` to that aggregator instead.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                    HStack(spacing: 6) {
                        if mismatch.prefixIsKnownProvider {
                            Button("Use \(mismatch.prefixProvider)") {
                                viewModel.alignProviderToModelPrefix(mismatch)
                            }
                            .buttonStyle(ScarfPrimaryButton())
                            .controlSize(.small)
                            .help("Set model.provider = \(mismatch.prefixProvider) and model.default = \(mismatch.bareModel).")
                        }
                        Button("Keep \(mismatch.activeProvider)") {
                            viewModel.stripPrefixFromModelDefault(mismatch)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .help("Strip the prefix from model.default, leaving model.provider = \(mismatch.activeProvider).")
                        // The honest escape hatch, offered on EVERY
                        // mismatch (t-79569a15): open the full model
                        // picker and replace both keys with a valid
                        // pair. For an unknown prefix it's the only
                        // constructive action (the align button is
                        // hidden), so it takes the prominent style
                        // there.
                        let choose = Button("Choose model…") {
                            viewModel.chooseModelForMismatch(mismatch)
                        }
                        .controlSize(.small)
                        .help("Pick a model and provider from the full catalog — Scarf saves both to config.yaml.")
                        if mismatch.prefixIsKnownProvider {
                            choose.buttonStyle(.bordered)
                        } else {
                            choose.buttonStyle(ScarfPrimaryButton())
                        }
                    }
                    .padding(.top, 2)
                }
                Spacer()
            }
            .padding(10)
            .background(ScarfColor.warningTint.opacity(0.44))
            .overlay(
                Rectangle()
                    .fill(ScarfColor.warningHue.opacity(0.25))
                    .frame(height: 1),
                alignment: .bottom
            )
        }
    }

    private var toolbar: some View {
        HStack(spacing: 12) {
            Image(systemName: viewModel.displayMode == .terminal ? "terminal" : "bubble.left.and.text.bubble.right")
                .foregroundStyle(.secondary)

            if viewModel.hasActiveProcess {
                Circle()
                    .fill(.green)
                    .frame(width: 6, height: 6)
                // Promote the generic "Agent working..." status to
                // "Thinking…" the moment the thought stream starts
                // arriving without visible message bytes — the user
                // gets a more honest signal that the model is
                // reasoning, not stalled. Falls back to whatever
                // status string the VM has when no thought stream
                // is in flight.
                Text(displayedStatus)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            } else if let error = viewModel.acpError {
                Circle()
                    .fill(.red)
                    .frame(width: 6, height: 6)
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .lineLimit(1)
                    .help(error)
                if let sid = viewModel.reconnectSessionId {
                    Button("Reconnect") {
                        // `origin: error_retry`, not `chat`: this is a retry
                        // of a session that just errored, not a user opening
                        // one from the list.
                        viewModel.resumeSession(sid, origin: .errorRetry)
                    }
                    .font(.caption)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            } else if !viewModel.acpStatus.isEmpty {
                Circle()
                    .fill(.yellow)
                    .frame(width: 6, height: 6)
                Text(viewModel.acpStatus)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            } else {
                Circle()
                    .fill(.secondary)
                    .frame(width: 6, height: 6)
                Text("No active session")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if viewModel.hasActiveProcess && viewModel.displayMode == .terminal {
                voiceControls
            }

            // Side-pane toggles (issue #58). Only meaningful in rich-chat
            // mode where the 3-pane layout exists; terminal mode is a
            // single SwiftTerm view and these would do nothing. Hide
            // them on the terminal side so the toolbar stays uncluttered.
            if viewModel.displayMode == .richChat {
                Button {
                    showSessionsList.toggle()
                } label: {
                    Image(systemName: "sidebar.left")
                        .foregroundStyle(showSessionsList ? Color.accentColor : .secondary)
                }
                .buttonStyle(.borderless)
                .help(showSessionsList ? "Hide sessions list" : "Show sessions list")

                Button {
                    showInspector.toggle()
                } label: {
                    Image(systemName: "sidebar.right")
                        .foregroundStyle(showInspector ? Color.accentColor : .secondary)
                }
                .buttonStyle(.borderless)
                .help(showInspector ? "Hide tool inspector" : "Show tool inspector")
            }

            Picker("View", selection: Bindable(viewModel).displayMode) {
                Image(systemName: "terminal")
                    .help("Terminal")
                    .tag(ChatDisplayMode.terminal)
                Image(systemName: "bubble.left.and.text.bubble.right")
                    .help("Rich Chat")
                    .tag(ChatDisplayMode.richChat)
            }
            .pickerStyle(.segmented)
            .fixedSize()

            if !viewModel.hermesBinaryExists {
                Label("Hermes binary not found", systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            // The session list pane on the left is the canonical home
            // for browsing + resuming sessions and starting new ones.
            // We keep a slim toolbar Menu for the actions that aren't
            // expressed by clicking a row: "Return to Active Session"
            // (scroll back to the live session) and "Continue Last
            // Session" (continue the most-recent without explicit pick).
            Menu {
                if viewModel.hasActiveProcess, let activeId = viewModel.richChatViewModel.sessionId {
                    Button("Return to Active Session (\(activeId.prefix(8))…)") {
                        viewModel.richChatViewModel.requestScrollToBottom()
                    }
                    Divider()
                }
                Button("Continue Last Session") {
                    viewModel.continueLastSession()
                }
            } label: {
                Label("Session", systemImage: "play.circle")
                    .font(.caption)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
        }
        .padding(.horizontal)
        .padding(.vertical, 6)
    }

    private var voiceControls: some View {
        HStack(spacing: 8) {
            Button {
                viewModel.toggleVoice()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: viewModel.voiceEnabled ? "mic.fill" : "mic.slash")
                        .foregroundStyle(viewModel.voiceEnabled ? .green : .secondary)
                    (viewModel.voiceEnabled ? Text("Voice On") : Text("Voice Off"))
                        .font(.caption)
                        .foregroundStyle(viewModel.voiceEnabled ? .primary : .secondary)
                }
            }
            .buttonStyle(.plain)
            .help("Toggle voice mode (/voice)")

            if viewModel.voiceEnabled {
                Button {
                    viewModel.toggleTTS()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: viewModel.ttsEnabled ? "speaker.wave.2.fill" : "speaker.slash")
                            .foregroundStyle(viewModel.ttsEnabled ? .green : .secondary)
                        (viewModel.ttsEnabled ? Text("TTS On") : Text("TTS Off"))
                            .font(.caption)
                            .foregroundStyle(viewModel.ttsEnabled ? .primary : .secondary)
                    }
                }
                .buttonStyle(.plain)
                .help("Toggle text-to-speech (/voice tts)")

                Button {
                    viewModel.pushToTalk()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: viewModel.isRecording ? "waveform.circle.fill" : "waveform.circle")
                            .foregroundStyle(viewModel.isRecording ? .red : Color.accentColor)
                            .symbolEffect(.pulse, isActive: viewModel.isRecording)
                        (viewModel.isRecording ? Text("Recording…") : Text("Push to Talk"))
                            .font(.caption)
                    }
                }
                .buttonStyle(.plain)
                .help("Push to talk (Ctrl+B)")
                .keyboardShortcut("b", modifiers: .control)
            }
        }
    }

    @ViewBuilder
    private var chatArea: some View {
        switch viewModel.displayMode {
        case .terminal:
            terminalArea
        case .richChat:
            richChatArea
        }
    }

    @ViewBuilder
    private var terminalArea: some View {
        if let terminal = viewModel.terminalView {
            PersistentTerminalView(terminalView: terminal)
        } else if viewModel.hermesBinaryExists {
            ContentUnavailableView(
                "No Active Session",
                systemImage: "terminal",
                description: Text("Start a new session or resume an existing one from the Session menu above.")
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ContentUnavailableView(
                "Hermes Not Found",
                systemImage: "terminal",
                description: Text("Expected at \(viewModel.context.paths.hermesBinary)")
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private var richChatArea: some View {
        ZStack {
            // Keep terminal alive in background if it exists (terminal mode session)
            if let terminal = viewModel.terminalView {
                PersistentTerminalView(terminalView: terminal)
                    .frame(width: 0, height: 0)
                    .opacity(0)
                    .allowsHitTesting(false)
            }

            if viewModel.hermesBinaryExists {
                RichChatView(
                    richChat: viewModel.richChatViewModel,
                    onSend: { text, images, mode in
                        viewModel.sendText(text, images: images, inputMode: mode)
                    },
                    isEnabled: viewModel.hasActiveProcess || viewModel.hermesBinaryExists
                )
            } else {
                ContentUnavailableView(
                    "Hermes Not Found",
                    systemImage: "terminal",
                    description: Text("Expected at \(viewModel.context.paths.hermesBinary)")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        // Permission approval sheet
        .sheet(item: permissionBinding) { presented in
            let permission = presented.permission
            // Answers go to the chat the card belongs to, not whatever chat
            // is focused when the button is pressed.
            let chat = presented.chat
            PermissionApprovalView(
                cardID: presented.id,
                title: permission.title,
                kind: permission.kind,
                options: permission.options,
                heading: permission.prompt.heading,
                // Tool approvals keep their styling (C1); the gateway-only
                // cards style `skip` / `deny` by option kind.
                optionAllows: permission.prompt == .toolApproval ? nil : permission.optionAllows,
                onRespond: { optionId in
                    chat.respondToPermission(
                        requestId: permission.requestId,
                        optionId: optionId
                    )
                },
                // "Allow edits for this session" is offered only when the
                // host can actually be told (v0.15+ `session/set_mode`);
                // pre-v0.15 the dialog renders exactly as it did before.
                // `PermissionApprovalView` decides on its own whether the
                // REQUEST is edit-shaped.
                //
                // Not on gateway-backed ACP: a card is always mid-turn, and
                // there `session/set_mode` refuses until the session is idle
                // (`_set_edit_policy`, acp_adapter/gateway_server.py:586-606
                // @ v0.22.5; always refused at v0.22.1, :406-407). Nothing
                // else gives the same effect: the owner's edit card offers
                // only a one-use consent (`allow_session` / `allow_permanent`
                // False, gateway/session_local_editor.py:46-49) and
                // `edit_policy` is never deferred to the turn's end.
                onAllowForSession: Self.offersAllowEditsForSession(viewModel.capabilitiesStore?.capabilities ?? .empty)
                    ? { optionId in
                        chat.respondToPermission(
                            requestId: permission.requestId,
                            optionId: optionId
                        )
                        chat.switchApprovalMode(.acceptEdits)
                    }
                    : nil
            )
            // The prompt requires a decision: the agent's tool call is
            // blocked until one of the options is sent, and an Esc that
            // merely hid the sheet used to leave it blocked forever
            // with nothing on screen to explain why.
            .interactiveDismissDisabled()
        }
        // Model preflight — open before any ACP plumbing when the active
        // server has no `model.default` / `model.provider` set. Keeps the
        // user from typing a prompt only to find out the upstream
        // provider rejected it.
        .sheet(isPresented: modelPreflightBinding) {
            ChatModelPreflightSheet(
                reason: viewModel.modelPreflightReason ?? "",
                serverDisplayName: viewModel.context.displayName,
                customProviders: viewModel.customProviders,
                onSelect: { model, provider in
                    viewModel.confirmModelPreflight(model: model, provider: provider)
                },
                onSelectLocal: { selection in
                    viewModel.confirmModelPreflight(
                        model: selection.modelID,
                        provider: selection.providerID,
                        local: selection
                    )
                },
                onCancel: {
                    viewModel.cancelModelPreflight()
                }
            )
            .environment(\.serverContext, viewModel.context)
        }
        // Live-chat budget: every chat holding a process on this host is
        // working or shown in a window. Stop one (its turn is cancelled, its transcript kept) and
        // the chat the user asked for opens; or wait, and nothing opens.
        //
        // A sheet, not a `confirmationDialog`: macOS shows such a dialog's
        // first three buttons and an OK, which hid the fourth chat and Wait
        // on a remote host at its budget of 4.
        .sheet(item: budgetBlockBinding) { block in
            LiveChatBudgetSheet(
                block: block,
                onStop: { chatID in viewModel.stopChatForBudget(block, chatID: chatID) },
                onWait: { viewModel.waitForBudget() }
            )
        }
        // Kanban toolset onboarding — fires on the user's first `/goal`
        // when Scarf's chats lack kanban tools. On 0.21.5+ it offers to add
        // `kanban` to `platform_toolsets.acp`; below that it explains that
        // chat kanban tools need Hermes 0.21.5 (no Enable button).
        .sheet(isPresented: kanbanOnboardingBinding) {
            if let prompt = viewModel.kanbanOnboardingPrompt {
            ChatKanbanOnboardingSheet(
                prompt: prompt,
                onEnable: {
                    await viewModel.enableKanbanToolset()
                },
                onOpenTools: {
                    viewModel.dismissKanbanToolsetOnboarding()
                    coordinator.selectedSection = .tools
                },
                onSkip: {
                    viewModel.dismissKanbanToolsetOnboarding()
                }
            )
            }
        }
    }

    private var kanbanOnboardingBinding: Binding<Bool> {
        Binding(
            get: { viewModel.showKanbanOnboardingSheet },
            set: { viewModel.showKanbanOnboardingSheet = $0 }
        )
    }

    /// Whether the permission card may offer "Allow edits for this
    /// session" (see the call site in `body`).
    nonisolated static func offersAllowEditsForSession(_ caps: HermesCapabilities) -> Bool {
        caps.hasSessionEditAutoApproval && !caps.hasGatewayBackedACP
    }

    /// Presents the HEAD of the focused chat's permission queue, identified
    /// by chat AND request id (`ChatViewModel.PresentedPermission`). The setter is
    /// deliberately inert: a permission request is resolved only by
    /// answering it (`respondToPermission`), which pops it by id. If we
    /// popped on SwiftUI's dismissal write instead, the write that
    /// `PermissionApprovalView` emits right after `onRespond` — which
    /// already popped the answered request — would silently swallow the
    /// NEXT queued request without ever showing it. An Esc dismissal
    /// therefore re-presents the same sheet, which is the honest
    /// outcome: the agent is still blocked waiting for an answer.
    private var permissionBinding: Binding<ChatViewModel.PresentedPermission?> {
        Binding(
            get: { viewModel.presentedPermission },
            set: { _ in }
        )
    }

    /// The dialog's own dismissal (Esc, clicking away) is a Wait. SwiftUI
    /// can write this before running the button pressed, so the VM settles
    /// it a turn later (`budgetDialogDismissed`): a Stop is never also a
    /// Wait.
    private var budgetBlockBinding: Binding<ChatViewModel.BudgetBlock?> {
        // The block on screen when this binding was made (the body re-runs
        // whenever it changes): a later write dismisses that one only.
        let presented = viewModel.budgetBlocked?.id
        return Binding(
            get: { viewModel.budgetBlocked },
            set: { if $0 == nil { viewModel.budgetDialogDismissed(blockID: presented) } }
        )
    }

    private var modelPreflightBinding: Binding<Bool> {
        Binding(
            get: { viewModel.modelPreflightReason != nil },
            set: { newValue in
                if !newValue { viewModel.cancelModelPreflight() }
            }
        )
    }
}

// MARK: - Live-chat budget

/// Every live chat on a host is working: stop one, or wait. One button per
/// chat, however many the host's budget allows.
private struct LiveChatBudgetSheet: View {
    let block: ChatViewModel.BudgetBlock
    let onStop: (UUID) -> Void
    let onWait: () -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: ScarfSpace.s3) {
            Text("Every live chat on \(block.hostName) is in use")
                .scarfStyle(.headline)
                .foregroundStyle(ScarfColor.foregroundPrimary)
            Text("Scarf keeps up to \(block.limit) chats connected to \(block.hostName) at once. Stop one to open this chat now, or choose Wait: nothing opens, and you can try again when one finishes.")
                .scarfStyle(.footnote)
                .foregroundStyle(ScarfColor.foregroundMuted)
                .fixedSize(horizontal: false, vertical: true)
            VStack(spacing: ScarfSpace.s2) {
                ForEach(block.working) { chat in
                    Button("Stop “\(chat.title)”", role: .destructive) {
                        onStop(chat.id)
                        dismiss()
                    }
                    .buttonStyle(ScarfDestructiveButton())
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity)
                }
            }
            HStack {
                Spacer()
                Button("Wait") {
                    onWait()
                    dismiss()
                }
                .buttonStyle(ScarfGhostButton())
                .keyboardShortcut(.cancelAction)
            }
        }
        .padding(ScarfSpace.s5)
        .frame(width: 420)
    }
}

// MARK: - Permission Approval View

// The sheet's identity is `ChatViewModel.PresentedPermission` (chat id +
// request id); a bare request id collides across chats.

/// A centered flow: children keep their intrinsic size and wrap onto new
/// rows when the available width runs out. Used for the approval buttons so
/// long option labels ("Deny and tell Hermes what to do differently") are
/// never clipped by a fixed single row.
struct WrapRowLayout: Layout {
    var spacing: CGFloat = 8

    private func rows(for subviews: Subviews, in width: CGFloat) -> [[Int]] {
        var rows: [[Int]] = [[]]
        var x: CGFloat = 0
        for (idx, view) in subviews.enumerated() {
            let size = view.sizeThatFits(.unspecified)
            if !rows[rows.count - 1].isEmpty, x + size.width > width {
                rows.append([])
                x = 0
            }
            rows[rows.count - 1].append(idx)
            x += size.width + spacing
        }
        return rows
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var height: CGFloat = 0
        var maxRowWidth: CGFloat = 0
        for row in rows(for: subviews, in: width) {
            let sizes = row.map { subviews[$0].sizeThatFits(.unspecified) }
            let rowWidth = sizes.reduce(0) { $0 + $1.width } + spacing * CGFloat(max(0, row.count - 1))
            maxRowWidth = max(maxRowWidth, rowWidth)
            height += (sizes.map(\.height).max() ?? 0)
        }
        let rowCount = rows(for: subviews, in: width).count
        height += spacing * CGFloat(max(0, rowCount - 1))
        return CGSize(width: proposal.width ?? maxRowWidth, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in rows(for: subviews, in: bounds.width) {
            let sizes = row.map { subviews[$0].sizeThatFits(.unspecified) }
            let rowWidth = sizes.reduce(0) { $0 + $1.width } + spacing * CGFloat(max(0, row.count - 1))
            let rowHeight = sizes.map(\.height).max() ?? 0
            var x = bounds.minX + max(0, (bounds.width - rowWidth) / 2)
            for (offset, idx) in row.enumerated() {
                let size = sizes[offset]
                subviews[idx].place(
                    at: CGPoint(x: x, y: y + (rowHeight - size.height) / 2),
                    proposal: ProposedViewSize(size)
                )
                x += size.width + spacing
            }
            y += rowHeight + spacing
        }
    }
}

struct PermissionApprovalView: View {
    /// Which card this is: a new one makes the digit shortcuts wait again
    /// (`ApprovalShortcutFilter`).
    var cardID: String = ""
    let title: String
    let kind: String
    let options: [(optionId: String, name: String)]
    /// The heading for a request that is not a tool approval (a clarify
    /// question, a model-switch confirmation —
    /// `RichChatViewModel.PermissionPrompt`); nil keeps "Tool Approval
    /// Required".
    var heading: String? = nil
    /// Whether an option allows (its ACP kind first,
    /// `PendingPermission.optionAllows`); nil keeps the `deny`-id rule.
    var optionAllows: ((String) -> Bool)? = nil
    let onRespond: (String) -> Void
    /// Approve this request AND put the session into `accept_edits` so
    /// the rest of this chat's edits stop asking. Passed the same
    /// `optionId` a plain approval would send, because the request still
    /// has to be answered — the mode change only affects the NEXT edit.
    ///
    /// Nil on hosts without `session/set_mode` (pre-v0.15). Even when
    /// non-nil the button appears only for edit-shaped requests; see
    /// ``sessionAllowOptionId``.
    var onAllowForSession: ((String) -> Void)? = nil
    @Environment(\.dismiss) private var dismiss

    /// The option id "Allow edits for this session" would answer with,
    /// or nil when this request must not offer it.
    ///
    /// **Edit-shaped means what the dialog already thinks it means.**
    /// The icon and colour above key off `kind`, which is the ACP
    /// `toolCall.kind` Hermes stamps — and `acp_adapter/edit_approval.py`
    /// builds every file-edit approval with `kind="edit"` (an execute or
    /// delete approval carries its own kind). Using the same field keeps
    /// one definition of "this is an edit prompt" rather than a second
    /// heuristic that could disagree with the pencil icon the user is
    /// looking at.
    ///
    /// **And it has to be answerable with an ALLOW.** Hermes owns the
    /// option list (v0.20 parses reduced option sets generically), so the
    /// button is offered only when exactly one option reads as an
    /// affirmative single-shot approval — never a deny, never a guess
    /// between two allows, and never a synthesized option id Hermes
    /// didn't send. If Hermes ships a request with no allow, the dialog
    /// renders its options unchanged and the extra button is simply
    /// absent: flipping the session to accept_edits off the back of a
    /// prompt the user could only DENY would be exactly backwards.
    var sessionAllowOptionId: String? {
        guard kind == "edit", onAllowForSession != nil else { return nil }
        let allows = options.filter { $0.optionId.hasPrefix("allow") }
        guard allows.count == 1 else { return nil }
        return allows[0].optionId
    }

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: kindIcon)
                .font(.title)
                .foregroundStyle(kindColor)

            if let heading {
                Text(heading)
                    .font(.headline)
            } else {
                Text("Tool Approval Required")
                    .font(.headline)
            }

            // The tool detail can be an entire security-scanned script.
            // A bounded, scrollable well keeps the dialog a fixed size no
            // matter how long the content runs, and leading alignment +
            // selectable text make it actually readable/copyable.
            ScrollView {
                Text(title)
                    .font(.callout.monospaced())
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
            .frame(maxHeight: 360)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color(nsColor: .textBackgroundColor).opacity(0.6))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(.quaternary, lineWidth: 1)
            )

            // Numbered keyboard shortcuts (1–9) on the option buttons.
            // Mirrors the new TUI pattern Hermes v2026.4.23 ships —
            // power users approve / deny without reaching for the
            // mouse. Visible "1." prefixes act as discoverability
            // hints; the actual key binding goes through
            // `.keyboardShortcut`. Capped at 9 — extra options stay
            // tappable but unbound (they'd need modifiers to
            // disambiguate beyond 9, which isn't worth it). A new card
            // ignores them for a moment, and key repeat always
            // (`ApprovalShortcutFilter`); clicks are immediate.
            // Buttons keep their intrinsic width and wrap onto more
            // rows when they don't fit, so no label is ever clipped.
            WrapRowLayout(spacing: 12) {
                ForEach(Array(options.enumerated()), id: \.element.optionId) { idx, option in
                    let label = idx < 9 ? "\(idx + 1). \(option.name)" : option.name
                    Group {
                        if optionAllows.map({ !$0(option.optionId) }) ?? (option.optionId == "deny") {
                            Button(label) {
                                onRespond(option.optionId)
                                dismiss()
                            }
                            .buttonStyle(.bordered)
                        } else {
                            Button(label) {
                                onRespond(option.optionId)
                                dismiss()
                            }
                            .buttonStyle(ScarfPrimaryButton())
                        }
                    }
                    .fixedSize()
                    .applyingNumberShortcut(index: idx)
                }

                // Appended AFTER Hermes's own options so their numbers
                // don't move: an edit prompt is 1 = Allow edit, 2 = Deny,
                // and this becomes 3. Muscle memory built on the two-
                // button dialog keeps working, which matters for a button
                // whose effect outlives the click.
                if let sessionAllowOptionId, let onAllowForSession {
                    // Same 1–9 cap the option buttons use: past nine the
                    // number prefix would advertise a shortcut that isn't
                    // bound.
                    let prefix = options.count < 9 ? "\(options.count + 1). " : ""
                    Button("\(prefix)Allow edits for this session") {
                        onAllowForSession(sessionAllowOptionId)
                        dismiss()
                    }
                    .buttonStyle(.bordered)
                    .help("Approve this edit and stop asking for the rest of this chat. Sensitive paths still prompt, and the next chat starts back at ask-first.")
                    .fixedSize()
                    .applyingNumberShortcut(index: options.count)
                }
            }
        }
        .padding(24)
        .frame(minWidth: 640, maxWidth: 720)
        .background(ApprovalShortcutFilter(cardID: cardID))
    }

    private var kindIcon: String {
        switch kind {
        case "execute": return "terminal"
        case "edit": return "pencil"
        case "delete": return "trash"
        default: return "wrench"
        }
    }

    private var kindColor: Color {
        switch kind {
        case "execute": return .orange
        case "edit": return .blue
        case "delete": return .red
        default: return .secondary
        }
    }
}

private extension View {
    /// Bind the digit `idx + 1` (1-9) to this view as a no-modifier
    /// keyboard shortcut. Indices ≥ 9 silently skip — there are only
    /// nine numeric shortcut keys without modifier conflicts.
    @ViewBuilder
    func applyingNumberShortcut(index idx: Int) -> some View {
        if idx < 9, let scalar = Unicode.Scalar(48 + idx + 1) {
            self.keyboardShortcut(KeyEquivalent(Character(scalar)), modifiers: [])
        } else {
            self
        }
    }
}
