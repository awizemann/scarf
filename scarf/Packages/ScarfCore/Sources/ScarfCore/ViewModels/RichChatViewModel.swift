// Gated on `canImport(SQLite3)` — `RichChatViewModel` reads message
// history from `HermesDataService`, which is SQLite-gated. iOS + macOS
// compile this unchanged; Linux CI skips it.
#if canImport(SQLite3)

import Foundation
import Observation
import SwiftUI

public enum ChatDisplayMode: String, CaseIterable {
    case terminal
    case richChat
}

public struct MessageGroup: Identifiable {
    public let id: Int
    public let userMessage: HermesMessage?
    public let assistantMessages: [HermesMessage]
    public let toolResults: [String: HermesMessage]

    public var allMessages: [HermesMessage] {
        var result: [HermesMessage] = []
        if let user = userMessage { result.append(user) }
        result.append(contentsOf: assistantMessages)
        return result
    }

    public var toolCallCount: Int {
        assistantMessages.reduce(0) { $0 + $1.toolCalls.count }
    }

    /// Assistant messages in this group carrying renderable reasoning.
    /// Feeds the recall-mode activity marker's "· M reasoning" count.
    public var visibleReasoningCount: Int {
        assistantMessages.reduce(0) {
            $0 + (($1.isAssistant && $1.hasVisibleReasoning) ? 1 : 0)
        }
    }

    /// Aggregated `ToolKind → count` over all assistant tool calls in
    /// this group. Lives on the model so SwiftUI's Equatable
    /// short-circuit (issue #46) covers it — previously this was a
    /// `MessageGroupView` computed property that re-walked O(m × k)
    /// per group on every body re-evaluation.
    public var toolKindCounts: [ToolKind: Int] {
        var counts: [ToolKind: Int] = [:]
        for msg in assistantMessages where msg.isAssistant {
            for call in msg.toolCalls {
                counts[call.toolKind, default: 0] += 1
            }
        }
        return counts
    }

    /// Render-side coalescing of consecutive pure-text assistant
    /// messages into a single bubble. A "pure-text" assistant has no
    /// `toolCalls`; consecutive runs of those collapse into one
    /// bubble so the user reads what was logically one reply as one
    /// bubble — even when Hermes recorded it as multiple `assistant`
    /// rows (a tool call may have run between them, or some thinking
    /// models emit one turn as multiple messages).
    ///
    /// Invariants:
    ///  - Tool-bearing assistants (any `toolCalls`) and tool-result
    ///    rows always render as their own bubbles — they're meaningful
    ///    boundaries, never merged.
    ///  - The streaming bubble (`id == 0`) is never coalesced into
    ///    its predecessors. Coalescing across the streaming boundary
    ///    would let mid-stream `body` re-evals churn the merged
    ///    content; keep it standalone until finalize, then the
    ///    next render naturally folds it into the run.
    ///  - The synthesized bubble inherits the LAST source message's
    ///    id, timestamp, finishReason, and tokenCount so the
    ///    metadata footer stays accurate and SwiftUI identity stays
    ///    stable through finalize.
    public var coalescedAssistantBubbles: [HermesMessage] {
        var output: [HermesMessage] = []
        var run: [HermesMessage] = []

        func canCoalesce(_ msg: HermesMessage) -> Bool {
            msg.isAssistant && msg.toolCalls.isEmpty && msg.id != 0
        }

        func flushRun() {
            guard !run.isEmpty else { return }
            if run.count == 1 {
                output.append(run[0])
            } else {
                output.append(Self.merge(run))
            }
            run = []
        }

        for msg in assistantMessages {
            if canCoalesce(msg) {
                run.append(msg)
            } else {
                flushRun()
                output.append(msg)
            }
        }
        flushRun()
        return output
    }

    /// Merge a run of pure-text assistant messages into one synthesized
    /// `HermesMessage`. Content and reasoning channels are joined with
    /// blank-line separators; structural fields take the last source's
    /// values so the metadata footer reflects turn-end state.
    private static func merge(_ run: [HermesMessage]) -> HermesMessage {
        precondition(!run.isEmpty, "merge requires at least one message")
        let last = run[run.count - 1]
        let content = run.map(\.content).filter { !$0.isEmpty }.joined(separator: "\n\n")
        let reasoning = run
            .compactMap(\.reasoning)
            .filter { !$0.isEmpty }
            .joined(separator: "\n\n")
        let reasoningContent = run
            .compactMap(\.reasoningContent)
            .filter { !$0.isEmpty }
            .joined(separator: "\n\n")
        return HermesMessage(
            id: last.id,
            sessionId: last.sessionId,
            role: last.role,
            content: content,
            toolCallId: nil,
            toolCalls: [],
            toolName: nil,
            timestamp: last.timestamp,
            tokenCount: last.tokenCount,
            finishReason: last.finishReason,
            reasoning: reasoning.isEmpty ? nil : reasoning,
            reasoningContent: reasoningContent.isEmpty ? nil : reasoningContent
        )
    }

    // MARK: - Turn activity segmentation (chat-transcript UX package, P1)

    /// One renderable item in a group's assistant area: either a normal
    /// text bubble or an aggregated run of agent *activity* (tool calls
    /// and textless reasoning) that the view renders as a single
    /// ActivityBubble instead of N+1 separate rows.
    public enum ChatTranscriptItem {
        case bubble(HermesMessage)
        case activity(ChatActivitySegment)
    }

    /// A tool call inside an activity segment, with consecutive
    /// IDENTICAL calls (same function name + same arguments) collapsed
    /// into one entry carrying a repeat count (rendered as "×N").
    public struct ChatActivityEntry: Identifiable {
        public var id: String { call.callId }
        public var call: HermesToolCall
        public var count: Int
        /// Source `HermesMessage.id` — lets the view look up per-message
        /// context (e.g. turn durations) if it ever needs to.
        public var sourceMessageId: Int
    }

    /// A maximal run of consecutive tool-bearing-or-textless assistant
    /// messages, aggregated for the ActivityBubble. Presentation-only:
    /// nothing in storage changes — the same `HermesMessage`s back it.
    public struct ChatActivitySegment {
        /// Collapsed tool-call entries, in emission order.
        public let entries: [ChatActivityEntry]
        /// Textless messages in the run that carry reasoning (the
        /// former blank-shell "thoughts-only" bubbles fold in here).
        public let reasoningMessages: [HermesMessage]
        /// Count of Hermes `"(empty)"` sentinel rows in the run — the
        /// model returned an empty response. Rendered as a muted
        /// inline row, never a text bubble.
        public let emptyResponseCount: Int
        /// Total tool calls (duplicates counted), for the header count.
        public let totalToolCount: Int
        /// Aggregate `ToolKind → count` over the segment (duplicates
        /// counted) — same derivation as `MessageGroup.toolKindCounts`.
        public let toolKindCounts: [ToolKind: Int]
        /// True when the run includes the in-flight streaming message
        /// (id == 0) — the segment the live status attaches to.
        public let isLive: Bool
        /// Every source `HermesMessage.id` in the run (collapse can
        /// drop ids from `entries`, so this is collected separately).
        /// Lets the view look up per-turn data keyed by message id —
        /// e.g. `turnDurations` for the settled "✓ … · 41s" header.
        public let messageIds: [Int]

        public var reasoningCount: Int { reasoningMessages.count }
        public var latestEntry: ChatActivityEntry? { entries.last }
        public var isEmpty: Bool {
            entries.isEmpty && reasoningMessages.isEmpty && emptyResponseCount == 0
        }
    }

    /// Partition this group's assistant messages into transcript items.
    ///
    /// Rules:
    ///  - A message with visible text renders as a normal bubble. If it
    ///    also carries tool calls, the text renders first (stripped of
    ///    calls) and its calls join the activity run that follows —
    ///    matching the actual chronology (text streamed, then the tool
    ///    ran, then finalize packed both into one row).
    ///  - Textless messages (tool-only, thoughts-only, or blank) join
    ///    the current activity run; maximal runs become ONE segment.
    ///  - Consecutive pure-text settled messages coalesce exactly like
    ///    `coalescedAssistantBubbles` when `coalesceText` is true (the
    ///    caller passes `!isHydratingTools` — same gate as before).
    ///  - The streaming bubble (id == 0) is never coalesced into a
    ///    text run.
    public func transcriptItems(coalesceText: Bool) -> [ChatTranscriptItem] {
        var items: [ChatTranscriptItem] = []
        var textRun: [HermesMessage] = []
        var activityMessages: [HermesMessage] = []

        func flushTextRun() {
            guard !textRun.isEmpty else { return }
            if textRun.count == 1 {
                items.append(.bubble(textRun[0]))
            } else {
                items.append(.bubble(Self.merge(textRun)))
            }
            textRun = []
        }

        func flushActivity() {
            guard !activityMessages.isEmpty else { return }
            defer { activityMessages = [] }
            let segment = Self.buildActivitySegment(from: activityMessages)
            guard !segment.isEmpty else { return }
            items.append(.activity(segment))
        }

        for msg in assistantMessages where msg.isAssistant {
            // The Hermes "(empty)" sentinel counts as textless: it
            // folds into activity runs like a thoughts-only message
            // (rendered there as a muted "empty response" row), so it
            // can't split a tool loop or paint a "(empty)" bubble.
            let hasText = msg.hasVisibleText
            let hasTools = !msg.toolCalls.isEmpty
            if hasText {
                flushActivity()
                if hasTools {
                    // Text first, calls into a (new) activity run.
                    flushTextRun()
                    items.append(.bubble(msg.withToolCalls([])))
                    activityMessages.append(msg.withTextRemoved())
                } else if coalesceText, msg.id != 0 {
                    textRun.append(msg)
                } else {
                    flushTextRun()
                    items.append(.bubble(msg))
                }
            } else {
                flushTextRun()
                activityMessages.append(msg)
            }
        }
        flushTextRun()
        flushActivity()
        return items
    }

    private static func buildActivitySegment(
        from messages: [HermesMessage]
    ) -> ChatActivitySegment {
        var entries: [ChatActivityEntry] = []
        var reasoningMessages: [HermesMessage] = []
        var kindCounts: [ToolKind: Int] = [:]
        var total = 0
        var emptyResponses = 0
        var isLive = false
        var messageIds: [Int] = []

        for msg in messages {
            messageIds.append(msg.id)
            if msg.id == 0 { isLive = true }
            if msg.isEmptyResponseSentinel { emptyResponses += 1 }
            // Visible reasoning only — a whitespace-only streamed
            // thought chunk must not tick the header count or render
            // a blank reasoning row.
            if msg.hasVisibleReasoning { reasoningMessages.append(msg) }
            for call in msg.toolCalls {
                total += 1
                kindCounts[call.toolKind, default: 0] += 1
                // `livePreview` is part of the key: a live built-in call
                // has no arguments on the wire (always "{}"), so reads of
                // a.swift, b.swift and c.swift differ only in Hermes's
                // title preview and must stay three cards, not "×3".
                if var last = entries.last,
                   last.call.functionName == call.functionName,
                   last.call.arguments == call.arguments,
                   last.call.livePreview == call.livePreview {
                    // Identical consecutive call → collapse, keeping the
                    // LATEST call's identity so inspector focus and the
                    // in-flight spinner track the most recent attempt.
                    last.call = call
                    last.count += 1
                    last.sourceMessageId = msg.id
                    entries[entries.count - 1] = last
                } else {
                    entries.append(ChatActivityEntry(
                        call: call, count: 1, sourceMessageId: msg.id
                    ))
                }
            }
        }
        return ChatActivitySegment(
            entries: entries,
            reasoningMessages: reasoningMessages,
            emptyResponseCount: emptyResponses,
            totalToolCount: total,
            toolKindCounts: kindCounts,
            isLive: isLive,
            messageIds: messageIds
        )
    }
}

extension HermesMessage {
    /// Copy with the visible text removed — used when a message's text
    /// renders as its own bubble while its tool calls join an activity
    /// segment. Reasoning stays with the text bubble (it belongs to the
    /// visible reply, and keeping it there avoids double-rendering).
    fileprivate func withTextRemoved() -> HermesMessage {
        HermesMessage(
            id: id,
            sessionId: sessionId,
            role: role,
            content: "",
            toolCallId: toolCallId,
            toolCalls: toolCalls,
            toolName: toolName,
            timestamp: timestamp,
            tokenCount: tokenCount,
            finishReason: finishReason,
            reasoning: nil,
            reasoningContent: nil,
            reasoningContentAvailable: false,
            isCompactionSummary: isCompactionSummary,
            containsCompactionSummary: containsCompactionSummary
        )
    }
}

@Observable
public final class RichChatViewModel {
    public let context: ServerContext
    private let dataService: HermesDataService

    public init(context: ServerContext = .local) {
        self.context = context
        self.dataService = HermesDataService(context: context)
    }

    /// Tests: a data service over an injected backend.
    internal init(context: ServerContext, dataService: HermesDataService) {
        self.context = context
        self.dataService = dataService
    }


    public var messages: [HermesMessage] = []
    public var currentSession: HermesSession?

    /// A resume that continued as a NEW session (#146) — shown in the
    /// transcript for as long as this chat stays on it, so the replayed
    /// history never passes for context the model still has.
    public struct ResumeContinuityNotice: Equatable, Sendable {
        public let text: String
        /// The last state.db row of the replayed history when the notice
        /// was raised: views render the notice right after it, i.e. between
        /// the old transcript and the new session's turns. Nil when no
        /// history row was loaded — render it ahead of the transcript.
        public let afterMessageId: Int?

        public init(text: String, afterMessageId: Int?) {
            self.text = text
            self.afterMessageId = afterMessageId
        }

        /// Index of the message the notice renders after: the last
        /// state.db row at or before the anchor (the anchor itself may be a
        /// tool row a list folds away). Nil → render ahead of the list.
        public func anchorIndex(in messages: [HermesMessage]) -> Int? {
            guard let anchor = afterMessageId else { return nil }
            return messages.lastIndex { $0.id > 0 && $0.id <= anchor }
        }

        /// Group-list form of ``anchorIndex(in:)`` for the Mac transcript,
        /// which renders turns: the last group holding a state.db row at or
        /// before the anchor. Nil (no anchor, or the anchor's turn is
        /// outside the render window) → render ahead of the groups.
        public func anchorGroupIndex(in groups: [MessageGroup]) -> Int? {
            guard let anchor = afterMessageId else { return nil }
            return groups.lastIndex { group in
                group.allMessages.contains { $0.id > 0 && $0.id <= anchor }
                    || group.toolResults.values.contains { $0.id > 0 && $0.id <= anchor }
            }
        }
    }

    /// Cleared only by ``reset()`` — i.e. when the chat moves to another
    /// session — never by `setSessionId`, which the fallback itself calls.
    public private(set) var resumeContinuityNotice: ResumeContinuityNotice?

    /// Raise the continuity notice, anchored after the last history row
    /// (positive ids are state.db rows; local echoes are negative).
    public func showResumeContinuityNotice(_ text: String) {
        resumeContinuityNotice = ResumeContinuityNotice(
            text: text,
            afterMessageId: messages.last(where: { $0.id > 0 })?.id
        )
    }
    public var messageGroups: [MessageGroup] = []
    /// Trailing-window cap on how many `messageGroups` the chat list
    /// renders at once. Sits on top of `HistoryPageSize.initial` (which
    /// bounds DB I/O): even when `messageGroups` grows past this during
    /// a long live session, only the trailing slice materializes in the
    /// eager `VStack`. The "Load earlier" button bumps this in
    /// `RenderWindow.step` chunks via `extendRenderWindow()` before
    /// falling through to the DB-paging path.
    public var renderWindow: Int = RenderWindow.initial
    /// Trailing slice of `messageGroups`. Critical: this windows the
    /// existing groups array — do NOT rebuild groups from a windowed
    /// `messages` slice or `groupIndex` will renumber and break the
    /// `MessageGroupView.==` equatable short-circuit.
    public var visibleGroups: [MessageGroup] {
        guard messageGroups.count > renderWindow else { return messageGroups }
        return Array(messageGroups.suffix(renderWindow))
    }
    /// True when the in-memory `messageGroups` has more entries than
    /// the current `renderWindow` exposes — chat list shows the
    /// "Load earlier" button and tapping it grows the window before
    /// falling through to a DB hop.
    public var hasHiddenInMemoryGroups: Bool { messageGroups.count > renderWindow }
    /// Reveal another `RenderWindow.step` groups from the existing
    /// in-memory `messageGroups`. Pure derived-property change — no
    /// group rebuild, no I/O. Group ids stay stable so `ForEach`
    /// prepends old groups without recreating the visible tail.
    public func extendRenderWindow(by delta: Int = RenderWindow.step) {
        renderWindow = min(renderWindow + delta, messageGroups.count)
    }
    /// True while the v2.8 two-phase loader's background hydration
    /// (tool_calls JSON + tool result rows) is in flight. Chat header
    /// shows "Loading tool details…" so the user knows the bare
    /// transcript they're looking at will fill in. Cleared once both
    /// hydration passes finish or the session-id changes underneath.
    public var isHydratingTools: Bool = false
    @ObservationIgnored
    private var hydrationTask: Task<Void, Never>?

    /// UserDefaults key controlling whether the chat resume path
    /// auto-fetches the CONTENT of tool result rows (`role='tool'`) for
    /// past messages. Defaults false — a single tool result blob
    /// (file dump, stack trace) can be hundreds of KB; bulk-fetching
    /// all of them during chat resume on a slow remote can blow past
    /// the 30s SSH timeout. The Mac Settings → Display tab exposes
    /// the toggle (mirror string in `ChatDensityKeys`).
    public static let loadHistoricalToolResultsKey = "scarf.chat.loadHistoricalToolResults"
    /// True from the moment the user sends a prompt until the ACP
    /// `promptComplete` event arrives. Covers the whole round-trip
    /// including auxiliary post-processing (title generation, usage
    /// accounting, etc.). UIs should prefer the `isGenerating` /
    /// `isPostProcessing` pair below — they distinguish "agent is
    /// thinking about your message" from "agent is closing out" and
    /// avoid the misleading "spinner after the reply has landed" UX
    /// we saw in pass-1 (M7 #4).
    public var isAgentWorking = false {
        didSet {
            // Keep `workingSince` in lock-step. Equality-guarded both
            // ways: the terminal-mode poll re-asserts `true` every tick,
            // and an unchanged write would still invalidate observers.
            if isAgentWorking {
                if workingSince == nil { workingSince = Date() }
            } else if workingSince != nil {
                workingSince = nil
            }
        }
    }

    /// Wall-clock start of the in-flight busy period, or nil while idle —
    /// drives the transcript's "Working · 0:12" elapsed indicator (#145).
    /// Distinct from the private `currentTurnStart`, which feeds the
    /// per-reply stopwatch pill and is cleared by EVERY
    /// `finalizeStreamingMessage` (once per completed tool call), so it
    /// can't answer "how long has this turn been running" past the
    /// first tool. This one is set once when `isAgentWorking` flips on
    /// (on a send that is the same instant `addUserMessage` stamps
    /// `currentTurnStart`; deliberately not copied from it, since an
    /// empty turn's finalize leaves that one stale) and cleared when it
    /// flips off. A turn the DB poll finds already running is seeded from
    /// its prompt row instead (`refreshMessages`). It changes twice per turn, so
    /// observing it costs nothing — the per-second tick lives entirely
    /// in the indicator's own `TimelineView`.
    public private(set) var workingSince: Date?
    /// FIFO queue of permission requests the agent has raised and the
    /// user hasn't answered yet.
    ///
    /// This used to be a single slot. Hermes can raise a second
    /// `session/request_permission` while the first is still on screen
    /// (parallel tool calls in one turn), and the single slot silently
    /// OVERWROTE the first — its sheet swapped contents under the
    /// user's cursor and the overwritten request was never answered,
    /// leaving that tool call blocked for the rest of the turn.
    /// Queueing preserves arrival order: the UI presents the head, and
    /// answering it pops to the next.
    public private(set) var permissionQueue: [PendingPermission] = [] {
        didSet { permissionQueueDidChange?() }
    }

    /// Called after every change to `permissionQueue` — a request queued,
    /// answered, settled by Hermes, or dropped with its turn — so the owner
    /// can follow requests it doesn't route itself (the Mac's "needs your
    /// answer" notification is posted and withdrawn from here). Nil on iOS
    /// and in the previews.
    @ObservationIgnored
    public var permissionQueueDidChange: (() -> Void)?

    /// The request currently on screen — the head of `permissionQueue`.
    /// Read-only on purpose: resolution goes through
    /// `resolvePermission(requestId:)` so a stale dismissal can never
    /// swallow a request the user hasn't seen yet.
    public var pendingPermission: PendingPermission? { permissionQueue.first }

    /// Append a request, or refresh one already queued under the same
    /// id (a duplicate re-send from the agent must not double-queue).
    public func enqueuePermission(_ permission: PendingPermission) {
        if let idx = permissionQueue.firstIndex(where: { $0.requestId == permission.requestId }) {
            permissionQueue[idx] = permission
        } else {
            permissionQueue.append(permission)
        }
    }

    /// Remove an answered request. Idempotent and id-keyed: a second
    /// call for the same id (e.g. a sheet writing its dismissal after
    /// the answer already popped it) is a no-op rather than eating the
    /// next queued request.
    public func resolvePermission(requestId: Int) {
        permissionQueue.removeAll { $0.requestId == requestId }
    }

    /// Pop a request the USER answered with `optionId`, remembering the
    /// answer against the request's tool-call id for
    /// `closePermissionHermesSettled`: an Allow that reaches Hermes just
    /// after it stopped waiting is still denied, and Hermes's `failed`
    /// close is then the only sign of it.
    public func resolvePermission(requestId: Int, answeredWith optionId: String) {
        if let answered = permissionQueue.first(where: { $0.requestId == requestId }),
           !answered.toolCallId.isEmpty {
            let allowed = answered.optionAllows(optionId)
            answeredPermissionAllowed[answered.toolCallId] = allowed
            if answeredPermissionAllowed.count > 16 {
                answeredPermissionAllowed.removeAll()
                answeredPermissionAllowed[answered.toolCallId] = allowed
            }
        }
        resolvePermission(requestId: requestId)
    }

    /// Tool-call id → whether the user allowed it, for requests answered
    /// but not yet closed by Hermes. Small and bounded; entries go when
    /// the close arrives.
    @ObservationIgnored
    private var answeredPermissionAllowed: [String: Bool] = [:]

    /// Whether an option is an allow. The option's ACP `kind` decides when
    /// the request carried one: `reject_once` / `reject_always` are
    /// denials, every other kind an allow. Hermes has stamped a kind that
    /// agrees with its id on every option it ever built (`allow_once` /
    /// `allow_session` / `allow_always` are allow kinds, `deny` /
    /// `deny_always` reject kinds — acp_adapter/permissions.py:42-50 @
    /// v2026.9.24, :45-47 @ v2026.3.30), so for those requests nothing
    /// changes; the ids alone misread gateway-backed ACP's clarify card,
    /// whose `skip` option is `reject_once` (acp_adapter/elicitation.py:64
    /// @ v0.22.5). Without a kind, anything with a deny-like marker in the
    /// id is a denial, as `ChatViewModel` classifies them.
    nonisolated static func permissionOptionAllows(_ optionId: String, kind: String? = nil) -> Bool {
        if let kind = kind?.lowercased(), !kind.isEmpty {
            return !kind.hasPrefix("reject")
        }
        let id = optionId.lowercased()
        return !["deny", "reject", "decline", "cancel"].contains { id.contains($0) }
    }

    /// Hermes closed a permission request's own tool call while the
    /// request was still on screen. Scarf answers by popping the request
    /// before its reply is even sent, so a close for a request still in
    /// the queue means Hermes settled it WITHOUT the user: it waited
    /// `approvals.timeout` (300 s by default), cancelled the request,
    /// denied the tool and sent `status: failed` for the id
    /// (acp_adapter/permissions.py:94-113 @ v2026.9.24). Pre-fix the
    /// sheet stayed up and a later Allow went nowhere while the user
    /// believed the command ran.
    ///
    /// Hosts before v0.21.4 never send this close, so nothing changes
    /// for them (C1). Only reached for ids that never had a tool-call
    /// start, so a real tool's completion can never pop a request.
    /// Whether `update` is Hermes's close for a permission request Scarf
    /// queued or answered (its `perm-check-N` / `edit-approval-N` id).
    func closesQueuedPermission(_ update: ACPToolCallUpdateEvent) -> Bool {
        guard !update.toolCallId.isEmpty else { return false }
        return answeredPermissionAllowed[update.toolCallId] != nil
            || permissionQueue.contains { $0.toolCallId == update.toolCallId }
    }

    func closePermissionHermesSettled(_ update: ACPToolCallUpdateEvent) {
        guard !update.toolCallId.isEmpty else { return }
        // Answered by the user: Hermes closes it `completed` for an allow
        // and `failed` for a deny. A `failed` close for an ALLOW means the
        // answer arrived after Hermes had already stopped waiting.
        if let allowed = answeredPermissionAllowed.removeValue(forKey: update.toolCallId) {
            if allowed && update.status == "failed" {
                transientHint = String(localized: "Hermes had already stopped waiting for your answer, so it denied the tool.")
            }
            return
        }
        guard let settled = permissionQueue.first(where: { $0.toolCallId == update.toolCallId }) else { return }
        resolvePermission(requestId: settled.requestId)
        if update.status != "completed" {
            let what = settled.title.isEmpty ? String(localized: "the tool") : "“\(settled.title)”"
            transientHint = String(localized: "Hermes stopped waiting for your answer and denied \(what).")
        }
    }

    /// Invoked with the `requestId` of every queued permission request
    /// that `clearPendingPermissions()` drops, so the owner can answer
    /// the agent's still-open `session/request_permission` JSON-RPC
    /// call with the ACP `cancelled` outcome.
    ///
    /// Injected rather than held as a client reference: this view model
    /// lives in ScarfCore and has no `ACPClient` — `ChatViewModel` owns
    /// that and wires this up. Unset (`nil`) degrades to the old
    /// clear-only behaviour, which is what the previews, tests and the
    /// iOS lightweight client get.
    @ObservationIgnored
    public var permissionCanceller: ((Int) -> Void)?

    /// Drop every queued request. Used on the paths where the turn they
    /// belong to is over (prompt complete, cancel, disconnect, session
    /// reset) — nobody is listening for the answer any more, and
    /// presenting a leftover on the NEXT turn would ask the user about
    /// work that already finished.
    ///
    /// Dropping them from our queue is only HALF the job: each one is an
    /// outstanding JSON-RPC request the agent is still blocked on. This
    /// used to only `removeAll()`, so the tool call sat waiting for a
    /// response that could never arrive — on the `handlePromptComplete`
    /// path (the one reachable while the connection is still healthy)
    /// that wedges the agent-side tool indefinitely. Every dropped
    /// request is now CANCELLED first, which is the ACP-correct answer
    /// for "the user was never asked".
    public func clearPendingPermissions() {
        let dropped = permissionQueue
        permissionQueue.removeAll()
        guard let permissionCanceller else { return }
        for request in dropped {
            permissionCanceller(request.requestId)
        }
    }

    /// Mutated to trigger a scroll-to-bottom in the message list.
    public var scrollTrigger = UUID()

    /// True while the assistant hasn't yet emitted a complete reply
    /// for the latest user prompt. Renders the prominent "Agent is
    /// thinking…" indicator in the chat. Flips false as soon as we've
    /// finalized an assistant message with content — even if the ACP
    /// `promptComplete` event hasn't arrived yet (Hermes auxiliary
    /// work like title generation delays that event).
    public var isGenerating: Bool {
        isAgentWorking && !isPostProcessing
    }

    /// True while ACP hasn't closed out the prompt but the assistant
    /// has already finalized a reply the user can see. Renders a
    /// subtle "Finishing up…" pill instead of the prominent spinner.
    /// Avoids the pass-1 M7 #4 UX where users stared at "Agent is
    /// working…" forever because `promptComplete` was held up by
    /// auxiliary server-side work.
    public var isPostProcessing: Bool {
        guard isAgentWorking else { return false }
        guard let last = messages.last else { return false }
        return last.isAssistant && !last.content.isEmpty
    }

    // MARK: - Error banner state (shared macOS + iOS)

    /// Human-readable error message shown in the chat's error banner.
    /// Nil = no active error. Populated from `recordACPFailure(...)`
    /// (throws from ACP ops) and from `handlePromptComplete` when the
    /// response's `stopReason` is `"error"` (non-retryable provider
    /// failures like Nous Portal HTTP 404 for an unknown model —
    /// pass-1 M7 #2).
    public var acpError: String? {
        // Belongs to the failure that set it.
        didSet { acpErrorDiscardIDs = [] }
    }

    /// The lost turns a gateway's `unknown_execution:` refusal named, for the
    /// banner's offer to send `/discard <id>`. Empty for any other failure.
    public private(set) var acpErrorDiscardIDs: [String] = []

    /// The failure just recorded carries no text from the server (a `-32603`
    /// with no details, a request timeout): a prompt's banner gets the
    /// fallback hint for it (`handlePromptComplete`).
    @ObservationIgnored
    private var acpFailureHasNoServerText = false

    /// Short hint derived from the error + stderr tail (e.g.
    /// "set ANTHROPIC_API_KEY" or "pick a different model — this
    /// one isn't in the provider's catalog"). Shown above the raw
    /// error in the banner when present. Classified by
    /// `ACPErrorHint.classify(errorMessage:stderrTail:)`.
    public var acpErrorHint: String?

    /// Tail of stderr captured from `hermes acp` at the time of the
    /// failure. Shown in a collapsible "Show details" section so
    /// users can copy-paste the raw output into a bug report.
    public var acpErrorDetails: String?

    /// Lowercase OAuth provider name (`"nous"`, `"claude"`, …) when the
    /// most recent failure was an OAuth refresh-revocation Hermes asked
    /// the user to fix via re-authentication. Drives the chat banner's
    /// "Re-authenticate" button. Nil for any other failure mode.
    public var acpErrorOAuthProvider: String?

    /// Optional stderr-tail provider the controller can hook up when it
    /// creates the ACPClient. Used by `handlePromptComplete` to enrich
    /// the error banner on non-retryable stopReasons. The closure is
    /// called async so callers can await `ACPClient.recentStderr`
    /// without blocking the MainActor. Defaults to nil (no stderr in
    /// banner, just the hint fallback).
    public var acpStderrProvider: (@Sendable () async -> String)?

    /// Clear the error triplet. Call on session reset / new chat /
    /// successful new prompt so stale errors don't linger.
    public func clearACPErrorState() {
        acpError = nil
        acpErrorHint = nil
        acpErrorDetails = nil
        acpErrorOAuthProvider = nil
    }

    /// Populate the error triplet from a thrown Error + the ACPClient
    /// we can query for recent stderr. Safe to call from anywhere
    /// that catches an ACP op failure.
    ///
    /// Swallows `CancellationError` silently — it's how Swift's task
    /// tree signals cooperative cleanup (e.g. when startResuming
    /// tears down a prior live session via stop(), the event-task
    /// awaits throw as they unwind). That's expected plumbing, not a
    /// user-visible failure — showing "The operation couldn't be
    /// completed (Swift.CancellationError)" in the chat banner would
    /// alarm users whose session actually loaded fine. Pass-2 UX fix.
    public func recordACPFailure(_ error: Error, client: ACPClient?) async {
        if error is CancellationError { return }
        if (error as NSError).domain == NSURLErrorDomain, (error as NSError).code == NSURLErrorCancelled {
            return
        }
        let msg = error.localizedDescription
        let stderrTail = await client?.recentStderr ?? ""
        let cls = ACPErrorHint.classify(
            errorMessage: msg, stderrTail: stderrTail,
            missingPlugins: HermesLeftCorePlugin.knownMissing(context: context))
        acpError = msg
        acpErrorHint = cls?.hint
        // Hermes's full text first (the banner shows only its lead), then
        // the ACP process's stderr tail.
        let details = [ACPClientError.fullServerDetails(error), stderrTail.isEmpty ? nil : stderrTail]
            .compactMap { $0 }
            .joined(separator: "\n\n")
        acpErrorDetails = details.isEmpty ? nil : details
        acpErrorOAuthProvider = cls?.oauthProvider
        acpFailureHasNoServerText = !ACPClientError.carriesServerText(error)
        if let lost = ACPClientError.lostTurnRefusal(error) {
            acpErrorHint = lost.hint
            acpErrorDiscardIDs = lost.discardIDs
        }
    }

    /// Populate the error triplet when `handlePromptComplete` sees a
    /// non-`end_turn` stopReason (i.e. the provider rejected the
    /// prompt and Hermes correctly surfaced it via ACP). The hint
    /// classifier reads the stderr tail; for stopReason="error" cases
    /// the tail typically contains the provider's HTTP status + reason.
    public func recordPromptStopFailure(stopReason: String, client: ACPClient?) async {
        let msg = "Prompt ended without a response (stopReason: \(stopReason))."
        let stderrTail = await client?.recentStderr ?? ""
        let cls = ACPErrorHint.classify(
            errorMessage: msg, stderrTail: stderrTail,
            missingPlugins: HermesLeftCorePlugin.knownMissing(context: context))
        acpError = msg
        acpErrorHint = cls?.hint ?? Self.fallbackHint(for: stopReason)
        acpErrorDetails = stderrTail.isEmpty ? nil : stderrTail
        acpErrorOAuthProvider = cls?.oauthProvider
    }

    /// Same as `recordPromptStopFailure` but pulls stderr from the
    /// `acpStderrProvider` closure the controller registered. Used by
    /// `handlePromptComplete` where we don't have direct ACPClient
    /// access.
    private func recordPromptStopFailureUsingProvider(stopReason: String) async {
        let msg = "Prompt ended without a response (stopReason: \(stopReason))."
        let stderrTail = await acpStderrProvider?() ?? ""
        let cls = ACPErrorHint.classify(
            errorMessage: msg, stderrTail: stderrTail,
            missingPlugins: HermesLeftCorePlugin.knownMissing(context: context))
        acpError = msg
        acpErrorHint = cls?.hint ?? Self.fallbackHint(for: stopReason)
        acpErrorDetails = stderrTail.isEmpty ? nil : stderrTail
        acpErrorOAuthProvider = cls?.oauthProvider
    }

    private static func fallbackHint(for stopReason: String) -> String? {
        switch stopReason {
        case "error":    return "The provider returned an error. Check the details below — often the configured model isn't in the provider's catalog."
        case "refusal":  return "The session may have been cleared on the server. Start a new chat to continue."
        case "max_tokens": return "The response was cut off before any content was produced. Try a shorter prompt or raise the max-tokens limit in Settings."
        default: return nil
        }
    }

    // Cumulative ACP token tracking, accumulated from each prompt result.
    //
    // Since Hermes v2026.7.1 state.db DOES carry ACP token counts — the ACP
    // path runs through the same `queue_token_counts` chokepoint as the CLI
    // (`agent/turn_usage.py` → `hermes_state_usage.py`), so `SessionInfoBar`
    // prefers the DB value whenever it is non-zero. This accumulator stays
    // for the two cases the DB cannot cover: MID-TURN display (state.db is
    // only written at turn boundaries) and pre-v2026.7.1 hosts, where the
    // ACP rows really were zero.
    public private(set) var acpInputTokens = 0
    public private(set) var acpOutputTokens = 0
    public private(set) var acpThoughtTokens = 0
    public private(set) var acpCachedReadTokens = 0
    /// Running count of context compactions Hermes has performed on this
    /// session. Surfaced as the `🗜 ×N` chip in `SessionInfoBar` when > 0
    /// and `HermesCapabilities.hasContextCompressionCount` is true.
    ///
    /// **Always 0 over ACP today** — no Hermes tag puts a compression count
    /// in the `session/prompt` usage payload (`acp_adapter/server.py:325-336`
    /// @ v2026.3.30, `:917-924` @ v2026.9.7), so the chip never fires. The
    /// plumbing is kept for a future field: each response would carry the
    /// latest server-side total, so we replace (with a `max` guard) rather
    /// than accumulate.
    public private(set) var acpCompressionCount = 0

    /// Slash commands advertised by the ACP server via `available_commands_update`.
    ///
    /// `quick_commands` from `config.yaml` are deliberately NOT a menu
    /// source. Hermes's ACP adapter never reads them: its command table is
    /// `acp_adapter/commands.py:53-80` and an unknown name returns `None`
    /// (`:103-104`), so the literal `/name` falls through to the model as an
    /// ordinary prompt (`acp_adapter/server.py:827-837` @ v2026.9.24). Only
    /// the CLI (`cli.py:1219-1233`), the messaging gateway
    /// (`gateway/run_inbound.py:812,1033`) and the TUI gateway run them. The
    /// menu used to offer them as "Run: <cmd>", which never ran anything.
    public private(set) var acpCommands: [HermesSlashCommand] = []
    /// Project-scoped, Scarf-managed commands at
    /// `<project>/.scarf/slash-commands/<name>.md`. Loaded by
    /// `loadProjectScopedCommands(at:)` when a project chat starts; cleared
    /// on `reset()`. The full `ProjectSlashCommand` payload is kept here
    /// (not just the surface metadata) because expansion happens in
    /// `ChatViewModel.sendPrompt` and needs the body + model override.
    public private(set) var projectScopedCommands: [ProjectSlashCommand] = []

    /// Global Scarf-managed commands at `~/.hermes/scarf/slash-commands/<name>.md`.
    /// Populated from `BuiltinSlashCommands.bundle` on app launch by
    /// `SlashCommandBootstrapService` and refreshed on each session start
    /// via `loadGlobalScopedCommands()`. Available in EVERY chat (pre-
    /// session, global, project-scoped), not just project chats — that's
    /// the whole point of the global vs. project-scoped split. Per-project
    /// commands of the same name win over global via `availableCommands`'
    /// dedup logic.
    public private(set) var globalScopedCommands: [ProjectSlashCommand] = []

    /// The ACP-native commands that don't interrupt the current turn:
    /// `/steer` (apply guidance after the next tool call without aborting)
    /// and `/queue` (run a prompt after the current turn finishes).
    ///
    /// **Floor v0.13 (`v2026.5.7`), not v2026.4.23.** Both names enter
    /// `HermesACPAgent._SLASH_COMMANDS` together — the dict is
    /// `acp_adapter/server.py:163-173` @ `v2026.5.7`, `steer` at `:170` and
    /// `queue` at `:171` — and `acp_adapter/` at `v2026.4.30` has neither.
    /// (At `v2026.9.7` the roster has moved to `acp_adapter/commands.py`,
    /// `steer` at `:55` and `queue` at `:60`; the FLOOR is what this line
    /// is about, so it cites the tag the names arrived at.) The gates are ``HermesCapabilities
    /// .hasACPSteer`` and ``HermesCapabilities.hasACPQueue``, applied in
    /// `availableCommands` — this list is unfiltered.
    ///
    /// **They do not "no-op gracefully" below the floor.** An ACP name the
    /// adapter does not know is not an error: `_handle_slash` returns `None`
    /// and the raw text falls through to the LLM as a prompt
    /// (`acp_adapter/commands.py:88-95` @ `v2026.9.7`). A dead row therefore
    /// burns a turn asking the model about "/steer", which is why the
    /// capability gate is load-bearing rather than cosmetic.
    ///
    /// `/goal` and `/subgoal` are deliberately NOT here — and since P55
    /// neither is their optimistic mirror; see
    /// ``acpUnhandledSlashNotice(name:)``.
    // NOTE: `/goal` and `/subgoal` are NOT advertised here. The ACP
    // adapter's `_COMMANDS` table has never carried either name at ANY
    // tag (`acp_adapter/commands.py:44-66` @ `v2026.9.7`;
    // `acp_adapter/server.py:163-173` @ `v2026.5.7`), so over ACP the text
    // falls through to the model as an ordinary prompt (`commands.py:94-95`).
    public static let nonInterruptiveCommands: [HermesSlashCommand] = [
        HermesSlashCommand(
            name: "steer",
            description: "Nudge the agent mid-run (applies after the next tool call)",
            argumentHint: "<guidance>",
            source: .acpNonInterruptive
        ),
        HermesSlashCommand(
            name: "queue",
            description: "Queue a prompt to run after the current turn",
            argumentHint: "<text>",
            source: .acpNonInterruptive
        )
    ]

    /// The slash command name that compresses the conversation on THIS host,
    /// without a leading slash: `"compress"` at/above v0.19.1, `"compact"`
    /// below it (and on an undetected host).
    ///
    /// Scarf's chat composer speaks ACP, and the ACP adapter renamed the
    /// command mid-window with no alias in either direction — so sending the
    /// other spelling does not error, it falls through to the LLM and burns a
    /// turn. See ``HermesCapabilities/hasACPCompressSpelling`` for the
    /// per-tag evidence.
    public static func compressSlashName(capabilities: HermesCapabilities) -> String {
        capabilities.hasACPCompressSpelling ? "compress" : "compact"
    }

    /// The full text the compress gesture sends, focus topic optional —
    /// `/compress`, `/compact`, or either with a trailing focus topic.
    public static func compressSlashCommand(
        capabilities: HermesCapabilities,
        focus: String = ""
    ) -> String {
        let name = compressSlashName(capabilities: capabilities)
        let trimmed = focus.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "/\(name)" : "/\(name) \(trimmed)"
    }

    /// Static fallback commands Hermes ACP always supports but only
    /// advertises via `available_commands_update` after `session/new` —
    /// not after `session/load`. Without this fallback, resumed sessions
    /// (and "no active session" cold starts) showed an artificially
    /// sparse menu. With this list, the menu is discoverable everywhere;
    /// when the ACP-advertised version arrives, dedupe-by-name in
    /// `availableCommands` ensures the canonical (richer description,
    /// authoritative argument hint) entry wins.
    ///
    /// The roster is the ACP adapter's own surface and nothing else — P34
    /// walked `acp_adapter/` across every `v2026.*` tag that ships one
    /// (v2026.3.17 / 0.3.0 is the first; v2026.3.12 / 0.2.0 has no adapter):
    /// `help model tools context reset compact|compress steer queue version`
    /// and never anything more. `_SLASH_COMMANDS` at
    /// `acp_adapter/server.py:453-463` @ v2026.7.20 becomes
    /// `SlashCommandsMixin._COMMANDS` at `acp_adapter/commands.py:44-66`
    /// @ v2026.9.7, with `_available_commands()` (`:69-74`) advertising
    /// exactly those. An unknown name is not an error — it returns `None`
    /// and the text falls through to the LLM (`commands.py:88-95`), so a
    /// dead row silently burns a turn.
    ///
    /// The set does NOT split on whether a session is active — it used to,
    /// and the doc described that split long after P2 of the projects fix
    /// removed it. Every row below is returned in both states; the
    /// session-only ones are surfaced ALWAYS and greyed PRE-SESSION, because
    /// the chat view hands the menu `disabledCommandNames` from
    /// ``sessionRequiredCommandNames``. Hiding them outright made the menu
    /// look broken on a fresh launch. (The `hasActiveSession` parameter this
    /// function used to take was never read; it is gone.)
    ///
    /// - **`/new`**: it is
    ///   CLIENT-SIDE — `clientSideSlashCommand(for:)` intercepts it before
    ///   the wire (the adapter has never had a `new`); it's the "open a
    ///   session" affordance and arms the v0.13+ `[<name>]` argument hint
    ///   via `hasNewWithSessionName`.
    /// - **Session-REQUIRING**, all sent to the transport verbatim and
    ///   all dispatched by the adapter on every supported host (they are in
    ///   `_SLASH_COMMANDS` from v2026.3.17, below Scarf's v0.6.0 floor, so
    ///   no capability flag applies): `/help`, `/model`, `/tools`,
    ///   `/context`, `/reset`, the version-appropriate
    ///   `/compact`-or-`/compress` (see ``compressSlashName(capabilities:)``),
    ///   `/version`. Each needs a live session, which is what
    ///   ``sessionRequiredCommandNames`` greys out — not what this function
    ///   filters.
    ///
    /// Deliberately NOT here (P34): `clear`, `cost`, `reload-skills`,
    /// `exit`, `yolo`, `sessions`, `codex-runtime`. None is an ACP name at
    /// any tag. `cost` has never existed anywhere (the CLI verb is `usage`,
    /// `hermes_cli/commands.py:277` @ v2026.9.7); `clear` (`:58`) and
    /// `exit` (`:302-303`, an alias of `quit`) are `cli_only` terminal
    /// commands; `reload-skills` (`:259-260`), `sessions` (`:148`),
    /// `codex-runtime` (`:156-158`) and `yolo` (`:181`) are CLI/gateway
    /// CommandDefs the ACP adapter does not wire. `/reset` ("Clear
    /// conversation history") is the ACP replacement for the `/clear`
    /// gesture users knew. `retry` and `undo` (gh#147) are CLI/gateway
    /// only too; they are intercepted rather than listed — see
    /// ``cliOnlySlashNames``. From v0.22.3 gateway-backed ACP advertises
    /// and serves both (``HermesCapabilities/hasGatewayRewindCommands``);
    /// there they reach the menu from `available_commands_update`, sent on
    /// every attach (`_after_attach`, acp_adapter/gateway_server.py:316-320
    /// @ v0.22.5), and are not intercepted. `title` IS listed, as a
    /// client-side command.
    public static func alwaysAvailableCommands(
        capabilities: HermesCapabilities
    ) -> [HermesSlashCommand] {
        var result: [HermesSlashCommand] = [
            HermesSlashCommand(
                name: "new",
                description: "Start a new chat session",
                argumentHint: capabilities.hasNewWithSessionName ? "[<name>]" : nil,
                source: .alwaysAvailable
            ),
            // CLIENT-SIDE (gh#147), like `/new`: `clientSideSlashCommand`
            // turns it into `hermes sessions rename`, which exists at every
            // tagged Hermes (see the removed `hasSessionsRename` note in
            // HermesCapabilities), so no capability flag. Greyed pre-session
            // via ``sessionRequiredCommandNames``.
            HermesSlashCommand(
                name: "title",
                description: "Rename this chat",
                argumentHint: "<name>",
                source: .alwaysAvailable
            )
        ]
        // P2 of the projects-feature fix: pre-session, surface the agent
        // commands too — greyed out in the menu (the chat view supplies
        // `disabledCommandNames` from `sessionRequiredCommandNames`) so the
        // user sees what's available once they open a chat instead of an
        // apparently-empty menu. Hiding them entirely made the menu look
        // broken on fresh app launches.
        result.append(contentsOf: [
            HermesSlashCommand(
                name: "help",
                description: "Show available commands",
                argumentHint: nil,
                source: .alwaysAvailable
            ),
            HermesSlashCommand(
                name: "model",
                description: "Switch the active model",
                argumentHint: "[<model>]",
                source: .alwaysAvailable
            ),
            HermesSlashCommand(
                name: "tools",
                description: "Manage tool availability",
                argumentHint: nil,
                source: .alwaysAvailable
            ),
            HermesSlashCommand(
                name: "context",
                description: "Show conversation message counts by role",
                argumentHint: nil,
                source: .alwaysAvailable
            ),
            HermesSlashCommand(
                name: "reset",
                description: "Clear conversation history",
                argumentHint: nil,
                source: .alwaysAvailable
            ),
            // The SPELLING is version-dependent, and the table that decides
            // it is the ACP adapter's — not `hermes_cli/commands.py`, which
            // the chat composer never talks to. ACP's `_SLASH_COMMANDS` says
            // `compact` through v2026.7.20 (0.19.0) and `compress` from
            // v2026.7.30 (0.19.1), with no alias either way, so the wrong
            // spelling falls through to the LLM and nothing compresses. See
            // ``HermesCapabilities/hasACPCompressSpelling`` for the 32-tag
            // walk; on a v0.12 host the TUI's unrelated `/compact` display
            // toggle (`tui_gateway/server.py:3846` `_TUI_EXTRA` at
            // v2026.4.30) is a different surface again.
            HermesSlashCommand(
                name: Self.compressSlashName(capabilities: capabilities),
                description: "Compress the conversation history",
                argumentHint: nil,
                source: .alwaysAvailable
            ),
            HermesSlashCommand(
                name: "version",
                description: "Show Hermes version",
                argumentHint: nil,
                source: .alwaysAvailable
            )
        ])
        return result
    }

    /// Capability snapshot the chat surface uses to filter
    /// `availableCommands`. Set by the chat controller (Mac
    /// `ChatViewModel`, iOS `ChatController`) at session-start time and
    /// kept fresh via the `HermesCapabilitiesStore` env binding. Default
    /// `.empty` means "no v0.13 surfaces" — pre-v0.13 hosts and harness
    /// scenarios (Previews, smoke tests) never expose `/goal` or
    /// `/queue` until the controller publishes a real capabilities
    /// value. `@ObservationIgnored` so capability refreshes don't trash
    /// the streaming-message render budget; controllers call
    /// `publishCapabilities(_:)` once per refresh tick.
    @ObservationIgnored
    public var capabilitiesGate: HermesCapabilities = .empty

    /// Optimistic mirror of prompts the user has queued via `/queue …`
    /// while a turn is in flight. Hermes is the authoritative owner
    /// server-side; this list drives the chat-header chip + popover and
    /// drains FIFO via `popQueuedPrompt()` when a turn completes.
    /// Best-effort: if Hermes' server-side queue gets out of sync
    /// (deferred prompt aborted, dropped on disconnect) the user sees a
    /// stale chip until their next interaction.
    public private(set) var queuedPrompts: [HermesQueuedPrompt] = []

    /// Transient hint shown above the composer, e.g. "Guidance queued —
    /// applies after the next tool call." for `/steer`. The chat view
    /// auto-clears it after a short delay (handled in the view); the
    /// model just owns the value.
    public var transientHint: String?

    /// Wall-clock start time of the current agent turn. Set when a fresh
    /// user prompt enters an idle session (not for `/steer` which sends
    /// during an active turn); cleared only when the WHOLE turn ends
    /// (`closeTurnStopwatch` — prompt complete, cancel, connection lost),
    /// never by a per-segment `finalizeStreamingMessage` (that runs once
    /// per tool call). v2.5; turn-scoped since #148.
    private var currentTurnStart: Date?

    /// Id of the most recent assistant message finalized during the
    /// in-flight turn — where the turn's one duration pill lands when
    /// the turn ends. Nil until the turn's first segment finalizes.
    private var turnLastAssistantId: Int?

    /// Durations measured live in this VM (stopwatch), keyed by the
    /// turn's LAST assistant message's local id.
    private var liveTurnDurations: [Int: TimeInterval] = [:]

    /// Wall-clock duration of completed assistant turns, keyed by the
    /// turn's last assistant message id — one entry per turn. Merges the
    /// live stopwatch (`liveTurnDurations`, wins on a clash) with
    /// durations derived from state.db timestamps for loaded history
    /// (`derivedHistoryTurnDurations`, #148). Recomputed in
    /// `buildMessageGroups`; cleared on `reset()`.
    public private(set) var turnDurations: [Int: TimeInterval] = [:]

    /// Look up a completed turn's duration. Nil for the streaming
    /// placeholder, for non-final messages of a turn, and for history
    /// whose timestamps are missing or implausible.
    public func turnDuration(forMessageId id: Int) -> TimeInterval? {
        turnDurations[id]
    }

    /// Format a duration as a compact stopwatch label used by the chat
    /// UI: `0.8s`, `4.2s`, `1m 12s`. Sub-second values render with one
    /// decimal place; ≥60s switches to `<m>m <s>s`.
    public static func formatTurnDuration(_ seconds: TimeInterval) -> String {
        if seconds < 60 {
            return String(format: "%.1fs", seconds)
        }
        let totalSeconds = Int(seconds.rounded())
        let minutes = totalSeconds / 60
        let remainder = totalSeconds % 60
        return "\(minutes)m \(remainder)s"
    }

    /// Format a running turn's elapsed time for the live "Working · 0:12"
    /// indicator (#145): whole seconds as `m:ss`, `h:mm:ss` from an hour.
    /// Whole seconds only — the indicator ticks at 1 Hz, so a decimal
    /// would just flicker. Negative input (clock skew) clamps to `0:00`.
    public static func formatElapsedClock(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%d:%02d", minutes, secs)
    }

    /// Merged slash-menu list. Precedence: **ACP > project-scoped >
    /// global Scarf** (most specific source wins). No `quick_commands` —
    /// see `acpCommands`.
    /// De-duplicated by name. Non-interruptive ACP commands (`/steer`)
    /// are always appended at the end so they don't crowd the more
    /// frequently-used options.
    public var availableCommands: [HermesSlashCommand] {
        let acpNames = Set(acpCommands.map(\.name))
        let projectAsHermes: [HermesSlashCommand] = projectScopedCommands
            .filter { !acpNames.contains($0.name) }
            .map { cmd in
                HermesSlashCommand(
                    name: cmd.name,
                    description: cmd.description,
                    argumentHint: cmd.argumentHint,
                    source: .projectScoped
                )
            }
        let projectNames = Set(projectAsHermes.map(\.name))
        // Global Scarf commands sit BELOW project-scoped in the
        // precedence chain — a project that authors its own `scarf-help`
        // wins over the bundled one. Surface them with the same
        // `.projectScoped` source for now (no UI distinction between
        // project and global yet); add a dedicated `.globalScarf`
        // source enum case if/when we want to differentiate them in
        // the row chrome.
        let globalAsHermes: [HermesSlashCommand] = globalScopedCommands
            .filter { !acpNames.contains($0.name) && !projectNames.contains($0.name) }
            .map { cmd in
                HermesSlashCommand(
                    name: cmd.name,
                    description: cmd.description,
                    argumentHint: cmd.argumentHint,
                    source: .projectScoped
                )
            }
        let globalNames = Set(globalAsHermes.map(\.name))
        let occupied = acpNames
            .union(projectNames)
            .union(globalNames)
        // Capability gate: BOTH non-interruptive rows are v0.13 ACP
        // surfaces — `steer` and `queue` are adjacent lines in the
        // adapter's command dict and arrived at the same tag
        // (`acp_adapter/server.py:170`/`:171` @ `v2026.5.7`, neither present
        // at `v2026.4.30`). `/steer` used to fall through this switch's
        // `default: return true` on the strength of a CLI/TUI-era "works on
        // v0.11+" note, so a pre-v0.13 host was offered a name its adapter
        // has never dispatched — and over ACP that is not an error:
        // `_handle_slash_command` returns `None` and the text goes to the
        // LLM, burning a turn (P34's lesson, applied to the row it missed).
        //
        // What stays unchanged: on a host AT or above the floor `/steer` is
        // surfaced even with no session (P2 of the projects-feature fix —
        // `disabledSlashCommandNames` greys it with an "Available once a
        // chat is open" tooltip instead of hiding it, so a fresh launch does
        // not show an empty menu). `/goal` and `/subgoal`
        // are NOT in `nonInterruptiveCommands` (gateway-only, not advertised
        // by the ACP adapter), so they never reach this filter.
        let supported: [HermesSlashCommand] = Self.nonInterruptiveCommands.filter {
            Self.nonInterruptiveSlashIsDispatched($0.name, capabilities: capabilitiesGate)
        }
        let nonInterruptive = supported.filter { !occupied.contains($0.name) }
        // Static fallbacks. `/new` always shows; the rest of the agent-
        // level command set (`/help`, `/model`, `/tools`, `/context`,
        // `/reset`, the version-appropriate `/compact`-or-`/compress`,
        // `/version` — the ACP adapter's own roster, see
        // `alwaysAvailableCommands`) only when a
        // session is active — Hermes ACP doesn't re-emit
        // `available_commands_update` after `session/load`, so without
        // this fallback resumed sessions showed an artificially sparse
        // menu. Deduped against ACP / project / quick names so once a
        // session starts and the ACP server advertises its richer
        // versions, the ACP-sourced entry wins.
        noteSlashCommandFallbackIfNeeded()
        let alwaysAvailable = Self.alwaysAvailableCommands(capabilities: capabilitiesGate)
            .filter { !occupied.contains($0.name) }
        return acpCommands + projectAsHermes + globalAsHermes + nonInterruptive + alwaysAvailable
    }

    /// Publish a fresh capabilities snapshot from the controller.
    /// Called whenever `HermesCapabilitiesStore.capabilities` changes
    /// (initial detection, post-refresh, server switch). The chat input
    /// bar's slash menu re-reads `availableCommands` lazily, so this is
    /// just a stored-value swap — no observable churn.
    public func publishCapabilities(_ caps: HermesCapabilities) {
        capabilitiesGate = caps
    }

    /// Seed `acpCommands` from another chat's last known set (Mac parallel
    /// chats: a window holds several chats, each with its own view model).
    /// Hermes advertises its commands once per process and does not re-emit
    /// them on `session/load`, which is why `reset()` keeps them; a fresh
    /// view model would otherwise sit on the fallback list for a resumed
    /// session. Only fills an empty list — anything the agent advertised to
    /// this chat wins, and a later `available_commands_update` replaces it.
    public func seedACPCommands(_ commands: [HermesSlashCommand]) {
        guard acpCommands.isEmpty else { return }
        acpCommands = commands
    }

    /// Append an optimistically-queued prompt to the local mirror
    /// (driven by `/queue <text>`). No-op for empty / whitespace input.
    public func recordQueuedPrompt(text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        queuedPrompts.append(HermesQueuedPrompt(text: trimmed))
    }

    /// Per-session edit auto-approval mode (Hermes v0.15+ ACP
    /// `session/set_mode`). Optimistic mirror — the chat-header picker
    /// flips this immediately on tap and `ChatViewModel.switchApprovalMode`
    /// reverts it if the RPC fails. Defaults to `.default` (ask before
    /// edits); reset on every session boundary so a resumed/new session
    /// doesn't inherit a stale mode. Hermes owns the authoritative value
    /// server-side.
    ///
    /// **Known limitation:** this is a local indicator, not synced from the
    /// `session/new`/`session/load` response. A fresh session genuinely
    /// starts at `.default` (correct), but a *resumed* session whose mode
    /// was changed elsewhere (a prior Scarf run, the TUI) will display
    /// `.default` until the user re-selects. This is display-only —
    /// actual edit prompting is driven by Hermes regardless of this chip.
    /// Syncing from the response would require surfacing the advertised
    /// `modes`/current-mode out of `ACPClient.newSession` (deferred).
    public var activeApprovalMode: ACPApprovalMode = .default

    /// The session's latest gateway-backed ACP `configOptions` (v0.22.6+):
    /// from the new/load reply, every `config_option_update`, and each
    /// `session/set_config_option` reply. Always the full list Hermes last
    /// sent; empty on hosts without it.
    public private(set) var acpConfigOptions: [ACPConfigOption] = []

    /// Adopt a full `configOptions` list. Ignored off gateway-backed ACP
    /// (the in-process server's `set_config_option` answers `[]`).
    public func applyConfigOptions(_ options: [ACPConfigOption]) {
        guard capabilitiesGate.hasGatewayBackedACP, capabilitiesGate.hasACPConfigOptions else { return }
        if acpConfigOptions != options { acpConfigOptions = options }
    }

    /// The reasoning-effort / service-tier pickers to draw (C1 gated).
    public var configPickers: [ACPConfigOption] {
        ACPConfigOption.visiblePickers(acpConfigOptions, capabilities: capabilitiesGate)
    }

    /// Drain the next queued prompt off the local mirror, FIFO. Called
    /// from `handlePromptComplete` once a turn settles — Hermes runs
    /// the actual queued prompt server-side; popping here keeps the
    /// header chip count honest. Returns the popped prompt for any
    /// caller that wants to log it; the chat UI ignores the return.
    @discardableResult
    public func popQueuedPrompt() -> HermesQueuedPrompt? {
        queuedPrompts.isEmpty ? nil : queuedPrompts.removeFirst()
    }

    /// True when `text` is a non-interruptive command that should NOT
    /// flip `isAgentWorking` to true on send. Used by the Mac/iOS chat
    /// view models to skip the "agent working" overlay change for
    /// `/steer` (the agent's still on its current turn).
    public func isNonInterruptiveSlash(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("/") else { return false }
        let withoutSlash = trimmed.dropFirst()
        let name: String
        if let space = withoutSlash.firstIndex(of: " ") {
            name = String(withoutSlash[..<space])
        } else {
            name = String(withoutSlash)
        }
        return Self.nonInterruptiveCommands.contains { $0.name == name }
    }

    /// Whether the host's ACP adapter will DISPATCH this non-interruptive
    /// slash name, rather than hand the raw text to the LLM.
    ///
    /// The one predicate behind both the slash-menu roster
    /// (``availableCommands``) and the typed-command path
    /// (``isDispatchedNonInterruptiveSlash(_:)``) — they used to answer the
    /// floor question independently, and only the roster asked it. `steer`
    /// and `queue` are adjacent lines in the adapter's command dict and
    /// arrived at the same tag (`acp_adapter/server.py:170`/`:171` @
    /// `v2026.5.7`; `acp_adapter/` at `v2026.4.30` has neither).
    ///
    /// `nil` and any other name answer `true`: this asks "is THIS name
    /// floored", not "is this a slash command".
    public static func nonInterruptiveSlashIsDispatched(
        _ name: String?,
        capabilities: HermesCapabilities
    ) -> Bool {
        switch name {
        case "queue":   return capabilities.hasACPQueue
        case "steer":   return capabilities.hasACPSteer
        default:        return true
        }
    }

    /// True when `text` is a non-interruptive command **this host will
    /// actually dispatch**. The capability-aware twin of
    /// ``isNonInterruptiveSlash(_:)``, and the one the send paths use.
    ///
    /// Below the v0.13 floor a typed `/steer` / `/queue` is not an error and
    /// not a no-op: `_handle_slash_command` returns `None` for a name outside
    /// `_COMMANDS` and the raw text falls through to the LLM as an ordinary
    /// prompt (`acp_adapter/commands.py:88-95` @ `v2026.9.7`). It therefore
    /// burns a real turn — which must show the normal working indicator and
    /// must NOT paint a queue chip or a "runs after current turn" hint
    /// (round-4 decision 12).
    public func isDispatchedNonInterruptiveSlash(_ text: String) -> Bool {
        guard isNonInterruptiveSlash(text) else { return false }
        return Self.nonInterruptiveSlashIsDispatched(
            Self.parseSlashName(text).name,
            capabilities: capabilitiesGate
        )
    }

    /// The one-line notice shown when a typed non-interruptive slash went to
    /// the host as an ordinary prompt because its adapter has no such
    /// command (round-4 decision 12). `nil` for every name that IS
    /// dispatched, and for every name that was never non-interruptive.
    ///
    /// Deliberately says what happened rather than what to do: there is no
    /// remedy on this host short of upgrading Hermes, and the turn the user
    /// just spent is already running.
    public static func subFloorSlashNotice(
        name: String?,
        capabilities: HermesCapabilities
    ) -> String? {
        guard let name,
              nonInterruptiveCommands.contains(where: { $0.name == name }),
              !nonInterruptiveSlashIsDispatched(name, capabilities: capabilities)
        else { return nil }
        return String(localized: "This Hermes has no /\(name) — sent as an ordinary prompt.")
    }

    /// Slash names Scarf used to answer locally that the ACP adapter has
    /// never dispatched, at ANY tag — so on EVERY host the text reaches the
    /// model as an ordinary prompt.
    ///
    /// `goal` and `subgoal` ARE real Hermes commands — `/goal` in the TUI
    /// and gateway from `hermes_cli/commands.py:103` @ `v2026.5.7` and
    /// `/subgoal` from `v2026.5.16` — but Scarf's chat speaks ACP, and the
    /// adapter's command table has never carried either: `_COMMANDS` is
    /// `acp_adapter/commands.py:44-66` @ `v2026.9.7` and
    /// `_SLASH_COMMANDS` is `acp_adapter/server.py:163-173` @ `v2026.5.7`.
    /// Nine names in each — not the SAME nine (`compact` at `v2026.5.7`
    /// became `compress` by `v2026.9.7`) — but `goal` and `subgoal` are in
    /// neither roster at either tag. `_handle_slash_command`
    /// returns `None` for an unknown name and the raw text falls through to
    /// the LLM (`commands.py:94-95`).
    ///
    /// Until P55 both names had an optimistic client mirror (a goal pill, a
    /// subgoal count, "Goal locked" toasts) painting state no Hermes had
    /// been asked for. Round-6 decision 3 dropped the mirrors; this notice
    /// is what the `default:` arm says instead.
    public static let acpUnhandledSlashNames: Set<String> = ["goal", "subgoal"]

    /// The one-line notice for a name in ``acpUnhandledSlashNames``. `nil`
    /// for every other name, and on gateway-backed ACP
    /// (`HermesCapabilities.hasGatewayBackedACP`): there a registered
    /// command is never prompt text (`goal` / `subgoal` are registered,
    /// hermes_cli/commands.py:149,168 @ v0.22.5), so the notice would
    /// misstate what was sent. From v0.22.3 neither is in `ROUTES`
    /// (acp_adapter/gateway_commands.py:281-295 @ v0.22.5), so
    /// `run_command` (:21-30) forwards it to the owner's `slash.exec`
    /// (`_forward`, :90-106), whose report, notice or by-name refusal
    /// reaches the transcript as the command's reply. At v0.22.1 the prompt
    /// fails with `unsupported_command` instead (`slash_mutation`,
    /// hermes_cli/gateway_mutations.py:136-149; gateway_server.py:434-440
    /// @ v0.22.1), which surfaces as the chat's error banner.
    /// Every in-process adapter tag answers the same (see above).
    ///
    /// From v0.23.6 `subgoal` is RETIRED for `/goal add`
    /// (`RETIRED_COMMANDS`, hermes_cli/commands.py:402 @ v0.23.6), so
    /// `resolve_command` no longer knows it and gateway-backed ACP would hand
    /// it to the model as prompt text (`_slash_command`,
    /// acp_adapter/gateway_server.py:25-43 @ v0.23.6). This function never
    /// sees it there: ``clientSideSlashCommand(for:capabilities:)`` runs first
    /// on both send paths and intercepts it with
    /// ``retiredSlashNotice(name:capabilities:)``. `goal` stays registered.
    public static func acpUnhandledSlashNotice(
        name: String?,
        capabilities: HermesCapabilities = .empty
    ) -> String? {
        guard let name, acpUnhandledSlashNames.contains(name),
              !capabilities.hasGatewayBackedACP else { return nil }
        return String(localized: "Hermes chat has no /\(name) — sent as an ordinary prompt.")
    }

    /// Retired slash-command name → the invocation that replaced it, copied
    /// from `RETIRED_COMMANDS` (`hermes_cli/commands.py:382-410` @ v0.23.6;
    /// absent at v0.23.5). Keys are normalized (hyphen spelling). Hermes
    /// answers a retired name only on `slash.exec`
    /// (gateway/session_commands.py:455-456,480 @ v0.23.6) and the messaging
    /// path (gateway/run_inbound.py:645-648,903-913) — never over ACP, where
    /// `resolve_command` is nil for it and `_run_slash`
    /// (acp_adapter/gateway_server.py:763-767) submits the text to the model.
    /// So Scarf intercepts it (``clientSideSlashCommand(for:capabilities:)``).
    public static let retiredSlashCommands: [String: String] = [
        "set-home": "sethome",
        "platform": "platforms",
        "gateway": "platforms",
        "snapshot": "backup snapshot",
        "snap": "backup snapshot",
        "export": "backup export",
        "import": "backup import",
        "sessions": "resume",
        "session": "resume",
        "switch": "resume",
        "reload-mcp": "reload mcp",
        "reload-skills": "reload skills",
        "focus": "verbose focus",
        "battery": "statusbar battery",
        "indicator": "statusbar indicator",
        "egress": "status",
        "codex-runtime": "model --runtime",
        "hatch": "pet hatch",
        "generate-pet": "pet hatch",
        "subgoal": "goal add",
        "commands": "help",
        "topup": "billing topup",
        "subscription": "billing upgrade",
        "upgrade": "billing upgrade",
        "heartbeat": "loop … --later --forever",
        "hb": "loop … --later --forever",
        "proactive": "loop",
    ]

    /// Hermes's own notice for a retired name — `` `/<old>` is now `/<new>`. ``
    /// (`retired_command_notice`, hermes_cli/commands.py:449-454 @ v0.23.6;
    /// format asserted in tests/hermes_cli/test_retired_commands.py:36,43) —
    /// or nil below v0.23.6 (``HermesCapabilities/hasRetiredSlashCommands``)
    /// and for any other name. `name` is normalized like
    /// `normalize_command_name` (commands.py:413-416: trimmed, leading `/`s
    /// dropped, lowercased, `_` spelled `-`); a name still holding a `/` is a
    /// path, never a command (`_slash_command`, gateway_server.py:36-37).
    public static func retiredSlashNotice(
        name: String?,
        capabilities: HermesCapabilities
    ) -> String? {
        guard capabilities.hasRetiredSlashCommands,
              let old = retiredSlashKey(name) else { return nil }
        return cliOnlySlashNotice(name: old)
    }

    /// The normalized ``retiredSlashCommands`` key `name` spells, or nil.
    private static func retiredSlashKey(_ name: String?) -> String? {
        guard var key = name?.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        while key.hasPrefix("/") { key.removeFirst() }
        guard !key.contains("/") else { return nil }
        key = key.lowercased().replacingOccurrences(of: "_", with: "-")
        return retiredSlashCommands[key] == nil ? nil : key
    }

    /// Look up the full project-scoped command payload by slash trigger.
    /// `ChatViewModel.sendPrompt` calls this when the input matches a
    /// `.projectScoped` source and needs the body for client-side
    /// expansion. Searches project commands first (a project that
    /// authors `/scarf-help` should win over the bundled global one),
    /// then falls back to the global store so `/scarf-*` commands work
    /// in non-project chats too.
    public func projectScopedCommand(named name: String) -> ProjectSlashCommand? {
        if let cmd = projectScopedCommands.first(where: { $0.name == name }) {
            return cmd
        }
        return globalScopedCommands.first { $0.name == name }
    }

    // MARK: - Shared slash menu helpers

    /// Pull `(name, argTail)` out of a `/<name> [args]` invocation.
    /// Returns `(nil, "")` for non-slash input. Used by both the Mac and
    /// iOS send paths to special-case `/goal`, `/queue`, `/steer` before
    /// the wire send.
    public static func parseSlashName(_ text: String) -> (name: String?, args: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("/") else { return (nil, "") }
        let withoutSlash = trimmed.dropFirst()
        if let space = withoutSlash.firstIndex(of: " ") {
            return (
                name: String(withoutSlash[..<space]),
                args: String(withoutSlash[withoutSlash.index(after: space)...])
            )
        }
        return (name: String(withoutSlash), args: "")
    }

    /// Slash commands Scarf handles entirely on the client and that
    /// MUST NOT be forwarded to the ACP server. Hermes's ACP adapter
    /// does not intercept these — sending them as prompts routes them
    /// to the LLM, which responds in-character ("/new is a TUI slash
    /// command, type it in the TUI prompt"). Reported in TestFlight
    /// feedback ADyrlh (2026-05-11).
    public enum ClientSideSlashCommand: Sendable, Equatable {
        /// `/new [<name>]` — start a fresh chat session on the
        /// client. `name` is the trimmed argument tail; nil when the
        /// user typed bare `/new`. Pre-v0.13 hosts ignore the name
        /// even when Hermes does honor it.
        case newSession(name: String?)
        /// `/title <name>` — rename the CURRENT session through the same
        /// `hermes sessions rename` the chat list uses (gh#147). `title`
        /// is the trimmed argument tail; nil for a bare `/title`, which the
        /// send paths answer with a usage hint rather than a rename.
        /// `title` is a CLI/gateway command (`hermes_cli/commands.py`), not
        /// in the ACP adapter's `_COMMANDS`, so on the wire it would reach
        /// the model as an ordinary prompt.
        case renameSession(title: String?)
        /// `/retry` or `/undo` — real CLI/gateway commands the in-process
        /// ACP adapter never dispatches (gh#147). Never sent there: the
        /// model would get the literal text. Not produced on a host with
        /// ``HermesCapabilities/hasGatewayRewindCommands``, whose ACP serves
        /// both (see ``gatewayRewindSlashNames``). The send paths show
        /// ``RichChatViewModel/cliOnlySlashNotice(name:)`` instead. There is
        /// deliberately no client-side resend for `/retry` — Scarf can't
        /// drop the previous turn from Hermes's history, so a resend would
        /// duplicate it. Also a retired name on a v0.23.6+ host (normalized,
        /// e.g. `subgoal`), answered with Hermes's rename line.
        case cliOnly(name: String)
    }

    /// CLI/gateway commands users reach for in chat that the ACP adapter
    /// does not offer (`acp_adapter/commands.py` `_COMMANDS` is only help,
    /// model, tools, context, reset, compress, steer, queue, version).
    /// Intercepted and never sent; NOT listed in the slash menu — a row
    /// that can never be enabled is noise, and the typed name still gets
    /// the explanation.
    public static let cliOnlySlashNames: Set<String> = ["retry", "undo"]

    /// The names of ``cliOnlySlashNames`` that gateway-backed ACP serves
    /// itself from v0.22.3 (``HermesCapabilities/hasGatewayRewindCommands``):
    /// both run the session's `rewind` mutation (`ROUTES`,
    /// acp_adapter/gateway_commands.py:288-289 @ v0.22.5), so on such a host
    /// they go to the wire like any other command and the transcript then
    /// follows the rewind from state.db (``followRewindFromDB(wireText:)``).
    public static let gatewayRewindSlashNames: Set<String> = ["retry", "undo"]

    /// Whether `text` is a `/undo` or `/retry` this host serves over ACP.
    public static func isGatewayRewindSlash(_ text: String, capabilities: HermesCapabilities) -> Bool {
        guard capabilities.hasGatewayRewindCommands,
              let name = parseSlashName(text).name else { return false }
        return gatewayRewindSlashNames.contains(name)
    }

    /// The hint for a name in ``cliOnlySlashNames``, or Hermes's rename line
    /// for a normalized ``retiredSlashCommands`` key (only produced as
    /// `.cliOnly` on a v0.23.6+ host — see
    /// ``retiredSlashNotice(name:capabilities:)``); `nil` otherwise.
    public static func cliOnlySlashNotice(name: String) -> String? {
        if let new = retiredSlashCommands[name] {
            return String(localized: "`/\(name)` is now `/\(new)`.")
        }
        guard cliOnlySlashNames.contains(name) else { return nil }
        return String(localized: "/\(name) isn't available in Scarf chat yet — Hermes doesn't offer it to apps. Use the Hermes CLI.")
    }

    /// Hint for a bare `/title`.
    public static var titleUsageNotice: String {
        String(localized: "Type a name after /title, e.g. /title Trip planning.")
    }

    /// Hint for `/title` before any chat exists.
    public static var titleNeedsSessionNotice: String {
        String(localized: "Start a chat first — /title names the current chat.")
    }

    /// Hint for `/title` on a session Hermes hasn't stored yet (an ACP
    /// session gets its row only after the first turn); the name is
    /// applied then, like `/new <name>`.
    public static func titlePendingNotice(_ title: String) -> String {
        String(localized: "This chat will be named “\(title)” after its first reply.")
    }

    /// Hint after a successful `/title`.
    public static func titleAppliedNotice(_ title: String) -> String {
        String(localized: "Renamed this chat “\(title)”.")
    }

    /// Classify input text against the client-side slash command set.
    /// Returns nil for plain prompts, project-scoped commands,
    /// non-interruptive (`/steer` / `/goal` / `/queue`), and
    /// ACP-handled commands — all of which keep their existing wire
    /// paths.
    ///
    /// `capabilities` decides `/retry` and `/undo`: intercepted unless the
    /// host serves them (``isGatewayRewindSlash(_:capabilities:)``). The
    /// default `.empty` keeps the pre-gateway answer. It also decides a
    /// retired name (``retiredSlashCommands``): on a v0.23.6+ host it is
    /// `.cliOnly` with the normalized name, whose
    /// ``cliOnlySlashNotice(name:)`` is Hermes's rename line; below v0.23.6
    /// it is not intercepted and goes out as before.
    public static func clientSideSlashCommand(
        for text: String,
        capabilities: HermesCapabilities = .empty,
        isScarfCommand: (String) -> Bool = { _ in false }
    ) -> ClientSideSlashCommand? {
        let parsed = parseSlashName(text)
        // A project or global Scarf command of the same name keeps working:
        // Scarf expands it itself and sends the expansion, never the slash,
        // so Hermes's retirement of the name does not apply to it.
        if capabilities.hasRetiredSlashCommands, let retired = retiredSlashKey(parsed.name),
           !(parsed.name.map(isScarfCommand) ?? false) {
            return .cliOnly(name: retired)
        }
        switch parsed.name {
        case "new":
            let trimmed = parsed.args.trimmingCharacters(in: .whitespacesAndNewlines)
            return .newSession(name: trimmed.isEmpty ? nil : trimmed)
        case "title":
            let trimmed = parsed.args.trimmingCharacters(in: .whitespacesAndNewlines)
            return .renameSession(title: trimmed.isEmpty ? nil : trimmed)
        case let name? where cliOnlySlashNames.contains(name):
            if isGatewayRewindSlash(text, capabilities: capabilities) { return nil }
            return .cliOnly(name: name)
        default:
            return nil
        }
    }

    // MARK: - Non-vision image heads-up (t-31img / gh#113)

    /// The session's effective model — the same resolution the
    /// `ChatModelBadge` displays: the per-session preset override when
    /// one is set, else the global `config.yaml` default
    /// (`model.provider` + `model.default`). Nil when neither yields a
    /// usable (provider, model) pair — e.g. fresh installs, or the
    /// Local tab's legal empty-`model.default` auto-detect config —
    /// which callers must treat as capability-unknown, never as
    /// "not vision-capable".
    ///
    /// `""` and the YAML parser's `"unknown"` fallback both mean unset,
    /// matching `ModelPreflight`.
    public static func resolveActiveModel(
        preset: ModelPreset?,
        configProvider: String,
        configModel: String
    ) -> (providerID: String, modelID: String)? {
        if let preset {
            return (preset.providerID, preset.modelID)
        }
        func unset(_ value: String) -> Bool {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return trimmed.isEmpty || trimmed == "unknown"
        }
        guard !unset(configProvider), !unset(configModel) else { return nil }
        return (
            configProvider.trimmingCharacters(in: .whitespacesAndNewlines),
            configModel.trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }

    /// Whether the composer should render the "this model can't see
    /// images" heads-up. Only a confident `.no` warns — `.unknown`
    /// covers local models and custom endpoints that models.dev doesn't
    /// mirror (`llama3.2-vision` exists; don't false-positive), and
    /// `.yes` obviously doesn't. Never blocks sending: Hermes may still
    /// handle the image via its auxiliary vision fallback.
    public static func shouldShowNonVisionImageHint(
        attachmentCount: Int,
        capability: ModelCatalogService.VisionCapability
    ) -> Bool {
        attachmentCount > 0 && capability == .no
    }

    /// Copy for the heads-up row. Kept here (not inline in the View) so
    /// the wording is pinned by ScarfCore tests alongside the decision
    /// logic.
    public static func nonVisionImageHint(modelDisplayName: String) -> String {
        "\(modelDisplayName) can't see images natively — Hermes will describe them via its vision fallback; results may be lossy. Pick a vision model to send pixels."
    }

    /// True when config.yaml overrides Hermes's models.dev-based image
    /// routing in a way that makes a confident catalog `.no` verdict
    /// unreliable — the composer heads-up must stay quiet then, because
    /// its copy ("Hermes will describe them via its vision fallback")
    /// would be false:
    ///
    /// - `agent.image_input_mode: native` — `decide_image_input_mode`
    ///   returns `"native"` before any capability lookup; Hermes
    ///   attaches pixels unconditionally.
    /// - `model.supports_vision: <true token>` — the user declared the
    ///   active model vision-capable; `_lookup_supports_vision` honors
    ///   the override before models.dev, so auto mode routes native.
    ///
    /// Token handling mirrors Hermes (`image_routing.py`): the mode
    /// must equal `native` exactly (`_coerce_mode` treats anything else
    /// as no override for our purposes), and the vision override
    /// accepts `_TRUE_TOKENS` = true/yes/on/1. A false-token or absent
    /// value keeps the catalog verdict. Per-provider per-model
    /// overrides (`providers.<p>.models.<m>.supports_vision`) are NOT
    /// mirrored — those describe custom/local models, which already
    /// resolve `.unknown` and never warn.
    public static func nonVisionHintSuppressedByConfig(configYAML: String) -> Bool {
        let values = HermesYAML.parseNestedYAML(configYAML).values
        func scalar(_ key: String) -> String {
            HermesYAML.stripYAMLQuotes(values[key] ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
        }
        if scalar("agent.image_input_mode") == "native" { return true }
        return ["true", "yes", "on", "1"].contains(scalar("model.supports_vision"))
    }

    /// Slash menu visibility predicate: show only while the user is
    /// typing the command token (text starts with `/` and contains no
    /// whitespace). Once a space or newline appears the user is typing
    /// arguments and the menu hides.
    public static func shouldShowSlashMenu(text: String) -> Bool {
        guard text.hasPrefix("/") else { return false }
        return !text.contains(" ") && !text.contains("\n")
    }

    /// Strip the leading `/` so the slash menu can prefix-match the
    /// remaining query against command names.
    public static func slashMenuQuery(text: String) -> String {
        guard text.hasPrefix("/") else { return "" }
        return String(text.dropFirst())
    }

    /// Case-insensitive prefix match on command names. Empty query
    /// returns the full list unchanged.
    public static func filterSlashCommands(_ commands: [HermesSlashCommand], query: String) -> [HermesSlashCommand] {
        let q = query.lowercased()
        if q.isEmpty { return commands }
        return commands.filter { $0.name.lowercased().hasPrefix(q) }
    }

    /// Names of slash-menu rows that should render greyed-out + ignore
    /// taps.
    ///
    /// Two grey-out conditions:
    /// - **No active session** (P2 of the projects-feature fix): every
    ///   agent-side command (the version-appropriate
    ///   `/compact`-or-`/compress`, `/help /model /tools /context
    ///   /reset /version`, plus non-interruptive `/steer /queue`) needs a
    ///   live ACP session to do anything.
    ///   Surfacing them greyed gives the user a visible "what's
    ///   coming once you open a chat" instead of an empty menu.
    /// - **Idle session**: `/queue` needs a turn in flight to queue behind.
    ///   `_queue_prompt` appends to `state.queued_prompts` unconditionally
    ///   (`acp_adapter/commands.py:33-36` @ `v2026.9.7`; `_cmd_queue` calls
    ///   it at `:285-290` after rejecting an empty argument), but the only
    ///   drain is the tail of a running turn (`server.py:908-915`) — and a
    ///   dispatched slash command returns `end_turn` at `server.py:793-799`,
    ///   BEFORE that drain. So on an idle session the prompt sits there
    ///   until the user's NEXT turn ends and then runs behind it — two turns
    ///   away from what the row promises.
    ///
    /// There is deliberately no pre-v0.13 `/steer` arm any more (round-4
    /// decision 14). It asked `hasACPSteerOnIdle`, which was `hasACPSteer`
    /// expressed once — and since P37 the roster hides `steer` entirely
    /// below that same floor, so the arm could not fire and its reason
    /// string could not render. The idle fallback shipped in `/steer`'s own
    /// commit (`acp_adapter/server.py:812-820` @ `v2026.5.7`): no host has
    /// the command without it.
    public static func disabledSlashCommandNames(
        isAgentWorking: Bool,
        hasActiveSession: Bool,
        capabilities: HermesCapabilities
    ) -> Set<String> {
        var disabled: Set<String> = []
        if !hasActiveSession {
            disabled.formUnion(Self.sessionRequiredCommandNames)
        }
        if hasActiveSession && !isAgentWorking && capabilities.hasACPQueue {
            disabled.insert("queue")
        }
        return disabled
    }

    /// Slash commands that need a live ACP session to do anything. Used
    /// by `disabledSlashCommandNames` to grey-out the menu rows when the
    /// user is looking at the input bar pre-session. Kept in one place
    /// so the menu and any future enable/disable checks stay in sync.
    /// Includes both `compact` and `compress` since this set is a static,
    /// capability-independent membership check and only one spelling is
    /// ever surfaced at a time (see ``compressSlashName(capabilities:)``).
    /// `/new` is absent on purpose: it is the client-side "open a session"
    /// affordance, so it must stay tappable pre-session. P34 dropped
    /// `clear`, `cost`, `reload-skills`, `exit`, `yolo`, `sessions` and
    /// `codex-runtime` from this set along with the menu — the ACP adapter
    /// dispatches none of them at any tag.
    public static let sessionRequiredCommandNames: Set<String> = [
        "help", "model", "tools", "context", "reset", "version", "title",
        "compact", "compress",
        "steer", "queue"
    ]

    /// Tooltip / inline help text shown next to disabled rows. Returns
    /// nil when no rows are disabled. Two cases, two sentences: the
    /// pre-session "open a chat first" one, and the idle-session `/queue`
    /// one — both are "this command needs a state we're not in yet".
    public static func disabledSlashCommandReason(
        isAgentWorking: Bool,
        hasActiveSession: Bool,
        capabilities: HermesCapabilities
    ) -> String? {
        if !hasActiveSession {
            return String(localized: "Available once a chat is open. Press Return on `/new` (or click an existing session) to start one.")
        }
        let disabled = disabledSlashCommandNames(
            isAgentWorking: isAgentWorking,
            hasActiveSession: hasActiveSession,
            capabilities: capabilities
        )
        guard !disabled.isEmpty else { return nil }
        return String(localized: "Use `/queue` while the agent is working — on an idle session Hermes holds the prompt until your next turn finishes, then runs it.")
    }

    /// A typed `/queue <text>` on an IDLE session: the plain prompt to send
    /// in its place, or `nil` to send the text unchanged.
    ///
    /// The menu row greys out on an idle session (see
    /// ``disabledSlashCommandNames(isAgentWorking:hasActiveSession:capabilities:)``),
    /// but typing the command was never gated, and both send paths painted
    /// "Queued — runs after current turn." over something that does not
    /// happen: `_queue_prompt` appends unconditionally
    /// (`acp_adapter/commands.py:33-36` @ `v2026.9.7`) while the only drain
    /// is the tail of a running turn (`server.py:908-915`), which the
    /// dispatched slash command never reaches — it returns `end_turn` at
    /// `server.py:793-799`. So the prompt would sit in `queued_prompts`
    /// until the NEXT turn ended, and run two turns from now.
    ///
    /// Sending the argument as an ordinary prompt is what makes the notice
    /// true; leaving the `/queue` prefix on the wire would hand it back to
    /// `_cmd_queue`. An EMPTY argument is left alone on purpose — Hermes
    /// answers `Usage: /queue <prompt>` (`commands.py:286-288`), which is
    /// the honest response to a command with nothing to queue, and there is
    /// no plain prompt to send instead.
    ///
    /// Only for a host that WOULD dispatch it: below the v0.13 floor the
    /// text already goes to the LLM verbatim and
    /// ``subFloorSlashNotice(name:capabilities:)`` owns that case.
    public static func idleQueueFallbackText(
        name: String?,
        args: String,
        isAgentWorking: Bool,
        capabilities: HermesCapabilities
    ) -> String? {
        guard name == "queue",
              !isAgentWorking,
              nonInterruptiveSlashIsDispatched(name, capabilities: capabilities)
        else { return nil }
        let trimmed = args.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// The one-line notice that accompanies
    /// ``idleQueueFallbackText(name:args:isAgentWorking:capabilities:)``.
    public static var idleQueueNotice: String {
        String(localized: "Nothing is running — sent as a normal prompt instead of queueing it.")
    }

    /// A typed `/steer <text>` on an IDLE session is an ORDINARY TURN, and
    /// Scarf must paint it as one.
    ///
    /// Walked at `v2026.9.7`. `_rewrite_prompt_for_interrupt`
    /// (`acp_adapter/server.py:667-689`) runs at `:789` — BEFORE the slash
    /// dispatch at `:792-793`. For a text-only `/steer` with a non-empty
    /// argument it takes `_take_interrupted_prompt(state)` and, when the
    /// session is idle, returns `(steer_text, steer_text)` (`:686`): the
    /// leading `/steer` is GONE, so `:792`'s `startswith("/")` is false,
    /// `_handle_slash_command` is never reached, and the text runs as a real
    /// turn through `_run_agent_turn` (`:812-824`). (After a cancel the same
    /// arm replays the interrupted prompt with the steer text attached,
    /// `:684-685` — also a real turn.) The fallback shipped with `/steer`
    /// itself: `server.py:812-824` @ `v2026.5.7`.
    ///
    /// So the pre-P46 idle `/steer` painted "Guidance queued — applies after
    /// the next tool call." over a turn that was starting right then, with
    /// the working indicator suppressed and no `turnGeneration` recorded —
    /// which meant **Stop could not cancel it**. This is the `/queue` shape
    /// P44b fixed, one row up.
    ///
    /// The difference from `/queue` is the WIRE: Hermes strips the prefix
    /// itself, so the text goes out unchanged as `/steer <args>` and there is
    /// no fallback text to substitute — only a notice and an ordinary-turn
    /// treatment. An EMPTY argument is left alone: `:681-682` returns the
    /// text untouched and the dispatched `_cmd_steer` answers for it.
    ///
    /// Only for a host that WOULD dispatch it; below the v0.13 floor the text
    /// already goes to the LLM verbatim and
    /// ``subFloorSlashNotice(name:capabilities:)`` owns that case.
    public static func idleSteerIsOrdinaryPrompt(
        name: String?,
        args: String,
        isAgentWorking: Bool,
        capabilities: HermesCapabilities
    ) -> Bool {
        guard name == "steer",
              !isAgentWorking,
              nonInterruptiveSlashIsDispatched(name, capabilities: capabilities)
        else { return false }
        return !args.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// The one-line notice that accompanies
    /// ``idleSteerIsOrdinaryPrompt(name:args:isAgentWorking:capabilities:)``.
    public static var idleSteerNotice: String {
        String(localized: "Nothing is running — Hermes runs this as a normal prompt instead of steering.")
    }

    /// Expand `/<name> args` when `<name>` matches a loaded project-
    /// scoped command. Falls through (returns the input unchanged) for
    /// non-slash input, unknown names and ACP-advertised commands — those
    /// go to Hermes as typed (Hermes dispatches its own commands; any other
    /// `/name` reaches the model as an ordinary prompt). The caller
    /// provides the `ServerContext` so the expansion service can read
    /// the project sidecar through the right transport.
    public func expandIfProjectScoped(
        _ text: String,
        context: ServerContext
    ) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("/") else { return text }
        let withoutSlash = String(trimmed.dropFirst())
        let name: String
        let argument: String
        if let space = withoutSlash.firstIndex(of: " ") {
            name = String(withoutSlash[..<space])
            argument = String(withoutSlash[withoutSlash.index(after: space)...])
        } else {
            name = withoutSlash
            argument = ""
        }
        guard !name.isEmpty,
              let cmd = projectScopedCommand(named: name)
        else { return text }
        return ProjectSlashCommandService(context: context).expand(cmd, withArgument: argument)
    }

    public var supportsCompress: Bool {
        // Either spelling counts: pre-0.19.1 ACP hosts advertise `compact`
        // and that is their compress command. See `compressSlashName`.
        availableCommands.contains { $0.name == "compress" || $0.name == "compact" }
    }

    /// True when the menu carries more than just the compress command — used to hide
    /// the dedicated compress button in favor of the full slash menu.
    public var hasBroaderCommandMenu: Bool { availableCommands.count > 1 }

    public var hasMessages: Bool { !messages.isEmpty }

    public func requestScrollToBottom() {
        scrollTrigger = UUID()
    }

    public private(set) var sessionId: String?
    /// Wall-clock timestamp of when this view model attached to its
    /// The original CLI session ID when resuming a CLI session via ACP.
    /// Used to combine old CLI messages with new ACP messages.
    public private(set) var originSessionId: String?

    /// Every session row this transcript spans, root first, when the chat
    /// is a rotated compression chain (`HermesSession.lineageIds`), or a
    /// chain that rotated while this chat ran (`noteSessionRotation`).
    /// Hermes shows such a conversation as one transcript across the whole
    /// lineage (`get_resume_conversations`, hermes_state_messages.py:1273-1293
    /// @ v2026.9.24), and after a rotation the new turns land on the tip row,
    /// not the one the chat is attached to. Ignored unless it contains
    /// `sessionId` — see `transcriptSessionIds`.
    public private(set) var lineageSessionIds: [String] = []

    /// The session ids every transcript read covers: the lineage when it
    /// contains `sessionId`, else just `sessionId`.
    public var transcriptSessionIds: [String] {
        guard let sessionId else { return [] }
        return lineageSessionIds.contains(sessionId) ? lineageSessionIds : [sessionId]
    }

    /// Whether `id` is one of the rows this transcript spans.
    public func transcriptCovers(_ id: String) -> Bool {
        transcriptSessionIds.contains(id)
    }

    /// Record that Hermes rotated the attached session's internal head to
    /// `currentId` (ACP `sessionProvenance`, acp_adapter/provenance.py @
    /// v2026.9.24): the ACP id stays the same, the turns from here on are
    /// stored under `currentId`. No-op for an id already covered.
    public func noteSessionRotation(to currentId: String) {
        guard !currentId.isEmpty, sessionId != nil, !transcriptCovers(currentId) else { return }
        lineageSessionIds = transcriptSessionIds + [currentId]
    }

    /// The lineage to load a resumed transcript with: `base` (root first,
    /// or empty for a lone row), extended by the internal head a
    /// `session/load` reported (`ACPSessionProvenance`) when the chain
    /// rotated past what the caller knew. Empty when there is nothing to
    /// span, which `loadSessionHistory` reads as `sessionId` alone.
    nonisolated public static func lineage(
        _ base: [String], for sessionId: String, addingLoadedHead head: String?
    ) -> [String] {
        let known = base.contains(sessionId) ? base : [sessionId]
        guard let head, !head.isEmpty, !known.contains(head) else {
            return base.contains(sessionId) ? base : []
        }
        return known + [head]
    }
    /// Smallest DB id currently loaded for the *current session* (i.e.
    /// `sessionId`). Drives `loadEarlier()`: page back with
    /// `before: oldestLoadedMessageID`. `nil` when nothing has been
    /// loaded yet or the session has no DB-persisted messages.
    public private(set) var oldestLoadedMessageID: Int?
    /// Whether the most recent fetch suggests there are more older
    /// messages on disk that haven't been loaded into `messages` yet.
    /// Set to `true` when the initial fetch returned exactly `limit`
    /// rows (a strong hint the table has more). Drives the "Load
    /// earlier" button visibility in chat views.
    public private(set) var hasMoreHistory: Bool = false
    /// Cleared during a `loadEarlier()` fetch so the UI can show a
    /// spinner and we don't fan out duplicate page requests.
    public private(set) var isLoadingEarlier: Bool = false
    /// Recall-mode boundary (Alan, 2026-09-03): rows paged in via
    /// `loadEarlier()` — ids strictly below this value — render as
    /// prompts + text replies + one muted activity marker per turn,
    /// with no tool cards or reasoning. `nil` until the first page
    /// lands; the session-open window always renders in full.
    public private(set) var earlierHistoryCutoffId: Int?
    private var nextLocalId = -1

    /// Issue #63: locally-created user messages awaiting state.db
    /// persistence, keyed by session id. ACP roundtrips Hermes' DB
    /// write asynchronously, so a user who sends a prompt and
    /// immediately switches to another session triggers `reset()`
    /// before Hermes flushes the row — `loadSessionHistory` then reads
    /// from a DB that doesn't have the message yet, and the bubble
    /// renders blank or vanishes on return. We hold a per-session
    /// copy here that survives `reset()` so `loadSessionHistory` can
    /// re-inject anything still in flight, and clean entries out as
    /// soon as a matching DB row appears (see `settledEchoIds`).
    private var pendingLocalUserMessages: [String: [PendingEcho]] = [:]

    /// The data-service close `reset()` started; awaited by the history
    /// loads so it can never land after their open.
    @ObservationIgnored
    private var pendingDataServiceClose: Task<Void, Never>?

    /// A locally echoed user prompt and what its state.db row will look
    /// like. The bubble shows what the user TYPED; Hermes stores something
    /// else for many ordinary sends, so display-text equality both
    /// duplicated bubbles (the echo re-injected beside the real row on
    /// every reopen) and resurrected orphans (commands Hermes never
    /// stores). Matching runs on the wire text instead, bounded by the
    /// send's position in the transcript.
    struct PendingEcho {
        let message: HermesMessage
        /// Highest persisted row id on screen when the prompt was sent.
        /// state.db `messages.id` is a global rowid, so this prompt's row —
        /// if Hermes writes one — lands above it; an older row with the
        /// same text can never be mistaken for it.
        let watermark: Int
        /// Trimmed texts one of which the stored row contains. Empty when
        /// Hermes writes no user row for this prompt at all.
        var matchKeys: [String]
    }

    private var streamingAssistantText = ""
    private var streamingThinkingText = ""
    private var streamingToolCalls: [HermesToolCall] = []
    /// Hermes `messageId` of the reply the streaming buffers hold (see
    /// `ACPEvent.messageChunk`). A chunk under a different id — including
    /// nil after an id, or an id after nil — is a different reply and gets
    /// its own bubble. Hosts that never send ids stay nil == nil: one
    /// buffer, as before.
    @ObservationIgnored
    private var streamingReplyId: String?

    /// Reply id → local message id of every text reply finalized in the
    /// current turn. Hermes re-sends a plugin-rewritten reply
    /// (`transform_llm_output`) under the id of the bubble it replaces
    /// (`message_ids.last()`, acp_adapter/server.py:971-981 @ v2026.9.24),
    /// and the ids are UUIDs never reused otherwise, so a chunk under one
    /// of these ids is that rewrite. Cleared when a turn starts.
    @ObservationIgnored
    private var finalizedReplyMessageIds: [String: Int] = [:]

    /// Ids of tool calls whose `tool_call` start this VM processed and
    /// whose `tool_call_update` has not arrived yet. Separate from
    /// `streamingToolCalls`, which `finalizeStreamingMessage` empties on
    /// every completion — with parallel calls (start A, start B,
    /// update A) B has left `streamingToolCalls` but is still open.
    /// `handleToolCallComplete` drops any update whose id is not in
    /// here (see there). Not observed: no view reads it.
    @ObservationIgnored
    private var openToolCallIds: Set<String> = []

    /// Scarf itself asked Hermes to stop the running turn
    /// (`noteTurnCancelRequested`). Consumed by the turn's
    /// `promptComplete`; cleared by `reset()`.
    @ObservationIgnored
    private var turnCancelRequested = false

    /// Record that the running turn is being cancelled ON PURPOSE (a Live
    /// Voice barge-in), just before the `session/cancel` goes out. The
    /// turn's `stopReason: "cancelled"` then ends it quietly: no
    /// "ended without a response" bubble for a request the user
    /// superseded.
    public func noteTurnCancelRequested() {
        turnCancelRequested = true
    }

    /// The user pressed Stop on the running turn (S01-F2). Like
    /// `noteTurnCancelRequested` the `cancelled` return raises no failure,
    /// but the transcript then says the turn was stopped — the reply is
    /// cut short, and the user should be able to see why. Answers any
    /// permission request still on screen with `cancelled` right away: a
    /// turn blocked on approval would otherwise sit until Hermes's own
    /// approval timeout before the cancel could end it.
    public func noteTurnStopRequestedByUser() {
        turnCancelRequested = true
        turnStoppedByUser = true
        clearPendingPermissions()
    }

    /// Set by `noteTurnStopRequestedByUser`; consumed by the turn's
    /// `promptComplete`, cleared by `reset()`.
    @ObservationIgnored
    private var turnStoppedByUser = false

    /// Append the local "stopped" note for a turn the user ended.
    /// `carriesForward`: the host keeps the stopped request and sends it
    /// again with the next plain message (ACP on v0.19.1+, see
    /// `HermesCapabilities.hasACPStoppedPromptCarriedForward`), so the note
    /// says so. False for CLI-driven turns, which don't.
    public func appendTurnStoppedNote(carriesForward: Bool = false) {
        let id = nextLocalId
        nextLocalId -= 1
        messages.append(HermesMessage(
            id: id,
            sessionId: sessionId ?? "",
            role: "system",
            content: Self.turnStoppedNoteText(carriesForward: carriesForward),
            toolCallId: nil,
            toolCalls: [],
            toolName: nil,
            timestamp: Date(),
            tokenCount: nil,
            finishReason: "cancelled",
            reasoning: nil
        ))
        buildMessageGroups()
    }

    nonisolated static func turnStoppedNoteText(carriesForward: Bool) -> String {
        carriesForward
            ? String(localized: "You stopped this turn. Anything Hermes finished before the stop is kept. Your next text message is sent to Hermes as a follow-up to the stopped request; start a new chat to drop it.")
            : String(localized: "You stopped this turn. Anything Hermes finished before the stop is kept.")
    }

    nonisolated static func isCancelledStopReason(_ stopReason: String) -> Bool {
        switch stopReason.lowercased() {
        case "cancelled", "canceled": return true
        default: return false
        }
    }

    // MARK: - Streaming UI coalescing (gh#140)
    //
    // ACP chunks can arrive far faster than any display refresh —
    // the gh#140 perf log shows inter-chunk gaps of ~30 µs (tens of
    // thousands of events per second during a fast stream or a
    // buffered burst). Upserting the observable `messages` /
    // `messageGroups` state once per chunk made every chunk pay an
    // O(message-length) HermesMessage copy AND invalidate the whole
    // transcript's observation graph, so the main thread pegged a
    // core re-running SwiftUI bodies (each of which re-renders the
    // full streaming markdown — quadratic over the turn). The text
    // buffers above still accumulate per-chunk (cheap string append);
    // the OBSERVABLE upsert is throttled to `streamingFlushInterval`
    // with a trailing flush so the last partial interval always lands.
    @ObservationIgnored private var streamingFlushTask: Task<Void, Never>?
    @ObservationIgnored private var lastStreamingUpsert: ContinuousClock.Instant?
    /// 50 ms ≈ 20 UI updates/sec — indistinguishable from live
    /// streaming to the eye, ~3 orders of magnitude fewer transcript
    /// invalidations than chunk-rate during a burst.
    private static let streamingFlushInterval: Duration = .milliseconds(50)

    /// Throttled path to `upsertStreamingMessage()` for high-frequency
    /// text chunks. Structural events (tool call start/complete,
    /// finalize, promptComplete) bypass this and mutate directly —
    /// group boundaries must land immediately and those events are
    /// rare. Leading edge flushes immediately (first chunk of a turn
    /// renders with no added latency); within the interval a single
    /// trailing task picks up whatever accumulated.
    private func scheduleStreamingUpsert() {
        let now = ContinuousClock.now
        if let last = lastStreamingUpsert, now - last < Self.streamingFlushInterval {
            guard streamingFlushTask == nil else { return }
            streamingFlushTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: Self.streamingFlushInterval)
                guard let self, !Task.isCancelled else { return }
                self.streamingFlushTask = nil
                self.flushStreamingUpsertNow()
            }
            return
        }
        flushStreamingUpsertNow()
    }

    /// Immediate upsert + throttle-clock stamp. The empty-state guard
    /// makes a stale trailing flush (one that fires after finalize or
    /// reset cleared the buffers) a no-op instead of resurrecting an
    /// empty id=0 placeholder bubble.
    private func flushStreamingUpsertNow() {
        guard !streamingAssistantText.isEmpty
            || !streamingThinkingText.isEmpty
            || !streamingToolCalls.isEmpty else { return }
        lastStreamingUpsert = ContinuousClock.now
        upsertStreamingMessage()
    }

    /// Cancel any pending trailing flush. Called wherever streaming
    /// state is torn down (finalize, reset, new-turn start) so a
    /// buffered flush can't run against the next turn's fresh state.
    private func cancelStreamingFlush() {
        streamingFlushTask?.cancel()
        streamingFlushTask = nil
        lastStreamingUpsert = nil
    }

    /// True while a turn is in flight, has emitted thought-stream
    /// bytes, but has NOT yet produced any visible assistant text.
    /// Surfaces the user-facing "Thinking…" status promotion (the
    /// model is reasoning before answering — Hermes reasoning models
    /// commonly take 3–8 s here, which the ScarfMon `firstThoughtByte`
    /// vs `firstByte` split makes visible). Becomes false the moment
    /// the first message chunk arrives or the turn ends.
    public var isStreamingThoughtsOnly: Bool {
        currentTurnStart != nil
            && !streamingThinkingText.isEmpty
            && streamingAssistantText.isEmpty
    }

    // MARK: - Analytics turn tracking (Phase 4)
    //
    // Deliberately separate from the user-visible `currentTurnStart` /
    // `turnDurations` stopwatch: that one is reset by *every*
    // `finalizeStreamingMessage`, which runs once per completed tool call,
    // so it can't answer "did this turn end". These three answer exactly
    // one question — has the turn that is currently in flight already
    // reported — so `agent_turn_completed` / `agent_turn_failed` fire at
    // most once per turn no matter how many chunks, tool calls, finalizes
    // or late connection-lost events stream through.
    //
    // All three are `@ObservationIgnored`: they carry no UI meaning, and
    // mutating an observed property from the `availableCommands` getter
    // (see `noteSlashCommandFallbackIfNeeded`) would write to state during
    // a SwiftUI view update.

    /// Start of the in-flight agent turn, or `nil` when no turn is open
    /// (idle, or the turn already reported). Cleared at the moment the
    /// terminal event is emitted — that nil-ing *is* the once-per-turn
    /// guard.
    @ObservationIgnored
    private var analyticsTurnStart: Date?

    /// Tool calls started since the in-flight turn began. Reset with
    /// `analyticsTurnStart`, never mid-turn.
    @ObservationIgnored
    private var analyticsTurnToolCalls = 0

    /// Once-per-session latch for `session_resume_fallback`'s
    /// `slash_command_fallback` kind. `availableCommands` is a computed
    /// property read on every composer render; without this the fallback
    /// would emit at frame rate.
    @ObservationIgnored
    private var analyticsReportedSlashFallback = false

    // DB polling state (used in terminal mode fallback)
    private var lastKnownFingerprint: HermesDataService.MessageFingerprint?
    private var debounceTask: Task<Void, Never>?
    private var resetTimestamp: Date?
    private var userSendPending = false
    private var activePollingTimer: Timer?
    /// Replay-suppression gate: true once a prompt has actually been
    /// sent in the currently-attached session. Set by `addUserMessage`
    /// AND by `markPromptSent()` (which every send site must call at
    /// the point the prompt goes over the wire), cleared by
    /// `setSessionId` / `reset`. Until set, streamed content events
    /// (`messageChunk`, `thoughtChunk`, `toolCallStart`,
    /// `toolCallUpdate`) are dropped — Hermes' ACP adapter sometimes
    /// streams the recent session state as a sequence of agent events
    /// after `session/load`, OR auto-resumes in-flight work for
    /// sessions with persistent goals / queued prompts. Either way the
    /// user perceives bubbles materializing one-by-one when they open
    /// an old chat. The DB-fetched history is authoritative for the
    /// existing transcript; live agent work resumes once a prompt is
    /// actually sent.
    ///
    /// `promptComplete` is intentionally NOT gated (2026-07-13, S2):
    /// it never comes from the session/load replay — ACPEventParser
    /// never yields it; each send path synthesizes it from
    /// `sendPrompt`'s return — and it carries turn accounting, the
    /// `isAgentWorking` clear, and the no-output failure bubble.
    /// Gate-dropping it turned any turn whose echo/gate bookkeeping
    /// slipped into a silent, never-finishing spinner.
    private var hasUserSentPromptThisSession = false

    public struct PendingPermission {
        public let requestId: Int
        public let title: String
        public let kind: String
        public let options: [(optionId: String, name: String)]
        /// The request's tool-call id, which Hermes closes when it stops
        /// waiting (see `ACPPermissionRequestEvent.toolCallId`).
        public let toolCallId: String
        /// Option id → ACP option kind (see
        /// `ACPPermissionRequestEvent.optionKinds`).
        public let optionKinds: [String: String]
        /// What the card asks. `.toolApproval` everywhere except on
        /// gateway-backed ACP, which reuses `session/request_permission`
        /// for two other questions (see ``PermissionPrompt``).
        public let prompt: PermissionPrompt

        public init(
            requestId: Int,
            title: String,
            kind: String,
            options: [(optionId: String, name: String)],
            toolCallId: String = "",
            optionKinds: [String: String] = [:],
            prompt: PermissionPrompt = .toolApproval
        ) {
            self.requestId = requestId
            self.title = title
            self.kind = kind
            self.options = options
            self.toolCallId = toolCallId
            self.optionKinds = optionKinds
            self.prompt = prompt
        }

        /// Whether answering with `optionId` allows (see
        /// `RichChatViewModel.permissionOptionAllows(_:kind:)`).
        public func optionAllows(_ optionId: String) -> Bool {
            RichChatViewModel.permissionOptionAllows(optionId, kind: optionKinds[optionId])
        }
    }

    /// What a `session/request_permission` card asks the user.
    ///
    /// Gateway-backed ACP (`HermesCapabilities.hasGatewayBackedACP`) sends
    /// two requests that are not tool approvals, told apart by their
    /// tool-call id: the `clarify` tool's question (`clarify-<id>`, the
    /// question as the title and one `choice-N` option per answer plus
    /// `skip`, acp_adapter/elicitation.py:55-71 @ v0.22.5) and the
    /// confirmation a guarded model switch asks for (`model-confirm-<hex>`,
    /// `_model_confirmer`, acp_adapter/gateway_server.py:533-563). No
    /// in-process adapter tag uses either id (`perm-check-N` /
    /// `edit-approval-N` only, acp_adapter/permissions.py @ v2026.9.24).
    public enum PermissionPrompt: Equatable, Sendable {
        case toolApproval
        case clarify
        case modelConfirmation

        /// Classify a request by its tool-call id. Always `.toolApproval`
        /// off gateway-backed hosts (C1).
        public init(toolCallId: String, gatewayBacked: Bool) {
            guard gatewayBacked else { self = .toolApproval; return }
            if toolCallId.hasPrefix("clarify-") {
                self = .clarify
            } else if toolCallId.hasPrefix("model-confirm-") {
                self = .modelConfirmation
            } else {
                self = .toolApproval
            }
        }

        /// The card's heading, or nil for a tool approval (each platform
        /// keeps its own wording for those).
        public var heading: String? {
            switch self {
            case .toolApproval: return nil
            case .clarify: return String(localized: "Hermes Has a Question")
            case .modelConfirmation: return String(localized: "Confirm Model Switch")
            }
        }
    }

    // MARK: - Reset

    public func reset() {
        debounceTask?.cancel()
        answeredPermissionAllowed.removeAll()
        hydrationTask?.cancel()
        hydrationTask = nil
        isHydratingTools = false
        stopActivePolling()
        // Kept so the next history load can wait for it: fire-and-forget,
        // the close could land AFTER a quick switch-back's `refresh()` and
        // shut the DB under it (the reload then painted nothing).
        pendingDataServiceClose = Task { await dataService.close() }
        messages = []
        messageGroups = []
        renderWindow = RenderWindow.initial
        currentSession = nil
        resumeContinuityNotice = nil
        lastKnownFingerprint = nil
        sessionId = nil
        originSessionId = nil
        lineageSessionIds = []
        oldestLoadedMessageID = nil
        hasMoreHistory = false
        isLoadingEarlier = false
        earlierHistoryCutoffId = nil
        isAgentWorking = false
        userSendPending = false
        hasUserSentPromptThisSession = false
        resetTimestamp = Date()
        nextLocalId = -1
        streamingAssistantText = ""
        streamingThinkingText = ""
        streamingToolCalls = []
        streamingReplyId = nil
        finalizedReplyMessageIds = [:]
        openToolCallIds = []
        turnCancelRequested = false
        turnStoppedByUser = false
        cancelStreamingFlush()
        setLiveActivityStatus(nil)
        acpInputTokens = 0
        acpOutputTokens = 0
        acpThoughtTokens = 0
        acpError = nil
        acpErrorHint = nil
        acpErrorDetails = nil
        acpCachedReadTokens = 0
        acpCompressionCount = 0
        // `acpCommands` is intentionally NOT cleared. ACP slash commands
        // are agent-level (advertised once per process via
        // `available_commands_update` typically piggy-backing on
        // `session/new`); they don't change when the user switches
        // sessions. Hermes does not re-emit on `session/load`, so if
        // we wipe here, resumed sessions land at a 4-command fallback
        // until the user starts a fresh session — observed during
        // dogfooding against a Hermes v0.13 host. The caller paths
        // (startNewSession, resumeSession, continueLastSession) all
        // spawn a fresh ACP subprocess; if that subprocess emits a
        // fresh list, our value is replaced; if it doesn't, we keep
        // the most recently-known agent-level set, which stays
        // accurate as long as the agent identity hasn't changed. The
        // host-switch case (Local → SSH) tears down the whole
        // ContextBoundRoot so this stale carry-over isn't reachable
        // there.
        projectScopedCommands = []
        // Any turn still in flight belongs to the session we're leaving and
        // has no honest outcome — drop it rather than attributing it to the
        // session we're about to attach to. The slash-command fallback latch
        // re-arms because the next session gets its own answer.
        discardAnalyticsTurn()
        analyticsReportedSlashFallback = false
        currentTurnStart = nil
        turnLastAssistantId = nil
        liveTurnDurations = [:]
        turnDurations = [:]
        transientHint = nil
        clearPendingPermissions()
        // v2.8 / Hermes v0.13 — drop the optimistic queue mirror on
        // session reset so a fresh chat (or a resume into a different
        // session) doesn't paint stale queue state from the previous one.
        // The capabilities gate stays on whatever the controller most
        // recently published; it's a host-level value that doesn't change
        // with session boundaries.
        queuedPrompts = []
        // v0.15 — the per-session edit auto-approval mode is session-
        // scoped; a fresh chat starts back at the default "ask before
        // edits" posture rather than carrying the previous session's mode.
        activeApprovalMode = .default
        acpConfigOptions = []
    }

    public func setSessionId(_ id: String?) {
        sessionId = id
        lastKnownFingerprint = nil
        // Reset the user-engagement gate on every session change so
        // the next chat we attach to also drops post-load replay
        // events until the user prompts.
        hasUserSentPromptThisSession = false
    }

    public func cleanup() async {
        stopActivePolling()
        debounceTask?.cancel()
        await dataService.close()
    }

    /// Re-fetch session metadata from DB to pick up cost/token updates.
    public func refreshSessionFromDB() async {
        await ScarfMon.measureAsync(.sessionLoad, "mac.refreshSessionFromDB") {
            guard let sessionId else { return }
            let opened = await dataService.open()
            guard opened else { return }
            let lineage = transcriptSessionIds
            if let session = await dataService.fetchSession(id: sessionId) {
                // After a rotating compression (`compression.in_place:
                // false`) Hermes books every later call's tokens and cost
                // on the continuation row (`agent.session_id` moves,
                // agent/conversation_compression.py:1692; deltas go to it,
                // agent/turn_usage.py:249-256 @ v2026.9.24). Add those rows
                // so the header keeps counting (S02-F4). One row: unchanged.
                var continuations: [HermesSession] = []
                for id in lineage where id != sessionId {
                    if let row = await dataService.fetchSession(id: id) { continuations.append(row) }
                }
                currentSession = continuations.isEmpty ? session : session.addingUsage(of: continuations)
            }
            await dataService.close()
        }
    }

    /// Follow a compression rotation the host did not announce, from
    /// state.db (read-only, C3). Returns true when the transcript's lineage
    /// grew.
    ///
    /// Gateway-backed ACP's `session_info_update` carries only the title —
    /// no `_meta.hermes.sessionProvenance` (`title_update`,
    /// acp_adapter/gateway_session_meta.py:127-130 @ v0.22.5; provenance
    /// rides only the new/load replies, `_session_fields`,
    /// gateway_server.py:297-314) — so `noteSessionRotation` never fires
    /// on those hosts. The rows still chain the same way
    /// (`_CHAIN_STEP_SQL`, hermes_state_compression.py:29-49 @ v0.22.5), so
    /// after a turn the chain is walked forward from the newest row this
    /// transcript covers. No-op on every other host (C1).
    @discardableResult
    public func followCompressionTipFromDB() async -> Bool {
        guard capabilitiesGate.hasGatewayBackedACP,
              let from = transcriptSessionIds.last else { return false }
        // A private data service, like `SessionResume.fetchSource`, so this
        // read can't close the transcript's own connection under a load.
        let service = HermesDataService(context: context)
        guard await service.open() else { return false }
        let chain = (try? await service.compressionChains(for: [from]))?[from] ?? []
        await service.close()
        guard self.transcriptSessionIds.last == from else { return false }
        var grew = false
        for id in chain where !transcriptCovers(id) {
            noteSessionRotation(to: id)
            grew = true
        }
        return grew
    }

    /// Make the transcript follow a `/undo` or `/retry` that just completed
    /// on a host serving them (``HermesCapabilities/hasGatewayRewindCommands``).
    /// No-op (nil) for any other prompt and on every other host (C1).
    ///
    /// The rewind soft-deletes the removed turns in state.db (`active = 0`,
    /// `rewind_in_transaction`, hermes_state_mutation_transcript.py:25-28
    /// @ v0.22.5) before the command replies (`_rewind`,
    /// acp_adapter/gateway_commands.py:134-155), and no ACP update says
    /// which rows went. Scarf's transcript reads already leave rewound rows
    /// out (`active = 1 OR compacted = 1`, probed by PRAGMA), so the
    /// existing reconnect rebuild — ``reconcileWithDB(sessionId:)`` — is the
    /// refresh: it drops the removed turns, the `/undo` / `/retry` echo
    /// (Hermes stores no "/undo" row; `/retry`'s row is the resent text)
    /// and the streamed command reply, which is not stored either.
    ///
    /// The command's own echo, and every local echo before it, are dropped
    /// by the rebuild. A chat typed in this window shows its turns as local
    /// echoes, never re-read from state.db, and the rebuild keeps an echo it
    /// can't match to a stored row — exactly what a rewound row looks like
    /// (`active = 0` is not read). Left alone, the undone prompt came back as
    /// an unsent bubble (live gate, v0.22.5). The rewind refuses unless the
    /// session is idle (`require_idle`, hermes_state_mutation_guards.py:53-62;
    /// hermes_state_mutations.py:125-130 @ v0.22.5), so every prompt sent
    /// before the command has its row and a turn still live in Hermes
    /// returns as that row. Echoes sent AFTER the command (a `/queue`d
    /// prompt) keep their normal pending handling.
    ///
    /// Returns the command's streamed reply when it is the only trace of
    /// what happened: always for `/undo` ("Undid 1 turn …", or "nothing to
    /// undo"), and for `/retry` only when Hermes stored no row carrying it —
    /// a refusal (an image turn, no user turn, empty resend text,
    /// `_rewind`, acp_adapter/gateway_commands.py:127-150 @ v0.22.5) is
    /// sent as the turn's reply and stored nowhere, while a resent turn's
    /// answer is the stored assistant row the rebuild shows.
    @discardableResult
    public func followRewindFromDB(wireText: String) async -> String? {
        guard Self.isGatewayRewindSlash(wireText, capabilities: capabilitiesGate),
              let sid = sessionId else { return nil }
        let trimmed: (String) -> String = { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        let command = trimmed(wireText)
        // The reply's last chunk can be handled AFTER `promptComplete` (the
        // chunk and the prompt reply race), reopening the streaming bubble.
        // Close it into the transcript so it counts as part of the reply and
        // the rebuild below drops it with the rest — unless a prompt sent
        // after the command (a `/queue`d turn Hermes starts right after it)
        // owns the stream now: then its buffers must survive the rebuild so
        // its next chunk redraws the whole reply. (Mac drains the command's
        // own late chunks before `promptComplete`.)
        let isCommandEcho: (HermesMessage) -> Bool = {
            $0.id < 0 && $0.isUser && trimmed($0.content) == command
        }
        let laterPromptOwnsStream = messages.lastIndex(where: isCommandEcho).map { echo in
            messages[messages.index(after: echo)...].contains { $0.isUser && $0.id < 0 }
        } ?? false
        if !laterPromptOwnsStream { finalizeStreamingMessage() }
        var segments: [String] = []
        var settledEchoes = Set<Int>()
        if let echo = messages.lastIndex(where: isCommandEcho) {
            // The command's reply: its streamed segments up to the next prompt.
            let after = messages[messages.index(after: echo)...]
            segments = after.prefix { !$0.isUser }
                .filter { $0.isAssistant && $0.id < 0 }
                .map { trimmed($0.content) }
                .filter { !$0.isEmpty }
            settledEchoes = Set(messages[...echo].filter { $0.id < 0 && $0.isUser }.map(\.id))
        }
        let rebuilt = await reconcileWithDB(sessionId: sid, dropLocalEchoes: settledEchoes)
        // A chunk handled during the rebuild's awaits, or a throttled flush
        // still pending, would put a stray streaming bubble back beside the
        // stored answer. The turn is over (its prompt returned): drop it —
        // unless a later prompt's turn owns the stream.
        if rebuilt && !laterPromptOwnsStream { discardStreamingRemnant() }
        guard rebuilt, let last = segments.last else { return nil }
        if Self.parseSlashName(wireText).name == "retry" {
            let whole = trimmed(segments.joined())
            if messages.contains(where: {
                $0.isAssistant && $0.id > 0 && [last, whole].contains(trimmed($0.content))
            }) { return nil }
        }
        return segments.joined(separator: "\n")
    }

    /// Clear the streaming buffers and any id-0 bubble, cancelling a pending
    /// throttled flush, for a turn whose prompt has already returned.
    private func discardStreamingRemnant() {
        cancelStreamingFlush()
        streamingAssistantText = ""
        streamingThinkingText = ""
        streamingToolCalls = []
        streamingReplyId = nil
        if messages.contains(where: { $0.id == Self.streamingId }) {
            messages.removeAll { $0.id == Self.streamingId }
            buildMessageGroups()
        }
    }

    /// Tell the transcript what the send path actually put on the wire for
    /// the prompt just echoed with `addUserMessage(text: displayText)`, so
    /// the echo is retired against the row Hermes really stores (a
    /// `/scarf-*` expansion, an idle `/queue` argument, an image prompt)
    /// or not re-injected at all when Hermes stores none (`/help`,
    /// `/model`, …). No-op when no echo for `displayText` is pending in
    /// this session.
    public func notePromptWire(displayText: String, wireText: String, imageCount: Int) {
        guard let sid = sessionId else { return }
        let keys = Self.persistedUserRowKeys(
            wireText: wireText,
            imageCount: imageCount,
            dispatchedSlashNames: hermesDispatchedSlashNames
        )
        var list = pendingLocalUserMessages[sid] ?? []
        if let idx = list.lastIndex(where: { $0.message.content == displayText }) {
            list[idx].matchKeys = keys
        } else if let local = messages.last(where: { $0.id < 0 && $0.isUser && $0.content == displayText }) {
            // Echoed before this session had its id: autostart echoes while
            // `sessionId` is nil (not cached at all) or still the session
            // it is about to load, and `session/load` can fall back to a
            // new session. Adopt the echo here, and drop any copy cached
            // under another session so it is never re-injected there.
            for (other, entries) in pendingLocalUserMessages where other != sid {
                let kept = entries.filter { $0.message.id != local.id || $0.message.content != local.content }
                pendingLocalUserMessages[other] = kept.isEmpty ? nil : kept
            }
            let position = messages.lastIndex(where: { $0.id == local.id }) ?? messages.endIndex
            let watermark = messages[..<position].lazy.map(\.id).filter { $0 > 0 }.max() ?? 0
            list.append(PendingEcho(message: local, watermark: watermark, matchKeys: keys))
        } else {
            return
        }
        pendingLocalUserMessages[sid] = list
    }

    /// Slash names this host's ACP adapter answers itself (no agent turn,
    /// so no user row): what it advertised, plus the static roster Scarf
    /// knows it always dispatches (`alwaysAvailableCommands`, minus the
    /// client-side `/new`) and the capability-gated `/steer` / `/queue`.
    var hermesDispatchedSlashNames: Set<String> {
        var names = Set(acpCommands.map { $0.name.lowercased() })
        for cmd in Self.alwaysAvailableCommands(capabilities: capabilitiesGate) where cmd.name != "new" {
            names.insert(cmd.name)
        }
        for cmd in Self.nonInterruptiveCommands
        where Self.nonInterruptiveSlashIsDispatched(cmd.name, capabilities: capabilitiesGate) {
            names.insert(cmd.name)
        }
        // `/undo` stores no user row; `/retry`'s row is the rewound turn's
        // text, never "/retry" — so neither echo waits for one.
        if capabilitiesGate.hasGatewayRewindCommands {
            names.formUnion(Self.gatewayRewindSlashNames)
        }
        return names
    }

    /// Texts one of which the state.db user row for this prompt contains,
    /// or `[]` when Hermes writes no user row for it. Hermes @ v2026.9.24:
    ///  - `session/prompt` strips the text and persists it
    ///    (`acp_adapter/server.py:805,818`), after
    ///    `_rewrite_prompt_for_interrupt` (`:701-723`) may have wrapped it
    ///    as "<cancelled prompt>\n\nUser correction/guidance after
    ///    interrupt: <text>" (`:201-202`) or unwrapped an idle `/steer`.
    ///  - With an image the plain-text override is refused
    ///    (`agent/session_persistence.py:69-77`) and the row is the text
    ///    parts joined with `"[screenshot]"` (`:108-119`): "look at
    ///    this\n[screenshot]", or just "[screenshot]" when there is no text.
    ///  - A slash name in the adapter's table is answered without a turn
    ///    (`server.py:827-837`), so no row — except `/steer` and `/queue`,
    ///    whose argument later lands as its own row (a steer-marker row,
    ///    `agent/prompt_builder.py:550-564`, or the queued prompt's turn).
    ///  - A mid-turn plain prompt is redirected (row = the text,
    ///    `agent/conversation_loop.py:319`) or queued (row when it runs).
    /// So the row CONTAINS the wire text in every shape; matching is by
    /// containment.
    static func persistedUserRowKeys(
        wireText: String,
        imageCount: Int,
        dispatchedSlashNames: Set<String>
    ) -> [String] {
        let wire = wireText.trimmingCharacters(in: .whitespacesAndNewlines)
        // Slash commands are text-only on Hermes's side: with media the
        // prompt goes to the agent even if it starts with "/".
        if imageCount == 0, wire.hasPrefix("/") {
            // Hermes splits on any whitespace and lower-cases the name
            // (`text.split(maxsplit=1)`, `acp_adapter/commands.py:99-101`).
            let body = wire.dropFirst()
            let nameEnd = body.firstIndex(where: \.isWhitespace) ?? body.endIndex
            let name = body[..<nameEnd].lowercased()
            if dispatchedSlashNames.contains(name) {
                guard name == "steer" || name == "queue" else { return [] }
                let args = body[nameEnd...].trimmingCharacters(in: .whitespacesAndNewlines)
                return args.isEmpty ? [] : [args]
            }
        }
        if wire.isEmpty {
            // "[Image attachment]" is the `persist_user_message` fallback
            // (`server.py:805`) a host that honoured the override stores.
            return imageCount > 0 ? ["[screenshot]", "[Image attachment]"] : []
        }
        return [wire]
    }

    /// Local ids of the echoes state.db has caught up with, plus every echo
    /// that expects no row. Echoes are taken in send order and each claims
    /// one unclaimed user row above its watermark; standalone compaction
    /// summaries (Hermes-authored user-role rows) never count. Two passes:
    /// first the shapes Hermes is known to store (`rowMatches(strict:)`),
    /// then plain containment for what is left — so a short prompt whose
    /// row never landed cannot claim a later prompt's row that merely
    /// contains its text while that prompt's own echo goes unmatched.
    static func settledEchoIds(_ echoes: [PendingEcho], persisted: [HermesMessage]) -> Set<Int> {
        var settled = Set<Int>()
        var rows = persisted
            .filter { $0.isUser && $0.id > 0 && !$0.isCompactionSummary }
            .sorted { $0.id < $1.id }
            .map { (id: $0.id, text: $0.content.trimmingCharacters(in: .whitespacesAndNewlines)) }
        var open: [PendingEcho] = []
        for echo in echoes {
            if echo.matchKeys.isEmpty {
                settled.insert(echo.message.id)
            } else {
                open.append(echo)
            }
        }
        for strict in [true, false] {
            var unmatched: [PendingEcho] = []
            for echo in open {
                if let idx = rows.firstIndex(where: { row in
                    row.id > echo.watermark
                        && echo.matchKeys.contains { rowMatches(row.text, key: $0, strict: strict) }
                }) {
                    settled.insert(echo.message.id)
                    rows.remove(at: idx)
                } else {
                    unmatched.append(echo)
                }
            }
            open = unmatched
        }
        return settled
    }

    /// Strict: the row IS the key, or one of the shapes Hermes wraps it in —
    /// "key\n[screenshot]" (image), "…\n[Additional user correction]\nkey"
    /// (stacked redirects, `agent/interrupt_control.py:298-300`), "…after
    /// interrupt: key" (`acp_adapter/server.py:201-202`), or the steer
    /// marker with the key on its own line (`agent/prompt_builder.py:550-552`).
    /// Loose: the row contains the key anywhere.
    private static func rowMatches(_ text: String, key: String, strict: Bool) -> Bool {
        guard strict else { return text.contains(key) }
        return text == key
            || text.hasPrefix(key + "\n")
            || text.hasSuffix("\n" + key)
            || text.hasSuffix(": " + key)
            || text.contains("\n" + key + "\n")
    }

    // MARK: - ACP Event Handling

    /// Open the replay-suppression gate: call at the point a prompt is
    /// actually handed to the agent (e.g. `ChatViewModel.sendViaACP`),
    /// independent of whether a local echo bubble was appended.
    /// `addUserMessage` also opens the gate, but send paths that echo
    /// the message BEFORE session setup completes lose that open when
    /// `setSessionId` resets the gate (autoStart), and paths that skip
    /// the echo never opened it at all — either way the turn's streamed
    /// chunks would be dropped as replay. Idempotent.
    public func markPromptSent() {
        hasUserSentPromptThisSession = true
    }

    /// Close the replay-suppression gate again after an echo opened it.
    ///
    /// For a send path that echoes the user's message BEFORE it calls
    /// `session/load` (Mac `autoStartACPAndSend`, typing after the
    /// connection was lost). Hermes streams the whole stored history as
    /// live updates inside the load call (`acp_adapter/server.py:579-589`,
    /// `_history_replay_updates` `:125-167` @ v2026.9.24); with the gate
    /// left open by `addUserMessage`, those replayed chunks and tool cards
    /// painted as new content after the new bubble (S02-F3). The send path
    /// reopens the gate with `markPromptSent` once the load has returned
    /// and its replay has drained.
    public func closeReplayGate() {
        hasUserSentPromptThisSession = false
    }

    /// True while a tool call has started and its completion has not
    /// arrived yet. Hermes sends nothing while a tool runs (only the
    /// start and the completion, `make_tool_progress_cb`,
    /// `acp_adapter/events.py:119-153` @ v2026.9.24), so a silent channel
    /// is expected then. The iOS stall detector reads this so it doesn't
    /// tear down a long-running command.
    public var hasToolCallInFlight: Bool { !openToolCallIds.isEmpty }

    /// Take back the newest local echo of `text`: it was never sent, so it
    /// must not stay in the transcript or come back from the pending cache.
    public func withdrawUserEcho(text: String) {
        guard let echo = messages.last(where: { $0.isUser && $0.id < 0 && $0.content == text }) else { return }
        messages.removeAll { $0.id == echo.id }
        for key in pendingLocalUserMessages.keys {
            pendingLocalUserMessages[key]?.removeAll { $0.message.id == echo.id }
        }
    }

    /// Add a user message immediately (before DB write) for instant UI feedback.
    public func addUserMessage(text: String) {
        // Fresh prompt → clear any stale error banner from a prior
        // failed attempt so we don't show "old error" + "still thinking…"
        // simultaneously. Matches the Mac ChatViewModel pattern.
        clearACPErrorState()
        // Mark this session as user-engaged so subsequent ACP content
        // events (chunks, tool calls, prompt completes) get processed
        // and rendered. Until this fires, those events are dropped
        // — see `handleACPEvent` for the rationale.
        hasUserSentPromptThisSession = true
        // A mid-turn send (`/steer`, a queued prompt, a voice request while
        // a turn runs) lands while the streaming bubble holds the running
        // turn's text and tool cards. Finalize it BEFORE appending, so the
        // partial reply keeps its place ahead of this message; the buffer
        // reset below used to strand the id-0 placeholder, and the turn's
        // next chunk then overwrote the text streamed so far.
        if isAgentWorking {
            finalizeStreamingMessage()
        }
        let id = nextLocalId
        nextLocalId -= 1
        let watermark = messages.lazy.map(\.id).filter { $0 > 0 }.max() ?? 0
        let message = HermesMessage(
            id: id,
            sessionId: sessionId ?? "",
            role: "user",
            content: text,
            toolCallId: nil,
            toolCalls: [],
            toolName: nil,
            timestamp: Date(),
            tokenCount: nil,
            finishReason: nil,
            reasoning: nil
        )
        messages.append(message)
        // Track the local message in the pending-user-messages cache
        // so a reset/resume cycle on this session before Hermes
        // persists the row can still re-inject it on return (#63).
        // Until the send path says what went on the wire
        // (`notePromptWire`), the typed text is the best guess.
        if let sid = sessionId {
            pendingLocalUserMessages[sid, default: []].append(PendingEcho(
                message: message,
                watermark: watermark,
                matchKeys: Self.persistedUserRowKeys(
                    wireText: text, imageCount: 0, dispatchedSlashNames: []
                )
            ))
        }
        // Per-turn stopwatch (v2.5): record the start time only when
        // we're entering a fresh agent turn. /steer-style mid-run sends
        // arrive while isAgentWorking is already true; preserve the
        // existing start so the captured duration reflects the FULL
        // turn (initial prompt → final reply), not just the time since
        // the user nudged.
        if !isAgentWorking {
            currentTurnStart = Date()
            turnLastAssistantId = nil
        }
        // Analytics turn clock. Same "only on a fresh turn" rule as the
        // stopwatch above, but with its own state so a mid-turn finalize
        // can't close it early.
        beginAnalyticsTurn()
        isAgentWorking = true
        streamingAssistantText = ""
        streamingThinkingText = ""
        streamingToolCalls = []
        streamingReplyId = nil
        finalizedReplyMessageIds = [:]
        cancelStreamingFlush()
        buildMessageGroups()
        // User just submitted — jump to the bottom so they see their message
        // and the incoming response. `.defaultScrollAnchor(.bottom)` handles
        // slow streaming fine, but rapid responses (slash commands especially)
        // arrive faster than the anchor can track.
        requestScrollToBottom()
    }

    // MARK: - Analytics: agent turn lifecycle

    /// Map an ACP `stopReason` onto the taxonomy's `error_kind`. `nil` means
    /// "this turn succeeded" — only `end_turn` qualifies.
    ///
    /// The input is a small closed vocabulary Hermes emits, but it is still a
    /// *string from the agent*, so it is never forwarded: anything
    /// unrecognized collapses to `agent_error` rather than leaking through.
    static func analyticsTurnErrorKind(stopReason: String) -> String? {
        switch stopReason.lowercased() {
        case "end_turn":
            return nil
        case "cancelled", "canceled":
            // A user-cancelled turn is not an agent failure; it gets its own
            // kind so the failure rate isn't inflated by people changing
            // their minds mid-run.
            return "cancelled"
        case "timeout", "timed_out":
            return "timeout"
        default:
            // `refusal`, `error`, `max_tokens`, and anything a future Hermes
            // invents.
            return "agent_error"
        }
    }

    /// Open an analytics turn. Idempotent for the turn's lifetime — a
    /// `/steer`-style mid-run send must not restart the clock or wipe the
    /// tool-call tally.
    private func beginAnalyticsTurn() {
        guard analyticsTurnStart == nil else { return }
        analyticsTurnStart = Date()
        analyticsTurnToolCalls = 0
    }

    /// Close the in-flight analytics turn, emitting exactly one terminal
    /// event. A second call (a connection-lost arriving after the prompt
    /// already completed, a retry ladder, a `reset()` mid-stream) finds
    /// `analyticsTurnStart == nil` and does nothing.
    ///
    /// - Parameter errorKind: `nil` for a successful turn.
    private func endAnalyticsTurn(errorKind: String?) {
        guard let start = analyticsTurnStart else { return }
        analyticsTurnStart = nil
        let toolCalls = analyticsTurnToolCalls
        analyticsTurnToolCalls = 0
        if let errorKind {
            ScarfAnalytics.record("agent_turn_failed", ["error_kind": errorKind])
        } else {
            ScarfAnalytics.record("agent_turn_completed", [
                "duration_bucket": ScarfAnalytics.durationBucket(Date().timeIntervalSince(start)),
                "tool_call_count_bucket": ScarfAnalytics.toolCallCountBucket(toolCalls),
            ])
        }
    }

    /// Abandon the in-flight turn without reporting it. Used by `reset()`:
    /// the user switched sessions or restarted the chat, so whatever was in
    /// flight has no honest outcome to record.
    private func discardAnalyticsTurn() {
        analyticsTurnStart = nil
        analyticsTurnToolCalls = 0
    }

    /// Emit `session_resume_fallback {kind: slash_command_fallback}` the first
    /// time this session has to fall back to the static command list because
    /// Hermes never advertised one (it doesn't re-emit
    /// `available_commands_update` after `session/load`). Latched — see
    /// `analyticsReportedSlashFallback`.
    private func noteSlashCommandFallbackIfNeeded() {
        guard !analyticsReportedSlashFallback,
              sessionId != nil,
              acpCommands.isEmpty else { return }
        analyticsReportedSlashFallback = true
        ScarfAnalytics.record("session_resume_fallback", ["kind": "slash_command_fallback"])
    }

    /// Process a streaming ACP event and update the message list.
    public func handleACPEvent(_ event: ACPEvent) {
        // Cross-session guard: drop events that arrived for a session
        // we're no longer attached to. The previous client's event task
        // is cancelled fire-and-forget in `stop()` (cancellation is a
        // signal, not a synchronous join), so a straggling buffered
        // chunk can land after `vm.reset()` + `setSessionId(new)`. Once
        // the user sends their first prompt the engagement gate opens
        // and the stale chunk would otherwise render as a bubble in
        // the new chat — surfaced in TestFlight feedback as "initial
        // chat message shows from another chat" (AFI4q5, 2026-05-10).
        // `.connectionLost` carries no session id and always passes
        // (it's a transport-level signal, not session-scoped).
        if let mine = sessionId,
           let theirs = event.sessionId,
           theirs != mine {
            return
        }
        // Drop streamed content events until a prompt has been sent in
        // the currently-attached session. Hermes' ACP adapter sometimes
        // emits a stream of agent events after `session/load`
        // (replaying the recent transcript or auto-resuming work for
        // sessions with persistent goals / queued prompts), which the
        // user perceives as bubbles materializing one-by-one when they
        // open an old chat. The DB-fetched history is authoritative for
        // what's already there; once a prompt is actually sent, live
        // agent activity flows through normally.
        //
        // Non-content events (`availableCommands`, `permissionRequest`,
        // `connectionLost`) are always processed — they carry session
        // chrome the user needs regardless of who initiated.
        //
        // `promptComplete` is ALSO never gated (S2, 2026-07-13): it is
        // not part of the replay — the parser never emits it; the send
        // path synthesizes it from `sendPrompt`'s return — and it
        // carries the turn's accounting, the `isAgentWorking` clear,
        // and the no-output failure bubble. Dropping it left a turn
        // whose gate bookkeeping slipped stuck on "Agent working…"
        // forever with no failure feedback.
        if !hasUserSentPromptThisSession {
            switch event {
            // Compaction-summary-flagged replay chunks (Hermes v0.20
            // `_meta.hermes.compactionSummary`) are NOT special-cased
            // here: the DB-hydrated history is authoritative for them
            // too — `HermesDataService.messageFromRow` classifies the
            // persisted rows by their handoff markers and sets the
            // styling flags there, so letting the replay copies through
            // would only double-render (or be clobbered by the
            // subsequent `loadSessionHistory` wholesale replace).
            case .toolCallUpdate(_, let update) where closesQueuedPermission(update):
                // Hermes closing a permission request that is on screen
                // (it stopped waiting). The request itself is processed
                // before engagement, so its close must be too, or the
                // sheet stays up for an answer nobody reads (t-14157321).
                closePermissionHermesSettled(update)
                return
            case .messageChunk, .userMessageChunk, .thoughtChunk, .toolCallStart,
                 .toolCallUpdate:
                ScarfMon.event(.chatStream, "mac.handleACPEvent.preEngagementDropped", count: 1)
                return
            case .promptComplete, .permissionRequest, .connectionLost,
                 .availableCommands, .sessionInfoUpdate, .currentModeUpdate, .configOptionUpdate, .unknown:
                break
            }
        }
        switch event {
        case .messageChunk(_, let text, _, _, let messageId):
            if let messageId, replaceWithRewrittenReply(messageId: messageId, text: text) { break }
            startNewReplyIfIdChanged(messageId)
            appendMessageChunk(text: text)
        case .userMessageChunk:
            // `user_message_chunk` only ever carries replayed history
            // (Scarf never sends a live one, and the pre-engagement
            // gate above drops replay). Anything that slips through
            // post-engagement is defensively ignored — the DB-hydrated
            // history owns replayed user turns.
            break
        case .thoughtChunk(_, let text, let messageId):
            startNewReplyIfIdChanged(messageId)
            appendThoughtChunk(text: text)
        case .toolCallStart(_, let call):
            handleToolCallStart(call)
        case .toolCallUpdate(_, let update):
            handleToolCallComplete(update)
        case .permissionRequest(_, let requestId, let request):
            enqueuePermission(PendingPermission(
                requestId: requestId,
                title: request.toolCallTitle,
                kind: request.toolCallKind,
                options: request.options,
                toolCallId: request.toolCallId,
                optionKinds: request.optionKinds,
                prompt: PermissionPrompt(
                    toolCallId: request.toolCallId,
                    gatewayBacked: capabilitiesGate.hasGatewayBackedACP)
            ))
        case .promptComplete(_, let response):
            handlePromptComplete(response: response)
        case .connectionLost(let reason):
            handleConnectionLost(reason: reason)
        case .availableCommands(_, let commands):
            acpCommands = parseACPCommands(commands)
        case .sessionInfoUpdate(_, _, _, let provenance):
            // The sidebar title mutation is owned by the platform chat VM
            // (ChatViewModel on Mac / ChatView on iOS), which intercepts
            // this event in its ACP event loop and updates recentSessions /
            // sessionPreviews in place. The transcript only follows a
            // compression rotation: the next turns are stored under the new
            // internal id, and every DB read must cover it (R14-2).
            if let current = provenance?.currentHermesSessionId {
                noteSessionRotation(to: current)
            }
        case .currentModeUpdate(_, let modeId):
            // Another surface changed the session's edit-approval mode on
            // the gateway (`_project_mode`, acp_adapter/gateway_server.py:
            // 1051-1062 @ v0.22.5): the chip follows. An id Scarf doesn't
            // know leaves it alone.
            if capabilitiesGate.hasGatewayBackedACP, let mode = ACPApprovalMode(rawValue: modeId) {
                activeApprovalMode = mode
            }
        case .configOptionUpdate(_, let options):
            applyConfigOptions(options)
        case .unknown:
            break
        }
    }

    private func parseACPCommands(_ commands: [[String: Any]]) -> [HermesSlashCommand] {
        var result: [HermesSlashCommand] = []
        for entry in commands {
            guard let rawName = entry["name"] as? String else { continue }
            // Hermes sends names either as "compress" or "/compress"
            let name = rawName.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard !name.isEmpty else { continue }
            let description = (entry["description"] as? String) ?? ""
            var hint: String? = nil
            if let input = entry["input"] as? [String: Any],
               let h = input["hint"] as? String,
               !h.isEmpty {
                hint = h
            }
            result.append(HermesSlashCommand(
                name: name,
                description: description,
                argumentHint: hint,
                source: .acp
            ))
        }
        return result
    }

    /// Load project-scoped slash commands from
    /// `<projectPath>/.scarf/slash-commands/` off the main actor and
    /// publish them. Safe to call repeatedly — replaces the existing
    /// list (e.g., when the user adds / edits / deletes commands).
    /// Pass `nil` to clear (e.g., on session de-attribution from a
    /// project, or quick-chat sessions).
    public func loadProjectScopedCommands(at projectPath: String?) {
        guard let projectPath else {
            projectScopedCommands = []
            return
        }
        let ctx = context
        Task.detached { [weak self] in
            let svc = ProjectSlashCommandService(context: ctx)
            let loaded = svc.loadCommands(at: projectPath)
            await MainActor.run { [weak self] in
                self?.projectScopedCommands = loaded
            }
        }
    }

    /// Load the global Scarf slash commands from
    /// `~/.hermes/scarf/slash-commands/`. Populated by
    /// `SlashCommandBootstrapService` on app launch; this reads what's
    /// on disk so user edits (and version bumps from a future app
    /// release) reach the menu without a relaunch. Safe to call
    /// repeatedly. Should be called at chat-open time alongside
    /// `loadProjectScopedCommands`.
    public func loadGlobalScopedCommands() {
        let ctx = context
        Task.detached { [weak self] in
            let svc = ProjectSlashCommandService(context: ctx)
            let loaded = svc.loadGlobalCommands()
            await MainActor.run { [weak self] in
                self?.globalScopedCommands = loaded
            }
        }
    }

    /// Finalize the streaming bubble when a chunk belongs to a different
    /// Hermes reply than the one being streamed. Hermes answers a mid-turn
    /// send with an id-less status line ("⏩ Steer queued for the active
    /// turn: …", "Queued for the next turn. (1 queued)" —
    /// `acp_adapter/commands.py:290-310`, `server.py:827-843` @ v2026.9.24)
    /// while the resumed turn streams under its own UUID
    /// (`events.py:185-236`); without this the two were glued into one
    /// bubble with no separator.
    private func startNewReplyIfIdChanged(_ messageId: String?) {
        if messageId != streamingReplyId,
           !streamingAssistantText.isEmpty || !streamingThinkingText.isEmpty {
            finalizeStreamingMessage()
            buildMessageGroups()
        }
        streamingReplyId = messageId
    }

    /// A plugin-rewritten reply (R09 carry-over, S02-F4). When a
    /// `transform_llm_output` hook changes a streamed reply, Hermes sends
    /// the WHOLE rewritten text as one more chunk under the streamed
    /// bubble's id, meaning "replace" (acp_adapter/server.py:971-981 @
    /// v2026.9.24); it never re-sends an unchanged streamed reply. Two
    /// shapes are recognisable and replace instead of appending:
    /// - the id belongs to a reply already finalized this turn (a tool
    ///   round or a thought ended it): only the rewrite reuses a closed id;
    /// - the id is the reply still streaming and the chunk restates all of
    ///   its text so far (a plugin that appends or wraps a footer). A real
    ///   delta never repeats the whole reply before it — once the reply is
    ///   long enough that a delta can't start with it by chance (a reply of
    ///   "*" or "1" followed by "**Note" or "10" would otherwise lose text).
    /// A rewrite of a still-open reply that does not restate it cannot be
    /// told apart from a delta and still appends; the stored row (and so
    /// the next load) has the rewritten text.
    /// Shortest streamed reply the restating-prefix rule applies to.
    static let rewriteRestateMinimumLength = 24

    private func replaceWithRewrittenReply(messageId: String, text: String) -> Bool {
        if messageId == streamingReplyId,
           streamingAssistantText.count >= Self.rewriteRestateMinimumLength,
           text.count > streamingAssistantText.count,
           text.hasPrefix(streamingAssistantText) {
            streamingAssistantText = text
            scheduleStreamingUpsert()
            return true
        }
        if let localId = finalizedReplyMessageIds[messageId],
           let idx = messages.firstIndex(where: { $0.id == localId }) {
            messages[idx] = messages[idx].withContent(text)
            buildMessageGroups()
            return true
        }
        return false
    }

    private func appendMessageChunk(text: String) {
        // ScarfMon "first byte" — fires once per turn, on the first
        // visible message chunk. Splits "user tap → first byte"
        // (network + Hermes thinking) from "first byte → turn end"
        // (streaming + Scarf rendering) so we can attribute slow-feel
        // bugs to the right side. `bytes` carries the first chunk's
        // size, not the full turn.
        if streamingAssistantText.isEmpty && currentTurnStart != nil && turnLastAssistantId == nil {
            ScarfMon.event(.chatStream, "firstByte", count: 1, bytes: text.utf8.count)
        }
        streamingAssistantText += text
        // Text is streaming — the growing text bubble is its own
        // progress signal; the ActivityBubble live status stands down.
        setLiveActivityStatus(nil)
        scheduleStreamingUpsert()
    }

    private func appendThoughtChunk(text: String) {
        if streamingThinkingText.isEmpty && currentTurnStart != nil && turnLastAssistantId == nil {
            ScarfMon.event(.chatStream, "firstThoughtByte", count: 1, bytes: text.utf8.count)
        }
        streamingThinkingText += text
        if streamingAssistantText.isEmpty {
            setLiveActivityStatus(.reasoning)
        }
        scheduleStreamingUpsert()
    }

    // MARK: - Live activity status (P2)

    /// Scarf-composed live status for the in-flight turn, shown by the
    /// trailing ActivityBubble while no visible text is streaming.
    /// Derived from live ACP events (never from the poll-based
    /// `sessions.last_activity_description` column, which lags).
    /// `nil` = no status to show: either the turn hasn't produced its
    /// first event yet (the "Working · 0:12" elapsed indicator covers that
    /// gap) or visible text is streaming (the text bubble itself is
    /// the progress signal).
    public enum LiveActivityStatus: Equatable, Sendable {
        /// A tool call is executing; payload is its function name.
        case runningTool(String)
        /// Thought-stream bytes are arriving with no visible text yet.
        case reasoning
        /// Between events — waiting on the model's next output.
        case receiving
    }

    public private(set) var liveActivityStatus: LiveActivityStatus?

    /// Equality-guarded setter: `@Observable` fires on every mutation,
    /// and thought chunks arrive at chunk rate — writing an unchanged
    /// `.reasoning` per chunk would invalidate the transcript's
    /// trailing group tens of times per second for nothing.
    private func setLiveActivityStatus(_ status: LiveActivityStatus?) {
        guard liveActivityStatus != status else { return }
        liveActivityStatus = status
    }

    private func handleToolCallStart(_ call: ACPToolCallEvent) {
        let toolCall = HermesToolCall(
            callId: call.toolCallId,
            functionName: call.functionName,
            arguments: call.argumentsJSON,
            startedAt: Date(),
            livePreview: call.livePreview
        )
        streamingToolCalls.append(toolCall)
        openToolCallIds.insert(call.toolCallId)
        setLiveActivityStatus(.runningTool(call.functionName))
        // Tally for `agent_turn_completed`'s bucket. Counted at *start* so a
        // turn cut short by a disconnect still has an honest tally; the
        // running total survives the per-tool-call `finalizeStreamingMessage`
        // that clears `streamingToolCalls`.
        analyticsTurnToolCalls += 1
        upsertStreamingMessage()
    }

    private func handleToolCallComplete(_ update: ACPToolCallUpdateEvent) {
        // Only close calls we saw start, and each at most once. Hermes
        // >= v0.21.4 (v2026.9.21) closes the synthetic tool call carried
        // INSIDE a `session/request_permission` — ids `perm-check-N`
        // (acp_adapter/permissions.py:54-64, closed at :113) and
        // `edit-approval-N` (edit_approval.py:199-207, wired with
        // `send_update` at server.py:922-929) — with a bare
        // `tool_call_update` that never had a `tool_call` start. Treating
        // it as a completion finalized the streaming message mid-turn
        // (locking a still-running tool out of its own result's telemetry)
        // and appended an empty `role: "tool"` row.
        //
        // Deliberately ungated: through v0.21.3 the only `tool_call_update`
        // emitter is `build_tool_complete` (acp_adapter/tools.py:829 @
        // v2026.9.14), sent by the step callback for an id it popped off
        // the per-turn queue that `tool.started` → `tool_call` filled
        // (events.py) — every update Scarf could receive has a start, and
        // the pre-engagement gate drops starts and updates alike. So the
        // guard is a no-op on pre-target hosts. The dedupe half is the
        // same: one terminal update per id at every tag (v0.21.4's
        // `tool.completed` close, step-callback fallback and turn-end
        // `flush_open_tool_calls` each pop the id first).
        guard openToolCallIds.remove(update.toolCallId) != nil else {
            ScarfMon.event(.chatStream, "toolCallUpdate.unknownIdDropped", count: 1)
            closePermissionHermesSettled(update)
            return
        }
        // Populate live telemetry on the matching streaming call BEFORE
        // finalizing — once finalize runs, streamingToolCalls is cleared
        // and the call is locked into the parent HermesMessage's `let
        // toolCalls`. Mutating here lets `finalizeStreamingMessage()`
        // promote a HermesToolCall that already carries duration +
        // exitCode for the inspector to render. No-op for sessions
        // loaded from `state.db` (no live event ever fires).
        if let idx = streamingToolCalls.firstIndex(where: { $0.callId == update.toolCallId }) {
            Self.applyCompletion(update, to: &streamingToolCalls[idx])
        } else {
            // P9: a mid-turn send (`addUserMessage` while the agent works)
            // finalizes the streaming bubble with this call still OPEN, so
            // it is already locked into a permanent message. Patch it there
            // by callId, or the inspector shows it without duration / exit
            // code / backfilled arguments forever.
            patchFinalizedToolCall(update)
        }
        // Tool finished; until the next event lands we're waiting on
        // the model again.
        setLiveActivityStatus(.receiving)

        // Finalize the streaming assistant message (with its tool calls) as a permanent message
        finalizeStreamingMessage()

        // Add tool result message
        let id = nextLocalId
        nextLocalId -= 1
        messages.append(HermesMessage(
            id: id,
            sessionId: sessionId ?? "",
            role: "tool",
            content: update.rawOutput ?? update.content,
            toolCallId: update.toolCallId,
            toolCalls: [],
            toolName: nil,
            timestamp: Date(),
            tokenCount: nil,
            finishReason: nil,
            reasoning: nil
        ))
        buildMessageGroups()
    }

    /// Live telemetry from a completing update: duration since the start
    /// event, a synthetic exit code, and the real arguments when the start
    /// event omitted `rawInput` (stored as the literal "{}" placeholder).
    private static func applyCompletion(_ update: ACPToolCallUpdateEvent, to call: inout HermesToolCall) {
        if let started = call.startedAt {
            call.duration = Date().timeIntervalSince(started)
        }
        call.exitCode = exitCode(forStatus: update.status)
        let stored = call.arguments
        if stored.isEmpty || stored == "{}",
           let backfilled = update.argumentsJSON {
            call.arguments = backfilled
        }
    }

    /// Apply a completion to a call that was already finalized into a
    /// permanent assistant message (see `handleToolCallComplete`). Searches
    /// newest-first — the call belongs to the running turn — and rebuilds
    /// that one message, every other field unchanged.
    private func patchFinalizedToolCall(_ update: ACPToolCallUpdateEvent) {
        guard let msgIdx = messages.lastIndex(where: { msg in
                  msg.isAssistant && msg.toolCalls.contains { $0.callId == update.toolCallId }
              }),
              let callIdx = messages[msgIdx].toolCalls.firstIndex(where: { $0.callId == update.toolCallId })
        else { return }
        let old = messages[msgIdx]
        var calls = old.toolCalls
        Self.applyCompletion(update, to: &calls[callIdx])
        withTransaction(Transaction(animation: nil)) {
            messages[msgIdx] = HermesMessage(
                id: old.id,
                sessionId: old.sessionId,
                role: old.role,
                content: old.content,
                toolCallId: old.toolCallId,
                toolCalls: calls,
                toolName: old.toolName,
                timestamp: old.timestamp,
                tokenCount: old.tokenCount,
                finishReason: old.finishReason,
                reasoning: old.reasoning,
                reasoningContent: old.reasoningContent,
                reasoningContentAvailable: old.reasoningContentAvailable,
                isCompactionSummary: old.isCompactionSummary,
                containsCompactionSummary: old.containsCompactionSummary
            )
        }
    }

    /// Derive a synthetic exit code from the ACP update event's status
    /// string. Hermes reports `completed`/`error`/`failed`/`canceled`;
    /// we collapse to 0 for success, 1 for known-failure variants, nil
    /// for anything else (so the inspector renders "—" rather than
    /// fabricating a value).
    private static func exitCode(forStatus status: String) -> Int? {
        switch status.lowercased() {
        case "completed", "success", "ok": return 0
        case "error", "failed", "canceled", "cancelled": return 1
        default: return nil
        }
    }

    private func handlePromptComplete(response: ACPPromptResult) {
        // Detect a failed prompt that produced no assistant output — e.g.
        // Hermes returning `stopReason: "refusal"` when the session was
        // silently garbage-collected, or `"error"` when the ACP call itself
        // threw. Without surfacing this, the user sees their prompt sitting
        // alone under "Agent working…" that never completes with any text.
        let hadAssistantOutput = streamingAssistantText.isEmpty == false
            || messages.last?.isAssistant == true
        finalizeStreamingMessage()
        closeTurnStopwatch()
        // The turn is over: a `tool_call_update` still on its way for one
        // of its calls must not close a call of the NEXT turn's stream
        // (below v0.21.4 there is no turn-end flush, so a call can stay
        // open forever). Same in the two disconnect paths.
        openToolCallIds.removeAll()
        // Consume the intentional-cancel marker whatever this turn's
        // outcome — it belongs to this turn only.
        let cancelWasRequested = turnCancelRequested
        turnCancelRequested = false
        let stoppedByUser = turnStoppedByUser
        turnStoppedByUser = false
        // The turn these belong to is over. An unanswered request that
        // outlived its turn (agent cancelled, tool abandoned, the turn
        // errored out from under a parallel tool call) must be DROPPED,
        // not carried into the next turn — otherwise the user gets a
        // sheet asking them to approve work that already finished, and
        // answering it goes nowhere. Only reachable when something went
        // sideways: a healthy turn can't complete while a tool call is
        // still blocked on approval.
        clearPendingPermissions()

        // Hermes answers `cancelled` only for a turn whose `session/cancel`
        // it received (`_finish_turn`, acp_adapter/server.py:965,999 @
        // v2026.9.24) — and Scarf is the only client of its `hermes acp`
        // process. So a cancel is never a failure: no error banner ever,
        // and when Scarf asked for it on purpose (a Live Voice barge-in,
        // `noteTurnCancelRequested`) no bubble either. The teardown path's
        // synthesized cancel (`stopACP` mid-turn) still gets its bubble —
        // there the user did not ask for the turn to stop.
        let isCancelled = Self.isCancelledStopReason(response.stopReason)
        if !hadAssistantOutput, response.stopReason != "end_turn",
           !(isCancelled && cancelWasRequested) {
            let reason: String
            switch response.stopReason {
            case "refusal":
                reason = "The agent refused to respond (the session may have been cleared on the server). Try starting a new session from the Session menu."
            case "error":
                reason = "The prompt failed — check the ACP error banner above for details."
            case "max_tokens":
                reason = "The response was cut off before the agent could produce any output (max_tokens reached before any tokens were emitted)."
            default:
                reason = "The prompt ended without a response (stopReason: \(response.stopReason))."
            }
            let id = nextLocalId
            nextLocalId -= 1
            messages.append(HermesMessage(
                id: id,
                sessionId: sessionId ?? "",
                role: "system",
                content: reason,
                toolCallId: nil,
                toolCalls: [],
                toolName: nil,
                timestamp: Date(),
                tokenCount: nil,
                finishReason: response.stopReason,
                reasoning: nil
            ))
            // Pass-1 M7 #2: surface the same failure as a top-of-chat
            // error banner with the stderr tail, so users don't have
            // to rely solely on the system-message to understand why
            // nothing happened. The controller registers
            // `acpStderrProvider`; if absent, the banner still shows
            // with the hint fallback.
            // A failed `session/prompt` RPC already recorded Hermes's own
            // text (`recordACPFailure`) before its host synthesized this
            // `error` stop: the generic line must not replace it.
            let alreadyExplained = response.stopReason == "error" && acpError != nil
            if alreadyExplained, acpFailureHasNoServerText, acpErrorHint == nil {
                acpErrorHint = Self.fallbackHint(for: response.stopReason)
            }
            if !isCancelled && !alreadyExplained {
                Task { await self.recordPromptStopFailureUsingProvider(stopReason: response.stopReason) }
            }
        }

        if isCancelled && stoppedByUser {
            appendTurnStoppedNote(
                carriesForward: capabilitiesGate.hasACPStoppedPromptCarriedForward)
        }

        // The prompt's `usage` is the session's RUNNING total, not this
        // turn's: Hermes copies the agent's `session_*` counters into the
        // turn result (`run_agent.py:14337` @ v2026.5.7,
        // `agent/turn_finalizer.py:30-34` @ v2026.9.24) and the gateway path
        // sends the owner's session counters (`turn_usage`,
        // acp_adapter/gateway_session_meta.py:117-124 @ v0.22.5). Summing
        // them per turn double-counted every earlier turn. v2026.3.30 sent
        // no usage at all (its result has no `usage` key), which is all
        // zeros here. Replace only when the response carried a figure: a
        // synthesized failure result and a usage-less response are zeros
        // and must not wipe the running total.
        if response.inputTokens > 0 || response.outputTokens > 0
            || response.thoughtTokens > 0 || response.cachedReadTokens > 0 {
            acpInputTokens = response.inputTokens
            acpOutputTokens = response.outputTokens
            acpThoughtTokens = response.thoughtTokens
            acpCachedReadTokens = response.cachedReadTokens
        }
        // Compression count is a session-wide running total emitted by
        // Hermes; each prompt response carries the latest value, so we
        // replace rather than accumulate. The `max` guard tolerates
        // pre-v0.13 hosts (which emit 0) being upgraded server-side
        // mid-session — once a real number lands the count resumes from
        // there rather than snapping back to 0.
        acpCompressionCount = max(acpCompressionCount, response.compressionCount)
        // The turn's one terminal event. `end_turn` is the only success;
        // everything else maps onto a bounded `error_kind`.
        endAnalyticsTurn(errorKind: Self.analyticsTurnErrorKind(stopReason: response.stopReason))
        isAgentWorking = false
        setLiveActivityStatus(nil)
        // v2.8 / Hermes v0.13 — `/queue`-deferred prompts. Hermes runs
        // EVERY queued prompt inside the owning turn's `session/prompt`
        // before it answers (`_finish_turn` drains in its `finally`,
        // `_drain_queued_prompts` loops until empty — acp_adapter/
        // server.py:985-1011 @ v2026.9.24), so by the time this turn
        // completes nothing is left queued. Clear the whole mirror, not one
        // entry (S02-F3). A cancelled turn drains the same way.
        //
        // Gateway-backed ACP from v0.22.3 runs a `/queue` prompt as its OWN
        // admission (`ROUTES['queue']`, acp_adapter/gateway_commands.py:286
        // → `prompt` waits for that admission's terminal,
        // gateway_server.py:621-704 @ v0.22.5), so the running turn's
        // `session/prompt` returns BEFORE the queued one runs. (At v0.22.1
        // the `/queue` prompt fails at once with `unsupported_command`,
        // gateway_server.py:434-440 @ v0.22.1; the running turn ends this
        // as usual.) The Mac send path therefore counts that
        // `/queue` as an interruptive turn (ScarfGo counts every turn), and
        // the running turn's return never reaches here while it is in
        // flight: this clear runs when the last queued prompt finished.
        if !queuedPrompts.isEmpty {
            queuedPrompts = []
        }
        // TODO(v2.8.1): when this completes after an auto-resumed
        // checkpoint (Hermes v0.13's "Auto-resume interrupted sessions
        // after gateway restart"), surface a one-shot "Auto-resumed
        // from checkpoint" indicator. Wire-shape unknown until a v0.13
        // dogfooding pass confirms whether the resume lands as a
        // visible ACP event or is purely server-side. Deferred from
        // v2.8.0 per WS-2 plan Q3.
        buildMessageGroups()
        // Final position after the prompt settles. Catches fast responses
        // (slash commands, short replies) where `.defaultScrollAnchor(.bottom)`
        // didn't quite track the abrupt content growth.
        requestScrollToBottom()
    }

    private func handleConnectionLost(reason: String) {
        finalizeStreamingMessage()
        closeTurnStopwatch()
        // The turn died with the connection; no update for its calls can
        // arrive over a new one (see `handlePromptComplete`).
        openToolCallIds.removeAll()
        turnCancelRequested = false
        turnStoppedByUser = false
        let id = nextLocalId
        nextLocalId -= 1
        messages.append(HermesMessage(
            id: id,
            sessionId: sessionId ?? "",
            role: "system",
            content: Self.connectionLostNote(reason: reason, gatewayBacked: capabilitiesGate.hasGatewayBackedACP),
            toolCallId: nil,
            toolCalls: [],
            toolName: nil,
            timestamp: Date(),
            tokenCount: nil,
            finishReason: nil,
            reasoning: nil
        ))
        // A turn that died with the connection. No-op if the prompt already
        // completed and this is the transport noticing afterwards.
        endAnalyticsTurn(errorKind: "connection_lost")
        isAgentWorking = false
        setLiveActivityStatus(nil)
        clearPendingPermissions()
        buildMessageGroups()
    }

    /// The transcript line for a connection Scarf could not get back.
    ///
    /// On gateway-backed ACP the turn is not this process's: closing the
    /// editor connection tears down only its own view of the session
    /// (`aclose`, acp_adapter/gateway_server.py:1165-1178 @ v0.22.5) and
    /// the profile gateway keeps running the turn, so the line must not
    /// read as if it stopped.
    nonisolated static func connectionLostNote(reason: String, gatewayBacked: Bool) -> String {
        gatewayBacked
            ? String(localized: "Connection lost: \(reason). A turn that was running keeps running on the Hermes gateway — resume the session from the Session menu to see how it ended.")
            : "Connection lost: \(reason). Use the Session menu to start or resume a session."
    }

    // MARK: - Streaming Message Management

    private static let streamingId = 0

    /// Insert or update the in-progress streaming assistant message (id=0).
    ///
    /// On update we preserve the first-seen timestamp; otherwise the
    /// per-chunk re-stamp would let a finalize race surface as the
    /// assistant landing ahead of its user prompt in the chronological
    /// sort (the prompt-jump bug).
    private func upsertStreamingMessage() {
        let existingIdx = messages.firstIndex(where: { $0.id == Self.streamingId })
        let timestamp = existingIdx.map { messages[$0].timestamp } ?? Date()
        let msg = HermesMessage(
            id: Self.streamingId,
            sessionId: sessionId ?? "",
            role: "assistant",
            content: streamingAssistantText,
            toolCallId: nil,
            toolCalls: streamingToolCalls,
            toolName: nil,
            timestamp: timestamp,
            tokenCount: nil,
            finishReason: nil,
            reasoning: streamingThinkingText.isEmpty ? nil : streamingThinkingText
        )

        if let idx = existingIdx {
            messages[idx] = msg
        } else {
            messages.append(msg)
        }
        patchTrailingGroupForStreaming(streamingMsg: msg)
    }

    /// Per-chunk fast path for `messageGroups` (issue #46). Mutates
    /// only the trailing group's assistant entry instead of rebuilding
    /// the entire `messageGroups` array via `buildMessageGroups()` on
    /// every streamed token.
    ///
    /// Falls back to a full rebuild whenever it can't safely patch:
    ///  - no trailing group exists yet (e.g. first chunk after `reset`)
    ///  - the trailing group is a user-only group (the very first chunk
    ///    of a brand-new turn — we need a full rebuild so the assistant
    ///    is grouped under the right user message)
    ///
    /// Other call sites of `buildMessageGroups()` are intentionally
    /// untouched: they handle structural events (user message, tool
    /// call complete, finalize, session resume) where group boundaries
    /// can change, and a full rebuild is the right move there.
    private func patchTrailingGroupForStreaming(streamingMsg: HermesMessage) {
        guard let lastIdx = messageGroups.indices.last else {
            buildMessageGroups()
            return
        }
        let trailing = messageGroups[lastIdx]
        var assistants = trailing.assistantMessages
        if let i = assistants.firstIndex(where: { $0.id == Self.streamingId }) {
            assistants[i] = streamingMsg
        } else {
            assistants.append(streamingMsg)
        }
        messageGroups[lastIdx] = MessageGroup(
            id: trailing.id,
            userMessage: trailing.userMessage,
            assistantMessages: assistants,
            toolResults: trailing.toolResults
        )
    }

    /// End the in-flight turn's stopwatch: record ONE duration (prompt
    /// sent → turn over) on the turn's last finalized assistant message.
    /// Called on every terminal path — prompt complete (incl. cancel /
    /// stop / error stop reasons), connection lost, disconnect. A turn
    /// that produced no assistant message records nothing. #148.
    private func closeTurnStopwatch(now: Date = Date()) {
        defer {
            currentTurnStart = nil
            turnLastAssistantId = nil
        }
        guard let start = currentTurnStart,
              let id = turnLastAssistantId,
              messages.contains(where: { $0.id == id }) else { return }
        liveTurnDurations[id] = now.timeIntervalSince(start)
        refreshTurnDurations()
    }

    /// Longest history-derived duration shown; anything longer (clock
    /// skew, a session resumed days later) is hidden rather than shown.
    nonisolated static let maxDerivedTurnDuration: TimeInterval = 6 * 60 * 60

    /// Per-turn durations for persisted history, derived purely from the
    /// already-loaded rows' `timestamp`s (no extra state.db query, so no
    /// main-actor I/O — C10): user row → the LAST assistant row before
    /// the next user row. Only DB rows (id > 0) get a value. A missing
    /// timestamp on either end, a negative gap, or one over
    /// `maxDerivedTurnDuration` yields no entry (pill hidden). #148.
    nonisolated static func derivedHistoryTurnDurations(from messages: [HermesMessage]) -> [Int: TimeInterval] {
        var result: [Int: TimeInterval] = [:]
        var userStart: Date?
        var lastAssistant: HermesMessage?
        var inTurn = false
        func close() {
            guard inTurn, let start = userStart, let last = lastAssistant,
                  let end = last.timestamp else { return }
            let d = end.timeIntervalSince(start)
            if d >= 0, d <= maxDerivedTurnDuration { result[last.id] = d }
        }
        for m in messages {
            if m.isUser {
                // A local (not-yet-persisted) user row still ends the
                // previous turn, but starts none of its own.
                close()
                inTurn = m.id > 0
                userStart = m.timestamp
                lastAssistant = nil
            } else if m.isAssistant, m.id > 0 {
                lastAssistant = m
            }
        }
        close()
        return result
    }

    /// Rebuild the public `turnDurations` from history + live entries.
    /// Assigns only on change so an unchanged map doesn't invalidate views.
    private func refreshTurnDurations() {
        var merged = Self.derivedHistoryTurnDurations(from: messages)
        // The live stopwatch owns a turn it measured: drop any derived
        // value for the same turn so each turn shows one pill.
        merged.merge(liveTurnDurations) { _, live in live }
        if merged != turnDurations { turnDurations = merged }
    }

    /// Convert the streaming message (id=0) into a permanent message and reset streaming state.
    private func finalizeStreamingMessage() {
        ScarfMon.measure(.chatStream, "finalizeStreamingMessage") {
            _finalizeStreamingMessageImpl()
        }
    }

    private func _finalizeStreamingMessageImpl() {
        guard let idx = messages.firstIndex(where: { $0.id == Self.streamingId }) else { return }

        // Only finalize if there's actual content
        let hasContent = !streamingAssistantText.isEmpty
            || !streamingThinkingText.isEmpty
            || !streamingToolCalls.isEmpty

        // ScarfMon — surface turns that finalize with NO visible
        // assistant text. Common Nous-model failure mode: model
        // emits a few thought-stream bytes then falls silent;
        // Hermes finalizes with empty content; the user sees a
        // stuck "(°□°) deliberating..." placeholder bubble. The
        // event fires for both the all-empty case (which gets
        // removed below) and the thoughts-only case (which is
        // kept as a permanent message with empty body) — both
        // are user-visible failures worth tracking.
        if streamingAssistantText.isEmpty && streamingToolCalls.isEmpty {
            ScarfMon.event(
                .chatStream,
                "emptyAssistantTurn",
                count: 1,
                bytes: streamingThinkingText.utf8.count
            )
        }

        if hasContent {
            let id = nextLocalId
            nextLocalId -= 1
            // Wrap the streaming-id rewrite in a no-animation
            // transaction. Without this SwiftUI sees an identity
            // change for the streaming ForEach element (id 0 → new
            // permanent id) and runs an animated diff against
            // adjacent elements, which costs ~5–8 RichMessageBubble
            // body re-evaluations per turn-end (visible in the
            // ScarfMon ring as a 1–2 ms burst right after every
            // `finalizeStreamingMessage` interval). The new message
            // is content-equal to the streaming one — there is no
            // animation worth running.
            // Preserve the streaming message's original timestamp.
            // Re-stamping with `Date()` here used to let a polling tick
            // that landed mid-finalize push the assistant's chronology
            // ahead of its actual position — the prompt-jump bug.
            let preservedTimestamp = messages[idx].timestamp ?? Date()
            withTransaction(Transaction(animation: nil)) {
                messages[idx] = HermesMessage(
                    id: id,
                    sessionId: sessionId ?? "",
                    role: "assistant",
                    content: streamingAssistantText,
                    toolCallId: nil,
                    toolCalls: streamingToolCalls,
                    toolName: nil,
                    timestamp: preservedTimestamp,
                    tokenCount: nil,
                    finishReason: streamingToolCalls.isEmpty ? "stop" : nil,
                    reasoning: streamingThinkingText.isEmpty ? nil : streamingThinkingText
                )
            }
            // Remember the turn's latest segment; the duration itself is
            // recorded once, when the whole turn ends (`closeTurnStopwatch`).
            if currentTurnStart != nil {
                turnLastAssistantId = id
            }
            if let replyId = streamingReplyId, !streamingAssistantText.isEmpty {
                finalizedReplyMessageIds[replyId] = id
            }
        } else {
            // Remove empty streaming placeholder. Same no-animation
            // transaction pattern — empty-finalize used to ripple the
            // ForEach diff to every following bubble.
            withTransaction(Transaction(animation: nil)) {
                _ = messages.remove(at: idx)
            }
        }

        // Reset streaming state for next chunk
        streamingAssistantText = ""
        streamingThinkingText = ""
        streamingToolCalls = []
        streamingReplyId = nil
        cancelStreamingFlush()
    }

    // MARK: - Disconnect Recovery

    /// Finalize streaming state on disconnect, before reconnection attempts begin.
    /// Saves partial content as a permanent message without adding a system message.
    public func finalizeOnDisconnect() {
        finalizeStreamingMessage()
        closeTurnStopwatch()
        // Same turn-end cleanup as `handleConnectionLost`: the reconnect
        // is a fresh process, whose updates never close these calls.
        openToolCallIds.removeAll()
        turnCancelRequested = false
        turnStoppedByUser = false
        isAgentWorking = false
        setLiveActivityStatus(nil)
        clearPendingPermissions()
        buildMessageGroups()
    }

    /// Reconcile in-memory messages with DB state after a successful reconnection.
    /// Merges DB-persisted messages with any local-only messages (e.g., user messages
    /// that the ACP process may not have persisted before crashing).
    ///
    /// `dropLocalEchoes`: local echo ids to drop with the rebuild (a rewind
    /// follow, ``followRewindFromDB(wireText:)``), applied only once the
    /// fetch succeeded. Returns whether the transcript was rebuilt; a failed
    /// or timed-out fetch leaves it untouched rather than blank.
    @discardableResult
    public func reconcileWithDB(sessionId: String, dropLocalEchoes: Set<Int> = []) async -> Bool {
        // Every caller attaches `sessionId` just before calling; a
        // transcript that has moved on (or moves on during the awaits
        // below) must never receive another session's rows.
        guard self.sessionId == sessionId else { return false }
        if let close = pendingDataServiceClose { await close.value }
        let opened = await dataService.open()
        guard opened else { return false }

        // Reconnects don't generate hundreds of unseen messages, so a
        // 200-row tail is plenty for the merge — and it keeps us from
        // re-materializing 1000+ message sessions on every reconnect.
        let ownIds = transcriptSessionIds
        let ownIdSet = Set(ownIds)
        let fetched = await dataService.fetchMessagesOutcome(sessionIds: ownIds, limit: HistoryPageSize.reconcile)
        guard !fetched.didTimeOut else {
            // A transport failure reads as zero rows; installing that would
            // blank the transcript.
            await dataService.close()
            return false
        }
        var dbMessages = fetched.messages

        // If we have an origin session (CLI session continued via ACP),
        // include those messages too
        if let origin = originSessionId, !ownIdSet.contains(origin) {
            let originMessages = await dataService.fetchMessages(sessionId: origin, limit: HistoryPageSize.reconcile)
            if !originMessages.isEmpty {
                dbMessages = originMessages + dbMessages
                dbMessages.sort(by: HermesMessage.chronologicalOrder)
            }
        }

        let session = await dataService.fetchSession(id: sessionId)
        await dataService.close()
        guard self.sessionId == sessionId else { return false }
        if !dropLocalEchoes.isEmpty {
            messages.removeAll { $0.id < 0 && dropLocalEchoes.contains($0.id) }
            let kept = (pendingLocalUserMessages[sessionId] ?? []).filter { !dropLocalEchoes.contains($0.message.id) }
            pendingLocalUserMessages[sessionId] = kept.isEmpty ? nil : kept
        }

        // The tail window only reaches back `reconcile` rows. Rows of this
        // session OLDER than the window that are already on screen (paged
        // in through "Load earlier") stay: dropping them would leave the
        // pagination cursor pointing below a gap nothing ever re-fetches.
        let sessionRowIds = dbMessages.filter { ownIdSet.contains($0.sessionId) }.map(\.id)
        let windowFloor = sessionRowIds.min()
        // A kept row is dropped when the window holds a copy of the same
        // message: an in-place compaction that ran while this chat was open
        // re-inserts the turns it keeps as fresh rows (and, from Hermes
        // v0.21.5, flags the originals out of display history), so the
        // on-screen original and the window's copy are one message.
        let windowGenerations = Set(dbMessages.map(CompactionGenerationKey.init))
        let olderLoaded: [HermesMessage] = windowFloor.map { floor in
            messages.filter {
                $0.id > 0 && ownIdSet.contains($0.sessionId) && $0.id < floor
                    && !windowGenerations.contains(CompactionGenerationKey($0))
            }
        } ?? []

        // Find local-only user messages not yet in DB (negative ids are
        // local, positive ids are DB rows). Each local bubble is matched
        // through its cached echo record; a bubble with none (echoed before
        // the session had an id) gets one from its position — the highest
        // DB id above it — and its own text.
        let cached = pendingLocalUserMessages[sessionId] ?? []
        var echoes: [PendingEcho] = []
        var highestRowId = 0
        for msg in messages {
            if msg.id > 0 {
                highestRowId = max(highestRowId, msg.id)
            } else if msg.id < 0, msg.isUser {
                echoes.append(cached.first { $0.message.id == msg.id } ?? PendingEcho(
                    message: msg,
                    watermark: highestRowId,
                    matchKeys: Self.persistedUserRowKeys(
                        wireText: msg.content, imageCount: 0, dispatchedSlashNames: []
                    )
                ))
            }
        }
        let settled = Self.settledEchoIds(echoes, persisted: dbMessages)
        let localOnlyMessages = echoes.map(\.message).filter { !settled.contains($0.id) }
        let stillPending = cached.filter { !settled.contains($0.message.id) }
        pendingLocalUserMessages[sessionId] = stillPending.isEmpty ? nil : stillPending

        // Build reconciled list: DB messages + unmatched local user messages
        var reconciled = olderLoaded + dbMessages
        if !olderLoaded.isEmpty {
            reconciled.sort(by: HermesMessage.chronologicalOrder)
        }
        for localMsg in localOnlyMessages {
            if let ts = localMsg.timestamp,
               let insertIdx = reconciled.firstIndex(where: { ($0.timestamp ?? .distantPast) > ts }) {
                reconciled.insert(localMsg, at: insertIdx)
            } else {
                reconciled.append(localMsg)
            }
        }

        messages = reconciled
        currentSession = session
        let minId = reconciled.map(\.id).min() ?? 0
        nextLocalId = min(minId - 1, -1)
        // Pagination state follows the rows just installed — left alone,
        // a cursor from the smaller session-open window made "Load
        // earlier" re-fetch rows this window already holds (duplicates).
        // Same rules as `loadSessionHistory` / `loadEarlier`: the cursor
        // is this session's oldest loaded row; more history exists when
        // kept paged-in rows said so, or when the window came back full.
        if olderLoaded.isEmpty {
            oldestLoadedMessageID = windowFloor
            hasMoreHistory = sessionRowIds.count >= HistoryPageSize.reconcile
        } else {
            oldestLoadedMessageID = olderLoaded.map(\.id).min()
            // `hasMoreHistory` already describes what lies below the
            // kept rows — the last `loadEarlier` set it.
        }
        // Recall mode applies to rows below the cutoff; with none of
        // those loaded any more it has nothing to mark, and the next
        // "Load earlier" re-establishes it at the right boundary.
        if let cutoff = earlierHistoryCutoffId,
           !reconciled.contains(where: { $0.id > 0 && $0.id < cutoff }) {
            earlierHistoryCutoffId = nil
        }
        buildMessageGroups()
        return true
    }

    // MARK: - Load History from DB (for resumed sessions)

    /// Load message history from the DB, optionally combining an origin session
    /// (e.g., CLI session) with the current ACP session.
    ///
    /// `lineage` (root first, `sessionId` among them) loads a rotated
    /// compression chain as one transcript; empty loads `sessionId` alone.
    public func loadSessionHistory(sessionId: String, acpSessionId: String? = nil, lineage: [String] = []) async {
        await ScarfMon.measureAsync(.sessionLoad, "mac.hydrateMessages") {
        self.sessionId = sessionId
        lineageSessionIds = lineage.contains(sessionId) ? lineage : []
        let originIds = transcriptSessionIds
        // Capture the session-id we're loading FOR so we can verify
        // it's still the active one before assigning to `messages`.
        // Without this guard, switching to a small chat while a
        // larger one is mid-fetch can result in last-write-wins:
        // the slow fetch finishes after the small chat's, drops
        // the user back into the big chat's transcript, and the
        // user has to reselect the small one. Observed in remote
        // perf captures (parallel fetchMessages calls, one timing
        // out at 30s for a 157-message session, the other 2-message
        // chat completing in 425ms; the 30s one's assignment
        // overwrote the small chat).
        let loadingForSession = sessionId
        // Force a fresh snapshot pull on remote contexts. An earlier open()
        // would have cached a stale copy — on resume we need whatever
        // Hermes has actually persisted since then, or the resumed session
        // will show only history up to the moment the snapshot was taken.
        // `forceFresh: true` refuses the stale-snapshot fallback the data
        // service grew in M11 — falling back here would silently hide
        // messages the agent streamed during the user's offline window.
        if let close = pendingDataServiceClose { await close.value }
        let opened = await dataService.refresh(forceFresh: true)
        guard opened else { return }
        // Race-check #1: session id may have changed during refresh.
        guard self.sessionId == loadingForSession else {
            ScarfMon.event(.sessionLoad, "mac.hydrateMessages.dropped", count: 1)
            return
        }

        // v2.8 two-phase loader. Phase 1 — skeleton: user + assistant
        // rows only, no tool_calls JSON, no reasoning, no
        // reasoning_content. Wire payload bounded by conversational
        // text alone so chats with multi-page tool result blobs (the
        // 30s-timeout case) come up in seconds. Phase 2 (kicked off
        // below in a Task.detached) fills tool calls + tool results in
        // the background — the chat is usable while it runs.
        let pageSize = HistoryPageSize.initial
        let originOutcome = await dataService.fetchSkeletonMessages(sessionIds: originIds, limit: pageSize)
        var allMessages = originOutcome.messages
        var transportFailure: String? = originOutcome.transportError
        // Race-check #2: session id may have changed during the
        // long fetch (the most common race — a 30s timeout on a
        // big session lets the user switch to a small one and back).
        guard self.sessionId == loadingForSession else {
            ScarfMon.event(.sessionLoad, "mac.hydrateMessages.dropped", count: 1)
            return
        }
        // The DB has more on-disk history when the initial fetch
        // saturated the limit. The "Load earlier" affordance reads
        // this flag.
        var moreHistory = allMessages.count >= pageSize
        let session = await dataService.fetchSession(id: sessionId)

        // If the ACP session is different from the origin, load its messages too
        // and combine them chronologically
        if let acpId = acpSessionId, acpId != sessionId {
            originSessionId = sessionId
            self.sessionId = acpId
            let acpOutcome = await dataService.fetchSkeletonMessages(sessionId: acpId, limit: pageSize)
            // Race-check #3: same guard, after the second fetch.
            guard self.sessionId == acpId else {
                ScarfMon.event(.sessionLoad, "mac.hydrateMessages.dropped", count: 1)
                return
            }
            if let acpErr = acpOutcome.transportError, transportFailure == nil {
                transportFailure = acpErr
            }
            if !acpOutcome.messages.isEmpty {
                allMessages.append(contentsOf: acpOutcome.messages)
                allMessages.sort(by: HermesMessage.chronologicalOrder)
                moreHistory = moreHistory || acpOutcome.messages.count >= pageSize
            }
        }

        // Issue #63 — re-inject any locally-created user messages
        // we still have on file for this session that haven't yet
        // shown up in state.db. Covers two paths:
        //   1. The user just sent a prompt then resumed a different
        //      session before Hermes persisted the row. `reset()` had
        //      cleared `messages` but the per-session pending cache
        //      survived; restore the row here so the bubble doesn't
        //      come back blank.
        //   2. The DB-resume path on first load — a previously-pending
        //      message Hermes is still mid-write may not appear in
        //      this fetch. We merge it in, and drop it from the cache
        //      as soon as its DB row shows up (`settledEchoIds` —
        //      matched on the wire text, not the typed text). An echo
        //      Hermes stores no row for (`/help`, `/model`, …) is
        //      dropped here too: its reply was never persisted either,
        //      so re-injecting it would leave an orphan bubble.
        // Echoes are cached under the session the chat is attached to —
        // the ACP id when it differs from the origin being merged in.
        let pendingKey = self.sessionId ?? sessionId
        let pendingForSession = pendingLocalUserMessages[pendingKey] ?? []
        if pendingForSession.isEmpty {
            messages = allMessages
        } else {
            let settled = Self.settledEchoIds(pendingForSession, persisted: allMessages)
            var merged = allMessages
            var stillPending: [PendingEcho] = []
            for echo in pendingForSession where !settled.contains(echo.message.id) {
                let local = echo.message
                if !merged.contains(where: { $0.id == local.id }) {
                    merged.append(local)
                }
                stillPending.append(echo)
            }
            merged.sort(by: HermesMessage.chronologicalOrder)
            messages = merged
            if stillPending.isEmpty {
                pendingLocalUserMessages.removeValue(forKey: pendingKey)
            } else {
                pendingLocalUserMessages[pendingKey] = stillPending
            }
        }
        currentSession = session
        let minId = messages.map(\.id).min() ?? 0
        nextLocalId = min(minId - 1, -1)
        // Track the oldest loaded id from THIS session (not the merged
        // origin) so `loadEarlier()` pages back through the live ACP
        // session's history. Cross-session backfill (paging into the
        // CLI origin) isn't supported in v1 — the merged 2× pageSize
        // is enough headroom for the dashboard-resume case.
        let currentSessionIds = Set(transcriptSessionIds)
        oldestLoadedMessageID = allMessages
            .filter { currentSessionIds.contains($0.sessionId) }
            .map(\.id)
            .min()
        hasMoreHistory = moreHistory
        ScarfMon.event(.sessionLoad, "mac.hydrateMessages.rows", count: messages.count)
        buildMessageGroups()
        // Session activation: `.defaultScrollAnchor(.bottom)` only fires
        // on initial ScrollView mount. When the user activates a
        // different session while the chat surface stays on screen,
        // the existing ScrollView keeps its prior offset and the new
        // transcript appears wherever the last one happened to scroll
        // to. Bump the trigger so the bottom sentinel re-anchors —
        // mirrors the `addUserMessage` / `handlePromptComplete` bumps.
        requestScrollToBottom()

        // Partial-result detection — if a fetch tripped a transport
        // failure (SSH timeout / ControlMaster drop) the user is now
        // looking at zero or near-zero messages with no idea why. The
        // pre-v2.8 behavior was a silent empty transcript. Surface a
        // banner via the existing acpError triplet so the user sees
        // "couldn't load full history — connection slow." We assume
        // more history exists (so the "Load earlier" affordance is
        // honest about the gap) — caller can retry by reopening the
        // session.
        if let reason = transportFailure {
            // The user is looking at a partial (often empty) transcript
            // because the fetch tripped a transport failure. One event per
            // load attempt; the reason string itself never leaves this scope.
            ScarfAnalytics.record("session_resume_fallback", ["kind": "history_fallback"])
            acpError = "Couldn't load full chat history — the connection to \(dataService.context.displayName) timed out."
            acpErrorHint = "Reopen the session to retry, or check the SSH link if this keeps happening."
            acpErrorDetails = reason
            acpErrorOAuthProvider = nil
            hasMoreHistory = true
        } else if messages.isEmpty {
            // No transport failure, but the resume still produced nothing to
            // read — the session's rows aren't in `state.db` (a session
            // garbage-collected server-side, or one that never persisted).
            // Distinct from `history_fallback`: nothing failed, the history
            // simply isn't there.
            ScarfAnalytics.record("session_resume_fallback", ["kind": "sparse_transcript"])
            startToolHydration(loadingForSession: self.sessionId ?? sessionId)
        } else {
            // v2.8 — kick off background hydration of tool_calls JSON
            // and tool result rows for the just-loaded skeleton.
            // Non-blocking on the main load path (chat is usable).
            startToolHydration(loadingForSession: self.sessionId ?? sessionId)
        }
        } // end measureAsync(.sessionLoad, "mac.hydrateMessages")
    }

    /// Phase 2 of the two-phase chat loader. Pulls `tool_calls` JSON
    /// for the loaded assistant rows, then fetches `role='tool'` rows
    /// in the loaded id range and splices both into `messages` /
    /// `messageGroups` without disturbing what the user is already
    /// reading. Cancellable — restarting (a session switch, a
    /// `reset()`) drops any in-flight pass.
    ///
    /// Tool calls go in first because they live ON the existing
    /// assistant message and surface the most-visible UI affordance
    /// (the tool card chips). Tool result content rows go in second
    /// because they're the heaviest payload and the UI degrades
    /// gracefully without them (the cards still show "running" /
    /// "complete" state; only the result body is missing).
    private func startToolHydration(loadingForSession: String) {
        hydrationTask?.cancel()
        let sessionForLoad = loadingForSession
        let dataService = self.dataService
        hydrationTask = Task { @MainActor [weak self] in
            guard let self else { return }
            self.isHydratingTools = true
            defer { self.isHydratingTools = false }

            // Snapshot the assistant ids + id range from the messages
            // we just loaded. Doing this on MainActor keeps us in step
            // with the observable view of `messages`; the actual
            // SQL calls happen in `await` slots that release the actor.
            let assistantIds = self.messages
                .filter { $0.isAssistant && $0.id > 0 }
                .map(\.id)
            guard let minId = self.messages.map(\.id).min(),
                  let maxId = self.messages.map(\.id).max(),
                  !assistantIds.isEmpty || minId < maxId else {
                return
            }

            // Phase 2a — tool_calls JSON. Splice parsed values into
            // each assistant message that has them.
            let toolCallMap = await dataService.hydrateAssistantToolCalls(messageIds: assistantIds)
            if Task.isCancelled || self.sessionId != sessionForLoad {
                ScarfMon.event(.sessionLoad, "mac.hydrateTools.dropped", count: 1)
                return
            }
            if !toolCallMap.isEmpty {
                self.messages = self.messages.map { msg in
                    guard msg.isAssistant, let calls = toolCallMap[msg.id] else { return msg }
                    return msg.withToolCalls(calls)
                }
                self.buildMessageGroups()
            }

            // Phase 2b — tool result rows. Default OFF (v2.8). A
            // single tool result blob (file dump, stack trace) can run
            // hundreds of KB; bulk-fetching all of them during chat
            // resume on a slow remote was the cause of the 30s timeout
            // observed in 2026-05-05 dogfooding. Users can opt in via
            // Settings → Display → "Load tool results in past chats"
            // when bandwidth is plentiful. Tool call CARDS still
            // render either way (`tool_calls` JSON loads in Phase 2a);
            // only the inspector pane's "Output" section is empty
            // until the user opens a card, at which point a per-call
            // lazy fetch fills it in.
            let loadResults = UserDefaults.standard.bool(
                forKey: Self.loadHistoricalToolResultsKey
            )
            guard loadResults else {
                ScarfMon.event(.sessionLoad, "mac.hydrateTools.skippedToolResults", count: 1)
                return
            }
            let toolResults = await dataService.fetchToolResultsInRange(
                sessionIds: self.transcriptSessionIds,
                minId: minId,
                maxId: maxId
            )
            if Task.isCancelled || self.sessionId != sessionForLoad {
                ScarfMon.event(.sessionLoad, "mac.hydrateTools.dropped", count: 1)
                return
            }
            if !toolResults.isEmpty {
                var merged = self.messages
                let existingIds = Set(merged.map(\.id))
                for tr in toolResults where !existingIds.contains(tr.id) {
                    merged.append(tr)
                }
                merged.sort { lhs, rhs in
                    let lt = lhs.timestamp ?? .distantPast
                    let rt = rhs.timestamp ?? .distantPast
                    if lt != rt { return lt < rt }
                    return lhs.id < rhs.id
                }
                self.messages = merged
                self.buildMessageGroups()
            }
            ScarfMon.event(.sessionLoad, "mac.hydrateTools.complete", count: 1)
        }
    }

    /// Lazy-load the rich `reasoning_content` (v0.11) for a settled
    /// message on demand. The bulk/skeleton fetch excludes it (issue #74)
    /// and carries only the lighter `reasoning` channel, so the chat bubble
    /// upgrades to the full chain-of-thought when the user opens the
    /// REASONING disclosure. Returns nil on pre-v0.11 hosts or when the
    /// message has no reasoning_content. (t-aud21)
    @MainActor
    public func reasoningContent(for messageId: Int) async -> String? {
        await dataService.fetchReasoningContent(for: messageId)
    }

    /// Lazy-load the content of a single tool result by call id and
    /// splice it into `messages` / `messageGroups` as a synthetic
    /// `role='tool'` row. Used by `ChatInspectorPane` when the user
    /// opens a tool call card whose result hasn't been hydrated yet
    /// (auto-hydrate is opt-in via `loadHistoricalToolResultsKey`).
    /// No-op when the result is already present in the transcript or
    /// the session id has changed underneath us.
    @MainActor
    public func loadToolResultIfMissing(callId: String) async {
        guard let sessionForLoad = sessionId else { return }
        // Already in the transcript with its output? Done. A live result
        // with EMPTY content doesn't count: Hermes sends none for a
        // successful `web_extract` (`content=None`, `raw_output=None` —
        // acp_adapter/tools.py:825-834 @ v2026.9.24), and the stored row
        // has the real output (S02-F2).
        if messages.contains(where: { $0.toolCallId == callId && $0.isToolResult && !$0.content.isEmpty }) {
            return
        }
        guard let content = await dataService.fetchToolResult(callId: callId), !content.isEmpty else {
            return
        }
        guard self.sessionId == sessionForLoad else { return }
        messages.removeAll { $0.toolCallId == callId && $0.isToolResult && $0.content.isEmpty }
        // Build a synthetic tool result row. We don't have the original
        // row id (would need a second SELECT) so we use a negative
        // local id that won't collide with persisted rows. The bubble
        // and inspector both key on `toolCallId`, not `id`, for tool
        // results — so this is enough to render correctly.
        let placeholderId = nextLocalId
        nextLocalId -= 1
        let synthetic = HermesMessage(
            id: placeholderId,
            sessionId: sessionForLoad,
            role: "tool",
            content: content,
            toolCallId: callId,
            toolCalls: [],
            toolName: nil,
            timestamp: Date(),
            tokenCount: nil,
            finishReason: nil,
            reasoning: nil,
            reasoningContent: nil
        )
        messages.append(synthetic)
        // Re-sort so the tool result lands next to its assistant
        // parent. ID-based ordering preserves the chronological order
        // of all the persisted rows; the synthetic placeholder uses a
        // negative id so it slots in last — fine for inspector display
        // since the inspector keys on toolCallId.
        messages.sort(by: HermesMessage.chronologicalOrder)
        buildMessageGroups()
        ScarfMon.event(.sessionLoad, "mac.lazyToolResult.fetched", count: 1)
    }

    // MARK: - Load Earlier (pagination)

    /// Page back through the current session's DB-persisted history
    /// before `oldestLoadedMessageID` and prepend the page to
    /// `messages`. Cheap on the SQLite side (`id` is the primary
    /// key); the cost is the data-service `open()` round-trip on
    /// remote contexts. `pageSize` defaults to the same 200-row
    /// budget as the initial load.
    public func loadEarlier(pageSize: Int = HistoryPageSize.initial) async {
        guard !isLoadingEarlier, hasMoreHistory else { return }
        guard let sessionId, let oldest = oldestLoadedMessageID else { return }
        isLoadingEarlier = true
        defer { isLoadingEarlier = false }

        let opened = await dataService.open()
        guard opened else { return }

        // Paged-in history renders in recall mode (prompts + text
        // replies + one activity marker per turn — Alan, 2026-09-03),
        // so a page that contains NOTHING renderable (pure junk rows)
        // must not strand the user with a cleared spinner and no
        // visible change. Keep fetching — bounded — until a page
        // yields renderable content or the table is exhausted; either
        // way `isLoadingEarlier` clears (defer) and the state machine
        // settles. Never an infinite spinner by construction.
        var cursor = oldest
        var accumulated: [HermesMessage] = []
        for _ in 0..<Self.maxEarlierPageFetches {
            let page = await dataService.fetchMessages(
                sessionIds: transcriptSessionIds.isEmpty ? [sessionId] : transcriptSessionIds,
                limit: pageSize,
                before: cursor
            )
            guard !page.isEmpty else {
                hasMoreHistory = false
                break
            }
            accumulated = page + accumulated
            cursor = page.first?.id ?? cursor
            // Fewer rows than the page size → bottom of the table.
            if page.count < pageSize { hasMoreHistory = false }
            if Self.pageHasRenderableContent(page) || !hasMoreHistory { break }
        }
        guard !accumulated.isEmpty else { return }

        // First successful page marks the recall-mode boundary: every
        // row older than what the session open loaded renders text-only.
        if earlierHistoryCutoffId == nil {
            earlierHistoryCutoffId = oldest
        }
        messages.insert(contentsOf: accumulated, at: 0)
        oldestLoadedMessageID = accumulated.first?.id
        buildMessageGroups()
    }

    /// Bound on back-to-back page fetches inside one `loadEarlier`
    /// call when pages keep coming back with nothing renderable.
    static let maxEarlierPageFetches = 5

    /// Whether a fetched history page contains anything the recall-mode
    /// renderer can show: a user prompt, visible assistant text, tool
    /// calls or reasoning (drawn as the activity marker), or the
    /// Hermes "(empty)" sentinel (drawn as the muted empty-response row).
    nonisolated static func pageHasRenderableContent(_ page: [HermesMessage]) -> Bool {
        page.contains { msg in
            msg.isUser
                || msg.hasVisibleText
                || !msg.toolCalls.isEmpty
                || msg.hasVisibleReasoning
                || msg.isEmptyResponseSentinel
        }
    }

    // MARK: - DB Polling (terminal mode fallback)

    public func markAgentWorking() {
        isAgentWorking = true
        userSendPending = true
        startActivePolling()
    }

    /// Unwind `markAgentWorking()` for a send that never reached Hermes —
    /// e.g. the Bot Chat CLI transport's delivery subprocess failed before
    /// the agent saw the prompt. Without this the poll loop spins forever
    /// waiting for a user row that will never appear in `state.db`
    /// (`userSendPending` only clears when the DB echoes the message), and
    /// the composer stays in its "agent is working" state.
    public func cancelPendingSend() {
        userSendPending = false
        currentTurnStart = nil
        turnLastAssistantId = nil
        isAgentWorking = false
        stopActivePolling()
        workingEpoch &+= 1
    }

    /// Bumped by `cancelPendingSend`. A poll tick that was already awaiting
    /// the database when the send was unwound must not set "working" again
    /// from the snapshot it started with (t-14157321): the timer is gone,
    /// so nothing would ever clear it.
    @ObservationIgnored
    private var workingEpoch = 0

    /// Poll ticks begun, so a test can interleave an unwind with a tick
    /// that is already awaiting the database.
    @ObservationIgnored
    var pollTicksStarted = 0

    public func scheduleRefresh() {
        debounceTask?.cancel()
        debounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(100))
            guard !Task.isCancelled else { return }
            await self?.refreshMessages()
        }
    }

    public func refreshMessages() async {
        let epoch = workingEpoch
        pollTicksStarted &+= 1
        // Polling tick (terminal mode): pull a fresh snapshot so remote
        // reflects Hermes writes since the last tick. On local this is a
        // cheap reopen of the live DB.
        let opened = await dataService.refresh()
        guard opened else { return }

        if sessionId == nil {
            if let resetTime = resetTimestamp {
                if let candidate = await dataService.fetchMostRecentlyStartedSessionId(after: resetTime) {
                    sessionId = candidate
                }
            }
            if sessionId == nil {
                sessionId = await dataService.fetchMostRecentlyActiveSessionId()
            }
        }

        guard let sessionId else { return }

        let ownIds = transcriptSessionIds.isEmpty ? [sessionId] : transcriptSessionIds
        let fingerprint = await dataService.fetchMessageFingerprint(sessionIds: ownIds)

        if fingerprint != lastKnownFingerprint {
            let fetched = await dataService.fetchMessages(sessionIds: ownIds, limit: HistoryPageSize.polling)
            let session = await dataService.fetchSession(id: sessionId)
            lastKnownFingerprint = fingerprint

            messages = Self.mergedAfterPoll(fetched: fetched, currentLocal: messages)
            currentSession = session
            buildMessageGroups()

            // The send was unwound while this tick awaited the database:
            // show the rows, but leave the working state alone.
            guard epoch == workingEpoch else { return }

            let derivedWorking = deriveAgentWorking(from: fetched)
            if userSendPending {
                if fetched.last?.isUser == true {
                    userSendPending = false
                }
                isAgentWorking = true
            } else {
                let wasWorking = isAgentWorking
                // A turn found running in the DB (attaching to a session
                // mid-turn) started at its prompt, not when we looked:
                // seed the elapsed clock from the latest user row so it
                // doesn't restart at 0:00 on attach — or on every
                // working → idle → working flicker between ticks, since
                // the same row seeds the same instant. Set BEFORE the
                // flag so its `didSet` keeps this value instead of
                // stamping `Date()`. No user row (a cron- or gateway-born
                // turn), or one too old to be this turn's prompt (P9 —
                // `workingSinceSeed`), falls back to `Date()`. Only on the edge
                // into working: a clock already running is never moved.
                if derivedWorking, !wasWorking,
                   let started = Self.workingSinceSeed(fetched: fetched, now: Date()) {
                    workingSince = started
                }
                isAgentWorking = derivedWorking
                if wasWorking && !derivedWorking {
                    stopActivePolling()
                }
            }
        }
    }

    /// Merge a polling-tick DB snapshot with the current in-memory
    /// state, preserving local-only rows (streaming chunk, optimistic
    /// user msg, optimistic tool-result placeholder) whose semantic
    /// twin hasn't yet appeared in `fetched`.
    ///
    /// Without this guard the bare `messages = fetched` swap at line
    /// ~1724 would briefly drop the streaming bubble or a tool result
    /// placeholder that Hermes hasn't committed to `state.db` yet —
    /// visible as the prompt-jump symptom (issue tracked alongside
    /// the v2.7-era ordering rework).
    nonisolated static func mergedAfterPoll(
        fetched: [HermesMessage],
        currentLocal: [HermesMessage]
    ) -> [HermesMessage] {
        // Local user bubbles settle through the same matcher as the reopen
        // and reconnect paths, each bounded by the highest DB row above it
        // — so a re-sent text is not dropped because an OLDER row has it.
        var echoes: [PendingEcho] = []
        var highestRowId = 0
        for msg in currentLocal {
            if msg.id > 0 {
                highestRowId = max(highestRowId, msg.id)
            } else if msg.id < 0, msg.isUser {
                echoes.append(PendingEcho(
                    message: msg,
                    watermark: highestRowId,
                    matchKeys: persistedUserRowKeys(wireText: msg.content, imageCount: 0, dispatchedSlashNames: [])
                ))
            }
        }
        let settledEchoes = settledEchoIds(echoes, persisted: fetched)
        let dbToolCallIds = Set(fetched.compactMap { $0.role == "tool" ? $0.toolCallId : nil })
        var merged = fetched
        for msg in currentLocal {
            // Persisted DB rows always have positive ids; only locals
            // (negative id) and the streaming chunk (id == 0) qualify
            // for survival.
            guard msg.id <= 0 else { continue }
            if msg.id == 0 {
                // Streaming assistant — DB never carries id == 0, so
                // this is always purely local. Keep until finalize
                // flips it to a negative permanent id.
                merged.append(msg)
                continue
            }
            if msg.isUser, !settledEchoes.contains(msg.id) {
                merged.append(msg)
                continue
            }
            if msg.role == "tool", let callId = msg.toolCallId, !dbToolCallIds.contains(callId) {
                merged.append(msg)
                continue
            }
        }
        merged.sort(by: HermesMessage.chronologicalOrder)
        return merged
    }

    private func startActivePolling() {
        stopActivePolling()
        activePollingTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                await self?.refreshMessages()
            }
        }
    }

    private func stopActivePolling() {
        activePollingTimer?.invalidate()
        activePollingTimer = nil
    }

    /// Oldest prompt row `workingSinceSeed` will seed the elapsed clock
    /// from. `deriveAgentWorking` is a shape heuristic — a session whose
    /// last turn died mid-tool days ago still reads "working" — and the
    /// latest user row can belong to a long-finished turn when the running
    /// one was cron- or gateway-born. Past this age the prompt row is far
    /// likelier stale than a turn genuinely that long, so the clock starts
    /// at attach time instead of reading "Working · 71:14:03".
    static let workingSinceSeedMaxAge: TimeInterval = 6 * 60 * 60

    /// The instant a turn found running in the DB started, for the
    /// elapsed clock: the latest user row's timestamp when it is within
    /// ``workingSinceSeedMaxAge`` of `now` (clamped to `now`, so a remote
    /// clock ahead of this Mac can't show a negative time), else `nil` —
    /// the caller then lets `isAgentWorking`'s `didSet` stamp `Date()`.
    nonisolated static func workingSinceSeed(fetched: [HermesMessage], now: Date) -> Date? {
        guard let started = fetched.last(where: \.isUser)?.timestamp,
              now.timeIntervalSince(started) <= workingSinceSeedMaxAge
        else { return nil }
        return min(started, now)
    }

    private func deriveAgentWorking(from fetched: [HermesMessage]) -> Bool {
        guard let last = fetched.last else { return false }
        if last.isUser { return true }
        if last.isToolResult { return true }
        if last.isAssistant {
            if !last.toolCalls.isEmpty {
                let allCallIds = Set(last.toolCalls.map(\.callId))
                let resultCallIds = Set(fetched.compactMap { $0.isToolResult ? $0.toolCallId : nil })
                return !allCallIds.subtracting(resultCallIds).isEmpty
            }
            return last.finishReason == nil
        }
        return false
    }

    // MARK: - Message Grouping

    private func buildMessageGroups() {
        messageGroups = Self.buildGroups(from: messages)
        refreshTurnDurations()
    }

    /// Pure grouping pass over a chronological message array — extracted
    /// static so DB-history shapes (no user echo, no id-0 streaming row)
    /// can be exercised directly in tests.
    nonisolated static func buildGroups(from messages: [HermesMessage]) -> [MessageGroup] {
        var groups: [MessageGroup] = []
        var currentUser: HermesMessage?
        var currentAssistant: [HermesMessage] = []
        var currentToolResults: [String: HermesMessage] = [:]
        var groupIndex = 0

        func flushGroup() {
            if currentUser != nil || !currentAssistant.isEmpty {
                // Use stable sequential IDs so SwiftUI doesn't re-create views
                // when streaming messages finalize (id changes from 0 to -N)
                groups.append(MessageGroup(
                    id: groupIndex,
                    userMessage: currentUser,
                    assistantMessages: currentAssistant,
                    toolResults: currentToolResults
                ))
                groupIndex += 1
            }
            currentUser = nil
            currentAssistant = []
            currentToolResults = [:]
        }

        for message in messages {
            if message.isUser {
                flushGroup()
                currentUser = message
            } else if message.isToolResult {
                if let callId = message.toolCallId {
                    currentToolResults[callId] = message
                }
                currentAssistant.append(message)
            } else {
                // A user-less run of assistants used to split at EVERY
                // assistant boundary, which shattered a DB-loaded tool
                // loop into one single-call group per row — each
                // rendering its own "1 tools" ActivityBubble with no
                // cross-message ×N collapse (ShabuBox SEO session,
                // 2026-09-02). Only a VISIBLE-TEXT assistant starts a
                // new user-less group now; activity-only rows (tool
                // calls, thoughts-only, blank, or the Hermes "(empty)"
                // sentinel) accumulate so `transcriptItems` can
                // aggregate the whole run into one segment.
                if currentUser == nil && !currentAssistant.isEmpty
                    && message.isAssistant && message.hasVisibleText {
                    flushGroup()
                }
                currentAssistant.append(message)
            }
        }
        flushGroup()

        return groups
    }
}

#endif // canImport(SQLite3)

/// The identity Hermes uses to recognise one message across compaction
/// generations (`_display_dedupe_key`, hermes_state_messages.py:866-878 @
/// v2026.9.24), minus `tool_calls`, which transcript skeleton rows do not
/// carry. `HermesDataService.transcriptVisibleClause` applies the full key
/// in SQL; this is the in-memory twin for rows already on screen.
struct CompactionGenerationKey: Hashable {
    let role: String
    let content: String
    let timestamp: Date?
    let toolCallId: String?
    let toolName: String?

    init(_ message: HermesMessage) {
        role = message.role
        content = message.content
        timestamp = message.timestamp
        toolCallId = message.toolCallId
        toolName = message.toolName
    }
}
