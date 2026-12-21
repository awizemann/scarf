import Foundation
#if canImport(os)
import os
#endif

/// A single model from the models.dev catalog shipped with hermes.
public struct HermesModelInfo: Sendable, Identifiable, Hashable {
    public var id: String { providerID + ":" + modelID }

    public let providerID: String
    public let providerName: String
    public let modelID: String
    public let modelName: String
    public let contextWindow: Int?
    public let maxOutput: Int?
    public let costInput: Double?      // USD per 1M input tokens
    public let costOutput: Double?     // USD per 1M output tokens
    public let reasoning: Bool
    public let toolCall: Bool
    public let releaseDate: String?

    /// Display-friendly cost string, or nil if cost is unknown.

    public init(
        providerID: String,
        providerName: String,
        modelID: String,
        modelName: String,
        contextWindow: Int?,
        maxOutput: Int?,
        costInput: Double?,
        costOutput: Double?,
        reasoning: Bool,
        toolCall: Bool,
        releaseDate: String?
    ) {
        self.providerID = providerID
        self.providerName = providerName
        self.modelID = modelID
        self.modelName = modelName
        self.contextWindow = contextWindow
        self.maxOutput = maxOutput
        self.costInput = costInput
        self.costOutput = costOutput
        self.reasoning = reasoning
        self.toolCall = toolCall
        self.releaseDate = releaseDate
    }
    public var costDisplay: String? {
        guard let input = costInput, let output = costOutput else { return nil }
        let currency = FloatingPointFormatStyle<Double>.Currency.currency(code: "USD").precision(.fractionLength(2))
        return "\(input.formatted(currency)) / \(output.formatted(currency))"
    }

    /// Display-friendly context window ("200K", "1M", etc.).
    public var contextDisplay: String? {
        guard let ctx = contextWindow else { return nil }
        if ctx >= 1_000_000 { return "\(ctx / 1_000_000)M" }
        if ctx >= 1_000 { return "\(ctx / 1_000)K" }
        return "\(ctx)"
    }
}

/// Provider summary — one row in the left column of the picker.
public struct HermesProviderInfo: Sendable, Identifiable, Hashable {
    public var id: String { providerID }

    public let providerID: String
    public let providerName: String
    public let envVars: [String]       // e.g. ["ANTHROPIC_API_KEY"]
    public let docURL: String?
    public let modelCount: Int
    /// True when this provider is surfaced only by the Hermes overlay list —
    /// i.e. no entry in `models_dev_cache.json`. The picker renders a
    /// different right-column affordance (subscription CTA or free-form
    /// model entry).
    public let isOverlay: Bool
    /// True for providers whose tool access is subscription-gated rather
    /// than BYO API key. Nous Portal is the only such provider as of
    /// hermes-agent v0.10.0.
    public let subscriptionGated: Bool

    public init(
        providerID: String,
        providerName: String,
        envVars: [String],
        docURL: String?,
        modelCount: Int,
        isOverlay: Bool = false,
        subscriptionGated: Bool = false
    ) {
        self.providerID = providerID
        self.providerName = providerName
        self.envVars = envVars
        self.docURL = docURL
        self.modelCount = modelCount
        self.isOverlay = isOverlay
        self.subscriptionGated = subscriptionGated
    }
}

/// Reads the models.dev catalog that hermes caches at
/// `~/.hermes/models_dev_cache.json`. Offline-capable, fast enough to read per
/// call (~1500 models across ~110 providers).
///
/// We decode a trimmed subset so unknown fields don't break loading. Every
/// field we care about is optional on disk — providers may omit cost, context
/// limits, etc.
public struct ModelCatalogService: Sendable {
    #if canImport(os)
    private let logger = Logger(subsystem: "com.scarf", category: "ModelCatalogService")
    #endif
    public let path: String
    public let transport: any ServerTransport
    /// `$HERMES_HOME/plugins` — the cache's sibling, where
    /// ``HermesLeftCorePlugin`` looks for left-core provider plugins.
    let pluginsDir: String

    public nonisolated init(context: ServerContext = .local) {
        self.path = context.paths.home + "/models_dev_cache.json"
        self.transport = context.makeTransport()
        self.pluginsDir = context.paths.pluginsDir
    }

    /// Escape hatch for tests. The plugins dir is the cache file's sibling.
    public init(path: String) {
        self.path = path
        self.transport = LocalTransport()
        self.pluginsDir = (path as NSString).deletingLastPathComponent + "/plugins"
    }

    /// All providers, sorted with subscription-gated providers first (Nous
    /// Portal), then alphabetical by display name. Merges the models.dev
    /// cache with `Self.overlayOnlyProviders` so Hermes-injected providers
    /// (Nous Portal, OpenAI Codex, …) appear in the picker even when
    /// they're absent from `models_dev_cache.json`.
    ///
    /// On hosts with ``HermesCapabilities/hasRoutableProviderTable`` the
    /// roster is limited to providers Hermes can route
    /// (``HermesRoutableProviders``): most models.dev providers (`mistral`,
    /// `groq`, `cerebras`, …) fail at `auth.resolve_provider` with "Unknown
    /// provider", so offering them only produces a config that can't chat
    /// (S06-F1). The set is banded by Hermes version back to v0.6; hosts older
    /// than that and undetected hosts get the full list, as before.
    ///
    /// Rows of a provider that left core (``HermesLeftCorePlugin``: GitHub
    /// Copilot's `github-copilot` / `copilot-acp`, Google's `google`) are
    /// offered on a host where it left only when its plugin is installed
    /// under this home — one transport stat per such plugin, made only on
    /// those hosts.
    public func loadProviders(capabilities: HermesCapabilities = .empty) -> [HermesProviderInfo] {
        let catalog = loadCatalog() ?? [:]
        let installed = HermesLeftCorePlugin.installed(
            pluginsDir: pluginsDir, transport: transport, capabilities: capabilities)
        var byID: [String: HermesProviderInfo] = [:]
        for (id, p) in catalog {
            if HermesRoutableProviders.isRoutable(
                id, capabilities: capabilities, pluginsInstalled: installed) == false { continue }
            let resolvedName = Self.providerDisplayNameOverrides[id] ?? p.name ?? id
            byID[id] = HermesProviderInfo(
                providerID: id,
                providerName: resolvedName,
                envVars: p.env ?? [],
                docURL: p.doc,
                modelCount: p.models?.count ?? 0,
                isOverlay: false,
                subscriptionGated: false
            )
        }
        var overlays = Self.overlayOnlyProviders
        // Removed-provider overlays (`opencode-free`) only rejoin the
        // roster below their removal floor — see `legacyOverlayOnlyProviders`.
        if capabilities.hasOpenCodeFreeProvider {
            overlays.merge(Self.legacyOverlayOnlyProviders) { current, _ in current }
        }
        for (id, overlay) in overlays where byID[id] == nil
            && HermesRoutableProviders.isRoutable(
                id, capabilities: capabilities, pluginsInstalled: installed) != false {
            let resolvedName = Self.providerDisplayNameOverrides[id] ?? overlay.displayName
            byID[id] = HermesProviderInfo(
                providerID: id,
                providerName: resolvedName,
                envVars: [],
                docURL: overlay.docURL,
                modelCount: 0,
                isOverlay: true,
                subscriptionGated: overlay.subscriptionGated
            )
        }
        return byID.values.sorted { lhs, rhs in
            // Subscription-gated first (Nous Portal).
            if lhs.subscriptionGated != rhs.subscriptionGated {
                return lhs.subscriptionGated
            }
            // Demoted last (Vercel AI Gateway, per Hermes v0.13). The
            // axis is unconditional — we don't gate on the Hermes
            // version because "Vercel mid-alphabet on v0.12, bottom on
            // v0.13" would be more confusing than the consistent
            // "Vercel last" treatment for everyone.
            let lDemoted = Self.demotedProviders.contains(lhs.providerID)
            let rDemoted = Self.demotedProviders.contains(rhs.providerID)
            if lDemoted != rDemoted {
                return !lDemoted
            }
            return lhs.providerName.localizedCaseInsensitiveCompare(rhs.providerName) == .orderedAscending
        }
    }

    /// Overlay metadata for a provider that isn't in the models.dev catalog —
    /// Scarf needs to surface these so the picker matches `hermes model` on
    /// the CLI.
    ///
    /// Raw id first, then the canonical alias, exactly as `providerByID` and
    /// `validateModel` resolve it: an alias spelling Hermes accepts
    /// (`grok-oauth` → `xai-oauth`) must find the overlay registered under its
    /// canonical id instead of silently returning nil. Only aliases whose
    /// CANONICAL id is an `overlayOnlyProviders` key are reachable this way —
    /// `ai-gateway` canonicalises to `vercel`, which is not one, so that
    /// spelling still returns nil and is not an example of what this fixes.
    public func overlayMetadata(
        for providerID: String, capabilities: HermesCapabilities = .empty
    ) -> HermesProviderOverlay? {
        if let overlay = Self.overlayOnlyProviders[providerID]
            ?? Self.overlayOnlyProviders[Self.canonicalProviderID(providerID, capabilities: capabilities)] {
            return overlay
        }
        guard capabilities.hasOpenCodeFreeProvider else { return nil }
        return Self.legacyOverlayOnlyProviders[providerID]
            ?? Self.legacyOverlayOnlyProviders[Self.canonicalProviderID(providerID, capabilities: capabilities)]
    }

    /// Async wrapper around `loadProviders()` for use from MainActor view
    /// code. The sync method does a transport-backed file read that on a
    /// remote SSH context can take 1–2 minutes (ControlMaster setup +
    /// pulling the multi-megabyte models.dev JSON), and on local contexts
    /// still parses ~1500 models — both unsuitable for the main thread.
    /// Issue #59. Existing call sites (tests, any non-View consumers)
    /// can keep using the sync method.
    public nonisolated func loadProvidersAsync(
        capabilities: HermesCapabilities = .empty
    ) async -> [HermesProviderInfo] {
        await Task.detached { [self] in
            let providers = ScarfMon.measure(.diskIO, "modelCatalog.loadProviders") {
                self.loadProviders(capabilities: capabilities)
            }
            ScarfMon.event(.diskIO, "modelCatalog.providers.count", count: providers.count)
            return providers
        }.value
    }

    /// The key under which `providerID`'s catalog actually lives.
    ///
    /// **Raw spelling wins, always.** A stored `model.provider` that already
    /// names a catalog entry resolves to itself and nothing about what the
    /// user sees changes — which matters most for `openai`: Hermes's
    /// `providers.py` ALIASES maps bare `openai` onto `openrouter` for
    /// *inference routing*, so canonicalising unconditionally would swap an
    /// `openai` user's whole model list for OpenRouter's. Only when the raw
    /// id is absent from the catalog is the alias table consulted, which is
    /// exactly the case that used to return an empty list: `grok`, `claude`,
    /// `kimi`, `ai-gateway`, `hf`, … are all legal `model.provider` values
    /// Hermes resolves and Scarf's picker silently could not.
    ///
    /// Returns the raw id when neither spelling is in the catalog, so
    /// overlay-only providers keep reaching their own lookup path.
    private static func catalogKey(
        _ providerID: String, in catalog: [String: ProviderEntry]
    ) -> String {
        if catalog[providerID] != nil { return providerID }
        let canonical = canonicalProviderID(providerID)
        return catalog[canonical] != nil ? canonical : providerID
    }

    /// Display name for a resolved catalog key, with Scarf's rename
    /// overrides applied. Every path that hands a `HermesProviderInfo` /
    /// `HermesModelInfo` to the UI goes through this — before, only
    /// `loadProviders()` and `loadModels(for:)` did, so the same provider
    /// read "Qwen Cloud" in the provider list and "alibaba" in the detail
    /// row it opened.
    private static func displayName(for key: String, entry: ProviderEntry?) -> String {
        providerDisplayNameOverrides[key] ?? entry?.name ?? key
    }

    /// Models for one provider, sorted by release date (newest first), then name.
    public func loadModels(for providerID: String) -> [HermesModelInfo] {
        guard let catalog = loadCatalog() else { return [] }
        let key = Self.catalogKey(providerID, in: catalog)
        guard let provider = catalog[key] else { return [] }
        let providerName = Self.displayName(for: key, entry: provider)
        let models = (provider.models ?? [:]).map { (id, m) in
            HermesModelInfo(
                providerID: providerID,
                providerName: providerName,
                modelID: id,
                modelName: m.name ?? id,
                contextWindow: m.limit?.context,
                maxOutput: m.limit?.output,
                costInput: m.cost?.input,
                costOutput: m.cost?.output,
                reasoning: m.reasoning ?? false,
                toolCall: m.tool_call ?? false,
                releaseDate: m.release_date
            )
        }
        return models.sorted { lhs, rhs in
            // Newest-first by release date if both are known; otherwise fall
            // back to alphabetical on display name.
            if let lDate = lhs.releaseDate, let rDate = rhs.releaseDate, lDate != rDate {
                return lDate > rDate
            }
            return lhs.modelName.localizedCaseInsensitiveCompare(rhs.modelName) == .orderedAscending
        }
    }

    /// Async wrapper around `loadModels(for:)`. Same rationale as
    /// `loadProvidersAsync()` — the View call site that fires on every
    /// provider-switch click in the picker sheet was reading the catalog
    /// synchronously on the MainActor, freezing the UI on remote contexts.
    /// Issue #59.
    public nonisolated func loadModelsAsync(for providerID: String) async -> [HermesModelInfo] {
        await Task.detached { [self] in
            let models = ScarfMon.measure(.diskIO, "modelCatalog.loadModels") {
                self.loadModels(for: providerID)
            }
            ScarfMon.event(.diskIO, "modelCatalog.models.count", count: models.count)
            return models
        }.value
    }

    /// Find the provider that ships a given model ID. Useful for auto-syncing
    /// provider when the user picks a model from a flat list or types one in.
    public func provider(for modelID: String) -> HermesProviderInfo? {
        guard let catalog = loadCatalog() else { return nil }
        for (providerID, p) in catalog {
            // Resolve any model-rename alias for this provider before
            // checking the catalog — see `modelAliases` for rationale.
            let resolved = resolveModelAlias(providerID: providerID, modelID: modelID)
            if p.models?[resolved] != nil {
                return HermesProviderInfo(
                    providerID: providerID,
                    providerName: Self.displayName(for: providerID, entry: p),
                    envVars: p.env ?? [],
                    docURL: p.doc,
                    modelCount: p.models?.count ?? 0,
                    isOverlay: false,
                    subscriptionGated: false
                )
            }
        }
        // Handle provider-prefixed IDs like "openai/gpt-4o" — look up the
        // prefix before the slash.
        if let slash = modelID.firstIndex(of: "/") {
            // `x-ai/grok-4.20` names its provider by an ALIAS; resolve the
            // prefix the same raw-wins way a stored `model.provider` is
            // resolved (see `catalogKey`).
            let prefix = Self.catalogKey(String(modelID[modelID.startIndex..<slash]), in: catalog)
            if let p = catalog[prefix] {
                return HermesProviderInfo(
                    providerID: prefix,
                    providerName: Self.displayName(for: prefix, entry: p),
                    envVars: p.env ?? [],
                    docURL: p.doc,
                    modelCount: p.models?.count ?? 0,
                    isOverlay: false,
                    subscriptionGated: false
                )
            }
        }
        return nil
    }

    /// Look up a provider by ID, falling back to overlays when the cache has
    /// no entry. Use this when resolving a stored `model.provider` to display
    /// metadata — `nous` and other overlay-only IDs never appear in the
    /// cache, so a plain catalog lookup returns nil for them.
    ///
    /// `capabilities` gates the alias half of the overlay lookup: `chatgpt`
    /// resolves to `openai-codex` only on a v0.21.4+ host
    /// (`HermesCapabilities.hasChatGPTCodexAliases`).
    public func providerByID(
        _ providerID: String, capabilities: HermesCapabilities = .empty
    ) -> HermesProviderInfo? {
        let catalog = loadCatalog()
        let key = catalog.map { Self.catalogKey(providerID, in: $0) } ?? providerID
        if let p = catalog?[key] {
            return HermesProviderInfo(
                providerID: providerID,
                providerName: Self.displayName(for: key, entry: p),
                envVars: p.env ?? [],
                docURL: p.doc,
                modelCount: p.models?.count ?? 0,
                isOverlay: false,
                subscriptionGated: false
            )
        }
        // Overlay lookup resolves the alias too, raw first — `kilocode`,
        // `ai-gateway` and friends are spellings Hermes accepts for providers
        // whose overlay is registered under the canonical id.
        let overlayKey = Self.overlayOnlyProviders[providerID] != nil
            ? providerID
            : Self.canonicalProviderID(providerID, capabilities: capabilities)
        if let overlay = Self.overlayOnlyProviders[overlayKey] {
            return HermesProviderInfo(
                providerID: providerID,
                providerName: Self.providerDisplayNameOverrides[overlayKey] ?? overlay.displayName,
                envVars: [],
                docURL: overlay.docURL,
                modelCount: 0,
                isOverlay: true,
                subscriptionGated: overlay.subscriptionGated
            )
        }
        return nil
    }

    /// Look up a specific model by provider + ID. Returns nil if not in the
    /// catalog (e.g., free-typed custom model).
    public func model(providerID: String, modelID: String) -> HermesModelInfo? {
        // Resolve any model-rename alias for this provider before
        // checking the catalog — see `modelAliases` for rationale.
        let resolved = resolveModelAlias(providerID: providerID, modelID: modelID)
        guard let catalog = loadCatalog() else { return nil }
        let key = Self.catalogKey(providerID, in: catalog)
        guard let provider = catalog[key],
              let raw = provider.models?[resolved] else { return nil }
        return HermesModelInfo(
            providerID: providerID,
            providerName: Self.displayName(for: key, entry: provider),
            modelID: resolved,
            modelName: raw.name ?? resolved,
            contextWindow: raw.limit?.context,
            maxOutput: raw.limit?.output,
            costInput: raw.cost?.input,
            costOutput: raw.cost?.output,
            reasoning: raw.reasoning ?? false,
            toolCall: raw.tool_call ?? false,
            releaseDate: raw.release_date
        )
    }

    // MARK: - Vision capability (t-31img)

    /// Whether a model can natively see image content. Three-state on
    /// purpose: local models (Ollama tags, custom endpoints) and
    /// overlay-only providers never appear in `models_dev_cache.json`,
    /// and "we don't know" must NOT render as "can't see images" —
    /// `llama3.2-vision` exists. The composer heads-up only fires on a
    /// confident `.no`.
    public enum VisionCapability: String, Sendable, Equatable {
        case yes
        case no
        case unknown
    }

    /// Answer "can (provider, model) see images natively?" from the
    /// models.dev cache.
    ///
    /// Semantics pin Hermes's own `agent/models_dev.py` parse (which
    /// `agent/image_routing.py::decide_image_input_mode` consumes):
    /// prefer `modalities.input` containing `"image"` when the array is
    /// present; fall back to the older `attachment` bool only when
    /// modalities are absent. A cache entry with neither field is a
    /// confident `.no` — Hermes coerces the missing `attachment` to
    /// False and routes to the lossy text pipeline. A model or provider
    /// absent from the cache entirely is `.unknown`.
    ///
    /// Results are memoized per (path, provider, model) so composer
    /// state changes never re-parse the multi-megabyte catalog. The
    /// memo intentionally ignores later rewrites of the cache file —
    /// vision capability for a fixed (provider, model) doesn't flip
    /// within an app run.
    public func visionCapability(
        providerID: String, modelID: String, capabilities: HermesCapabilities = .empty
    ) -> VisionCapability {
        let canonical = Self.modelsDevProviderKey(for: providerID, capabilities: capabilities)
        let trimmedModel = modelID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !canonical.isEmpty, !trimmedModel.isEmpty else { return .unknown }

        // The DeepSeek alias target depends on the host version, so the
        // memo key carries it too.
        let cacheKey = "\(path)|\(canonical)|\(trimmedModel)|\(capabilities.hasDeepSeekFlashRetiredAlias)"
        Self.visionCacheLock.lock()
        let cached = Self.visionCache[cacheKey]
        Self.visionCacheLock.unlock()
        if let cached { return cached }

        let result = ScarfMon.measure(.diskIO, "modelCatalog.visionCapability") {
            uncachedVisionCapability(
                canonicalProviderID: canonical, modelID: trimmedModel, capabilities: capabilities)
        }
        Self.visionCacheLock.lock()
        Self.visionCache[cacheKey] = result
        Self.visionCacheLock.unlock()
        return result
    }

    private func uncachedVisionCapability(
        canonicalProviderID canonical: String, modelID: String,
        capabilities: HermesCapabilities = .empty
    ) -> VisionCapability {
        guard let catalog = loadCatalog(), let provider = catalog[canonical] else {
            // Provider not mirrored to models.dev (local endpoints,
            // overlay-only providers, missing cache file) — no signal.
            return .unknown
        }
        let resolved = resolveModelAlias(
            providerID: canonical, modelID: modelID, capabilities: capabilities)
        if let entry = provider.models?[resolved] {
            return Self.visionCapability(of: entry)
        }
        // Stored model IDs sometimes carry a redundant provider prefix
        // (`anthropic/claude-…` under provider `anthropic`, or a preset's
        // `openrouter/anthropic/claude-…`). If the prefix canonicalizes
        // to this same provider, retry with it stripped.
        if let slash = resolved.firstIndex(of: "/") {
            let prefix = String(resolved[..<slash])
            let bare = String(resolved[resolved.index(after: slash)...])
            if !bare.isEmpty,
               Self.modelsDevProviderKey(for: prefix, capabilities: capabilities) == canonical,
               let entry = provider.models?[resolveModelAlias(
                   providerID: canonical, modelID: bare, capabilities: capabilities)] {
                return Self.visionCapability(of: entry)
            }
        }
        // In the catalog's provider list but not its model list — a
        // free-typed or newer-than-cache model. Not confident either way.
        return .unknown
    }

    private static func visionCapability(of entry: ModelEntry) -> VisionCapability {
        if let input = entry.modalities?.input {
            return input.contains("image") ? .yes : .no
        }
        if let attachment = entry.attachment {
            return attachment ? .yes : .no
        }
        // Neither field: Hermes's parser coerces this to
        // supports_vision=False, so the text pipeline WILL fire.
        return .no
    }

    /// Memoized lookups. `nonisolated(unsafe)` + lock matches the
    /// `ScarfMon` static-state pattern under the package's Swift 5
    /// language mode.
    private static let visionCacheLock = NSLock()
    nonisolated(unsafe) private static var visionCache: [String: VisionCapability] = [:]

    /// Map a Hermes provider ID onto its models.dev cache key for
    /// capability lookups — a Scarf mirror of the entries in Hermes's
    /// `agent/models_dev.py` `PROVIDER_TO_MODELS_DEV` that diverge from
    /// `canonicalProviderID(_:)`. Four classes matter:
    ///
    /// - Bare `openai` aliases to `openrouter` for *inference routing*
    ///   (providers.py ALIASES), but Hermes resolves its *capability
    ///   metadata* against the models.dev `openai` entry — where
    ///   `gpt-4o` etc. actually live.
    /// - OAuth/transport variants (`xai-oauth`, `qwen-oauth`,
    ///   `minimax-oauth`, `openai-codex`) serve the same catalogs as
    ///   their base providers.
    /// - Providers whose models.dev cache key differs from the Hermes
    ///   wire ID: `novita` → `novita-ai`, `fireworks` → `fireworks-ai`
    ///   (both verified against the live cache, 2026-07).
    /// - `openai-api` → `openai`, which is Hermes's own entry and not a
    ///   Scarf extension: `PROVIDER_TO_MODELS_DEV` carries
    ///   `"openai-api": "openai"` (`agent/models_dev.py:110` @
    ///   `v2026.9.7`).
    ///
    /// Providers absent from both this map and the catalog resolve to
    /// `.unknown` downstream, which is the safe default. Reconcile on
    /// Hermes bumps alongside the other provider tables here.
    static func modelsDevProviderKey(
        for providerID: String, capabilities: HermesCapabilities = .empty
    ) -> String {
        let key = providerID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if capabilities.hasOpenCodeFreeProvider, let mapped = legacyCapabilityProviderOverrides[key] {
            return mapped
        }
        if let mapped = capabilityProviderOverrides[key] { return mapped }
        // Hermes normalizes aliases (providers.py ALIASES) BEFORE its
        // PROVIDER_TO_MODELS_DEV lookup, so alias spellings must land
        // on the same models.dev key their canonical form does — e.g.
        // `grok-oauth` → `xai-oauth` → `xai`, and `novita-ai` →
        // `novita` → `novita-ai`.
        let canonical = canonicalProviderID(key, capabilities: capabilities)
        return capabilityProviderOverrides[canonical] ?? canonical
    }

    private static let capabilityProviderOverrides: [String: String] = [
        "openai": "openai",
        "openai-api": "openai",  // agent/models_dev.py:110 @ v2026.9.7.
        "openai-codex": "openai",
        "xai-oauth": "xai",
        "qwen-oauth": "alibaba",
        "minimax-oauth": "minimax",
        "gemini": "google",
        // models.dev cache keys that differ from the Hermes wire ID
        // (PROVIDER_TO_MODELS_DEV: novita → novita-ai, fireworks →
        // fireworks-ai).
        "novita": "novita-ai",
        "fireworks": "fireworks-ai",
        // Wire IDs that are NOT `providers.py` aliases, so
        // `canonicalProviderID` leaves them alone and only an explicit entry
        // reaches their catalog (`agent/models_dev.py:120,129` @ v2026.9.7):
        //   "meta-ai": "meta"       Meta Model API (Muse Spark, api.meta.ai);
        //                           without it muse-spark-* resolved to the
        //                           generic 256K default instead of its real
        //                           1M window, and never reported vision.
        "meta-ai": "meta",
    ]

    /// `capabilityProviderOverrides` entries that mapped a Hermes provider
    /// REMOVED at v0.21.4 to its models.dev catalog — consulted only when
    /// ``HermesCapabilities/hasOpenCodeFreeProvider`` is true (a pre-0.21.4
    /// host), so vision-capability lookups for the now-gone `opencode-free`
    /// keep resolving against models.dev's `opencode` catalog exactly as
    /// they did before the removal. See `hasOpenCodeFreeProvider`'s doc
    /// comment (`HermesCapabilities.swift`) for the removal citation.
    private static let legacyCapabilityProviderOverrides: [String: String] = [
        // opencode-free: the zero-auth OpenCode tier is Zen-hosted and its
        // *-contributor-free SKUs live in models.dev's "opencode" catalog.
        // The `opencode-zen` spelling gets there through ALIASES; the
        // `free` tier does not.
        "opencode-free": "opencode",
    ]

    /// Result of validating a user-entered model ID against the
    /// selected provider. See `validateModel(_:for:)`.
    public enum ModelValidation: Equatable, Sendable {
        /// Accept the save — the model is in the provider's catalog
        /// (or the provider is overlay-only, where a free-form model
        /// name is the normal path).
        case valid
        /// Accept with a warning — we don't have a catalog entry for
        /// the provider at all, so can't check. Usually means the
        /// user is offline or the local cache is missing. Save but
        /// surface an advisory.
        case unknownProvider(providerID: String)
        /// Block the save — the provider exists but doesn't serve
        /// that model. Includes a handful of close-by suggestions
        /// for the UI to render as "did you mean…".
        case invalid(providerName: String, suggestions: [String])
    }

    /// Validate `modelID` against `providerID` before persisting it as
    /// `model.default` in `config.yaml`. Centralises the logic so both
    /// Mac's ModelPickerSheet and ScarfGo's scoped settings editor
    /// (Phase 4.3) use the same check. Pass-1 found that you could
    /// save `claude-haiku-4-5-20251001` under provider `nous` —
    /// Nous's catalog has no such model and Hermes later failed with
    /// HTTP 404 at runtime. Catch that at save time, not 6 hours later.
    ///
    /// `capabilities` reaches the overlay-only check's alias resolution, so a
    /// v0.21.4+ host's `chatgpt` (→ `openai-codex`) validates like the
    /// canonical id; `.empty` resolves as before.
    public func validateModel(
        _ modelID: String, for providerID: String, capabilities: HermesCapabilities = .empty
    ) -> ModelValidation {
        ScarfMon.measure(.diskIO, "modelCatalog.validateModel") {
            let raw = modelID.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !raw.isEmpty else {
                return .invalid(providerName: providerID, suggestions: [])
            }
            // Resolve any model-rename alias before lookup so configs
            // referencing a deprecated ID (e.g. `x-ai/grok-4.20-beta`)
            // validate against the canonical successor.
            let trimmed = resolveModelAlias(
                providerID: providerID, modelID: raw, capabilities: capabilities)

            // Overlay-only providers (Nous Portal, OpenAI Codex, Qwen
            // OAuth, …) serve their own catalogs that aren't mirrored to
            // models.dev, so we don't have a reliable way to check model
            // IDs locally. Treat any non-empty value as provisionally
            // valid — the worst case is the runtime 404 we hit in pass-1,
            // but the UI has the error banner now (M7 #2) to surface that
            // cleanly.
            //
            // Exception: if an overlay-only provider DOES appear in the
            // models.dev cache (unlikely but possible as catalogs evolve),
            // we fall through to the real check below.
            let models = loadModels(for: providerID)
            if models.isEmpty {
                if Self.overlayOnlyProviders[providerID] != nil
                    || Self.overlayOnlyProviders[Self.canonicalProviderID(providerID, capabilities: capabilities)] != nil {
                    return .valid
                }
                return .unknownProvider(providerID: providerID)
            }

            if models.contains(where: { $0.modelID == trimmed }) {
                return .valid
            }

            // No exact match — offer the closest names (by prefix) as
            // suggestions. Up to 5, ordered by release date (newest
            // first — already the sort order of loadModels).
            let lowerTrimmed = trimmed.lowercased()
            let byPrefix = models
                .filter { $0.modelID.lowercased().hasPrefix(String(lowerTrimmed.prefix(3))) }
                .prefix(5)
                .map(\.modelID)
            let suggestions = byPrefix.isEmpty
                ? Array(models.prefix(5).map(\.modelID))
                : Array(byPrefix)
            let providerName = providerByID(providerID, capabilities: capabilities)?.providerName ?? providerID
            return .invalid(providerName: providerName, suggestions: suggestions)
        }
    }

    // MARK: - Decoding

    private func loadCatalog() -> [String: ProviderEntry]? {
        guard let data = try? transport.readFile(path) else {
            return nil
        }
        do {
            return try JSONDecoder().decode([String: ProviderEntry].self, from: data)
        } catch {
            #if canImport(os)
            logger.error("Failed to decode models_dev_cache.json: \(error.localizedDescription)")
            #endif
            return nil
        }
    }

    // Trimmed representations — we decode a subset of fields and tolerate
    // anything new hermes adds later. `snake_case` field names match the file.
    private struct ProviderEntry: Decodable {
        let id: String?
        let name: String?
        let env: [String]?
        let doc: String?
        let models: [String: ModelEntry]?
    }

    private struct ModelEntry: Decodable {
        let name: String?
        let reasoning: Bool?
        let tool_call: Bool?
        let release_date: String?
        let cost: CostEntry?
        let limit: LimitEntry?
        /// Legacy vision flag ("supports image/file attachments"). The
        /// 2026-07 cache carries `modalities` on every entry, but Hermes
        /// still honors this as the fallback — mirror that.
        let attachment: Bool?
        let modalities: ModalitiesEntry?
    }

    private struct ModalitiesEntry: Decodable {
        let input: [String]?
        let output: [String]?
    }

    private struct CostEntry: Decodable {
        let input: Double?
        let output: Double?
    }

    private struct LimitEntry: Decodable {
        let context: Int?
        let output: Int?
    }

    // MARK: - Model aliases (model rename resolution)

    /// Hermes deprecates model IDs across releases. When a stored config
    /// `model.default` references a deprecated ID, resolve to its
    /// canonical successor. Lossless — we never rewrite the user's
    /// `config.yaml`; the alias just lets `validateModel` /
    /// `model(providerID:modelID:)` / `provider(for:)` succeed against
    /// the new ID.
    ///
    /// Keys are slash-joined `providerID/modelID` to disambiguate
    /// across providers — even if `vercel` later adds a `grok-4.20-beta`
    /// alias on its own, the openrouter resolution shouldn't fire.
    /// Values are the bare resolved model ID (no provider prefix).
    ///
    /// **Schema is Swift-primary.** Mirror new entries into Hermes's
    /// upstream deprecation map in `hermes_cli/providers.py` if/when
    /// upstream tracks renames in code (today they're release-notes
    /// only).
    public static let modelAliases: [String: String] = [
        // v0.13: x-ai dropped the `-beta` suffix once Grok 4.20 GA'd.
        // The model is the same one served at the same OpenRouter slot;
        // only the marketing identifier changed.
        "openrouter/x-ai/grok-4.20-beta": "x-ai/grok-4.20",
        "xai/grok-4.20-beta": "grok-4.20",

        // v0.20: DeepSeek retired `deepseek-chat`/`deepseek-reasoner` on
        // 2026-07-24. Through v0.21.1 Hermes's model_normalize.py sent both
        // to `deepseek-v4-flash` (`_normalize_for_deepseek` @ v2026.9.7);
        // from v0.21.2 it sends them to `deepseek-flash` instead — see
        // `deepseekRetiredAliasesV0212`, which overrides these two entries
        // on those hosts.
        "deepseek/deepseek-chat": "deepseek-v4-flash",
        "deepseek/deepseek-reasoner": "deepseek-v4-flash",

        // v0.15: xAI retired a swath of Grok models on May 15. Mirrors
        // `hermes_cli/xai_retirement.py` `_RETIRED_MODELS` — all roll to
        // `grok-4.3` except the image model. Hermes pairs some with a
        // `reasoning_effort="none"` adjustment; that nuance is Hermes-side,
        // the id→id alias is all Scarf needs so a stored retired id still
        // resolves in the picker. Registered under both `xai` and
        // `xai-oauth` provider prefixes since users may have either.
        "xai/grok-4-0709": "grok-4.3",
        "xai/grok-4-fast-reasoning": "grok-4.3",
        "xai/grok-4-fast-non-reasoning": "grok-4.3",
        "xai/grok-4-1-fast-reasoning": "grok-4.3",
        "xai/grok-4-1-fast-non-reasoning": "grok-4.3",
        "xai/grok-code-fast-1": "grok-4.3",
        "xai/grok-3": "grok-4.3",
        "xai/grok-imagine-image-pro": "grok-imagine-image-quality",
        "xai-oauth/grok-4-0709": "grok-4.3",
        "xai-oauth/grok-4-fast-reasoning": "grok-4.3",
        "xai-oauth/grok-4-fast-non-reasoning": "grok-4.3",
        "xai-oauth/grok-4-1-fast-reasoning": "grok-4.3",
        "xai-oauth/grok-4-1-fast-non-reasoning": "grok-4.3",
        "xai-oauth/grok-code-fast-1": "grok-4.3",
        "xai-oauth/grok-3": "grok-4.3",
    ]

    /// DeepSeek's retired ids as v0.21.2+ Hermes rewrites them:
    /// `_DEEPSEEK_RETIRED_ALIASES` sends both to `deepseek-flash`
    /// (`hermes_cli/model_normalize.py:94-95` @ v2026.9.24; commit
    /// `6964eebd35`, first tag v2026.9.11 = 0.21.2). Consulted before
    /// `modelAliases` on hosts with
    /// ``HermesCapabilities/hasDeepSeekFlashRetiredAlias`` (S06-F4).
    static let deepseekRetiredAliasesV0212: [String: String] = [
        "deepseek/deepseek-chat": "deepseek-flash",
        "deepseek/deepseek-reasoner": "deepseek-flash",
    ]

    /// Resolve a stored model identifier through the alias map. Returns
    /// the input unchanged when no alias exists. Pure function — used at
    /// read time everywhere a config'd model ID is rendered, validated,
    /// or sent to Hermes. `capabilities` picks the DeepSeek target the
    /// connected Hermes uses; `.empty` resolves as before.
    public func resolveModelAlias(
        providerID: String, modelID: String, capabilities: HermesCapabilities = .empty
    ) -> String {
        func lookup(_ key: String) -> String? {
            if capabilities.hasDeepSeekFlashRetiredAlias,
               let hit = Self.deepseekRetiredAliasesV0212[key] { return hit }
            return Self.modelAliases[key]
        }
        if let hit = lookup("\(providerID)/\(modelID)") { return hit }
        // The alias table is keyed by CANONICAL provider ids (`xai/...`,
        // `xai-oauth/...`), so a config that spells the provider `grok` or
        // `x-ai` — both legal, both resolved by Hermes — missed every entry.
        // Raw spelling is tried first so a table entry can never be
        // reinterpreted by aliasing (see `catalogKey`).
        let canonical = Self.canonicalProviderID(providerID)
        guard canonical != providerID else { return modelID }
        return lookup("\(canonical)/\(modelID)") ?? modelID
    }

    // MARK: - Demoted providers (sort tail)

    /// Provider IDs that Hermes explicitly deprioritizes in the picker.
    /// `loadProviders()` sorts these to the tail of the list, after the
    /// alphabetical group. Mirrors Hermes's deprioritized-provider list
    /// in `hermes-agent/hermes_cli/providers.py`.
    ///
    /// Empty as of v0.15 — Vercel AI Gateway (the only prior entry) was
    /// removed from Hermes entirely, then reintroduced in v0.20 as the
    /// aggregator `vercel` (see `ModelPreflight.aggregatorProviders`)
    /// without being re-added here. Kept as a hook for future demotions.
    public static let demotedProviders: Set<String> = []

    // MARK: - Image-generation model allowlist (curated)

    /// Known image-generation models, used to pre-populate the
    /// `image_gen.model` picker on the Auxiliary tab. The list is
    /// curated — `models_dev_cache.json` doesn't tag image-capable
    /// models, so we maintain this by hand on Hermes version bumps.
    /// Always free-form-typeable on the picker too, so missing entries
    /// don't block users with non-listed image providers.
    ///
    /// Order: most-likely-to-be-chosen first.
    /// `image_gen.model` is the TOP-LEVEL key, and four bundled backends
    /// read it as a fallback under their own `image_gen.<provider>.model`:
    /// fal (`tools/image_generation_catalog.py::FAL_MODELS`), krea
    /// (`plugins/image_gen/krea/__init__.py::_MODELS`), openai and
    /// openai-codex (`plugins/image_gen/_common.py::GPT_IMAGE_2_TIERS`).
    /// Each resolves through `resolve_static_model`, which ignores an id it
    /// does not know — so a fal id is inert on a krea host and vice versa,
    /// and the union is the set of values that mean something somewhere.
    /// `xai` and `deepinfra` never read the top-level key (scoped only) and
    /// `openrouter` takes any id verbatim (free-form field covers it).
    /// meta-ai's `muse-image-1.0` is not in THIS list: that plugin is new at
    /// v2026.9.7, and an ungated row here would change what a pre-target
    /// host renders (C1). It, and the fal ids added after v2026.9.7, come in
    /// through ``imageGenModels(capabilities:)``, which is what the picker
    /// renders.
    public static let imageGenModels: [HermesImageGenModel] = [
        // Verbatim mirror of `FAL_MODELS` in
        // `hermes-agent/tools/image_generation_catalog.py` at v2026.9.7,
        // in catalog order; `DEFAULT_MODEL` (flux-2/klein/9b) leads.
        // Value-identical at v2026.8.31 — this list was simply stale.
        .init(modelID: "fal-ai/flux-2/klein/9b", display: "FLUX 2 Klein 9B  (default)", providerHint: "fal"),
        .init(modelID: "fal-ai/flux-2-pro", display: "FLUX 2 Pro", providerHint: "fal"),
        .init(modelID: "fal-ai/z-image/turbo", display: "Z-Image Turbo", providerHint: "fal"),
        .init(modelID: "fal-ai/nano-banana-pro", display: "Nano Banana Pro (Gemini 3 Pro Image)", providerHint: "fal"),
        .init(modelID: "fal-ai/nano-banana-2", display: "Nano Banana 2 (Gemini 3.1 Flash Image)", providerHint: "fal"),
        .init(modelID: "fal-ai/gpt-image-1.5", display: "GPT Image 1.5", providerHint: "fal"),
        .init(modelID: "fal-ai/gpt-image-2", display: "GPT Image 2", providerHint: "fal"),
        .init(modelID: "fal-ai/ideogram/v3", display: "Ideogram V3", providerHint: "fal"),
        .init(modelID: "fal-ai/recraft/v4/pro/text-to-image", display: "Recraft V4 Pro", providerHint: "fal"),
        .init(modelID: "fal-ai/qwen-image", display: "Qwen Image", providerHint: "fal"),
        .init(modelID: "fal-ai/krea/v2/medium/text-to-image", display: "Krea 2 Medium", providerHint: "fal"),
        .init(modelID: "fal-ai/krea/v2/large/text-to-image", display: "Krea 2 Large", providerHint: "fal"),
        .init(modelID: "bytedance/seedream/v5/pro/text-to-image", display: "Seedream 5.0 Pro", providerHint: "fal"),
        .init(modelID: "bytedance/seedream/v5/lite/text-to-image", display: "Seedream 5.0 Lite", providerHint: "fal"),
        .init(modelID: "ideogram/v4/instant", display: "Ideogram V4 (Instant)", providerHint: "fal"),
        .init(modelID: "ideogram/v4/fast", display: "Ideogram V4 (Fast)", providerHint: "fal"),
        .init(modelID: "alibaba/qwen-image-3/text-to-image", display: "Qwen Image 3", providerHint: "fal"),
        .init(modelID: "microsoft/mai-image-2.5-pro", display: "MAI Image 2.5 Pro", providerHint: "fal"),
        .init(modelID: "google/nano-banana-2-lite", display: "Nano Banana 2 Lite", providerHint: "fal"),
        .init(modelID: "fal-ai/recraft/v4.1/text-to-image", display: "Recraft V4.1", providerHint: "fal"),
        .init(modelID: "xai/grok-imagine-image/v2.0/text-to-image", display: "Grok Imagine Image 2.0", providerHint: "fal"),
        // `plugins/image_gen/krea/__init__.py::_MODELS` (v2026.9.7; the same
        // three ids at v2026.8.31), `DEFAULT_MODEL` (krea-2-medium) first.
        .init(modelID: "krea-2-medium", display: "Krea 2 Medium  (Krea API)", providerHint: "krea"),
        .init(modelID: "krea-2-large", display: "Krea 2 Large  (Krea API)", providerHint: "krea"),
        .init(modelID: "krea-2-medium-turbo", display: "Krea 2 Medium Turbo  (Krea API)", providerHint: "krea"),
        // `plugins/image_gen/_common.py::GPT_IMAGE_2_TIERS` (v2026.9.7),
        // shared by the `openai` and `openai-codex` backends; the same three
        // ids lived in `plugins/image_gen/openai/__init__.py` at v2026.8.31.
        // `GPT_IMAGE_2_DEFAULT` (medium) first.
        .init(modelID: "gpt-image-2-medium", display: "GPT Image 2 (Medium)", providerHint: "openai"),
        .init(modelID: "gpt-image-2-low", display: "GPT Image 2 (Low)", providerHint: "openai"),
        .init(modelID: "gpt-image-2-high", display: "GPT Image 2 (High)", providerHint: "openai"),
    ]

    /// The image-gen picker rows for a host: ``imageGenModels`` plus the ids
    /// later tags added to catalogs that read the top-level `image_gen.model`
    /// (S06-F7), each at its own floor so an older host renders exactly the
    /// rows it did before (C1). Checked both ways with `git grep` on
    /// `~/.hermes/hermes-agent`:
    /// - `openai/gpt-image-2.5/{flare,sunburst}/text-to-image` (FAL_MODELS,
    ///   generated at `tools/image_generation_catalog.py:161-183` @
    ///   v2026.9.24): absent at v2026.9.7, present at v2026.9.11 (0.21.2).
    ///   Inserted right after `fal-ai/gpt-image-2`, their catalog position.
    /// - `fal-ai/kling-image/v3/text-to-image` and
    ///   `meta/muse-image/text-to-image` (`:355,368` @ v2026.9.24): absent at
    ///   v2026.9.11, present at v2026.9.14 (0.21.3). They end FAL_MODELS.
    /// - `muse-image-1.0`, the meta-ai plugin's only model and default
    ///   (`plugins/image_gen/meta-ai/__init__.py:40-48`). It reads
    ///   `image_gen.model` through `resolve_static_model` (top-level
    ///   included). The plugin is absent at v2026.8.31, present at v2026.9.7.
    /// - `krea-3`, the krea plugin's edit-capable tier
    ///   (`plugins/image_gen/krea/__init__.py:37-42` @ v0.22.5): absent at
    ///   v0.22.2, present at v0.22.3. `_MODELS` lists it first, but
    ///   `DEFAULT_MODEL` is still krea-2-medium, so it follows the Krea 2 rows.
    ///
    /// Not added: xai's ids — that plugin reads only `image_gen.xai.model`
    /// (`plugins/image_gen/xai/__init__.py:3,146`), never the top-level key.
    /// OpenRouter reads the top-level key but sends any id verbatim, so its
    /// models are reachable through the custom-ID field as before.
    ///
    /// Removed: GPT Image 1.5 from v1.0.5, where Hermes runs GPT Image 2 for
    /// it. It stays while it is `current`, the user's saved value.
    public static func imageGenModels(
        capabilities: HermesCapabilities, current: String = ""
    ) -> [HermesImageGenModel] {
        var models = imageGenModels
        if capabilities.hasFALGPTImage15Retired, current != "fal-ai/gpt-image-1.5" {
            models.removeAll { $0.modelID == "fal-ai/gpt-image-1.5" }
        }
        if capabilities.isV0212OrLater,
           let at = models.firstIndex(where: { $0.modelID == "fal-ai/gpt-image-2" }) {
            models.insert(contentsOf: [
                .init(modelID: "openai/gpt-image-2.5/flare/text-to-image", display: "GPT Image 2.5 Flare", providerHint: "fal"),
                .init(modelID: "openai/gpt-image-2.5/sunburst/text-to-image", display: "GPT Image 2.5 Sunburst", providerHint: "fal"),
            ], at: models.index(after: at))
        }
        if capabilities.isV0213OrLater,
           let at = models.firstIndex(where: { $0.modelID == "xai/grok-imagine-image/v2.0/text-to-image" }) {
            models.insert(contentsOf: [
                .init(modelID: "fal-ai/kling-image/v3/text-to-image", display: "Kling Image v3", providerHint: "fal"),
                .init(modelID: "meta/muse-image/text-to-image", display: "Meta Muse Image", providerHint: "fal"),
            ], at: models.index(after: at))
        }
        if capabilities.isV0223OrLater,
           let at = models.firstIndex(where: { $0.modelID == "krea-2-medium-turbo" }) {
            models.insert(.init(modelID: "krea-3", display: "Krea 3  (Krea API)", providerHint: "krea"),
                          at: models.index(after: at))
        }
        if capabilities.isV0211OrLater {
            models.append(.init(modelID: "muse-image-1.0", display: "Muse Image 1.0  (Meta API)", providerHint: "meta-ai"))
        }
        return models
    }

    // MARK: - Hermes overlay providers

    /// The providers Hermes surfaces via `hermes model` that have no
    /// entry in `models_dev_cache.json` (models.dev doesn't mirror them).
    /// Mirrors the overlay-only subset of `HERMES_OVERLAYS` in
    /// `hermes-agent/hermes_cli/providers.py`. The other overlay entries
    /// already ship in the cache and only add augmentation (base-URL
    /// override, extra env vars) that Scarf doesn't currently display.
    ///
    /// Keep this in sync with the Python side on Hermes version bumps —
    /// see `ToolGatewayTests.v012OverlayProvidersCarryCorrectAuthTypes`
    /// for the auth-type lock-in.
    public static let overlayOnlyProviders: [String: HermesProviderOverlay] = [
        "nous": HermesProviderOverlay(
            displayName: "Nous Portal",
            baseURL: "https://inference-api.nousresearch.com/v1",
            authType: .oauthDeviceCode,
            subscriptionGated: true,
            docURL: "https://hermes-agent.nousresearch.com/docs/integrations/nous-portal"
        ),
        "openai-codex": HermesProviderOverlay(
            displayName: "ChatGPT or Codex Subscription",
            baseURL: "https://chatgpt.com/backend-api/codex",
            authType: .oauthExternal,
            subscriptionGated: false,
            docURL: nil
        ),
        // v0.15: OpenAI API as a first-class provider, distinct from the
        // Codex runtime above. Wire ID `openai-api` (HERMES_OVERLAYS) —
        // NOT bare `openai`, which Hermes aliases to `openrouter`.
        "openai-api": HermesProviderOverlay(
            displayName: "OpenAI",
            baseURL: "https://api.openai.com/v1",
            authType: .apiKey,
            subscriptionGated: false,
            docURL: nil
        ),
        "qwen-oauth": HermesProviderOverlay(
            displayName: "Qwen (OAuth)",
            baseURL: "https://portal.qwen.ai/v1",
            authType: .oauthExternal,
            subscriptionGated: false,
            docURL: nil
        ),
        // v0.18: MoA (Mixture of Agents) — a virtual local provider that
        // fans a prompt out to multiple advisor models and aggregates.
        // No credentials (auth_type "virtual"); model IDs are preset
        // names, not catalog slugs. Replaced `google-gemini-cli`, which
        // v0.18 removed in favor of `vertex` (Google Vertex AI,
        // OAuth2 SA/ADC) — an overlay-only provider, not models.dev-
        // backed (see the `vertex` entry below).
        "moa": HermesProviderOverlay(
            displayName: "Mixture of Agents",
            baseURL: "moa://local",
            authType: .virtual,
            subscriptionGated: false,
            docURL: nil
        ),
        "copilot-acp": HermesProviderOverlay(
            displayName: "GitHub Copilot ACP",
            baseURL: "acp://copilot",
            authType: .externalProcess,
            subscriptionGated: false,
            docURL: nil
        ),
        "arcee": HermesProviderOverlay(
            displayName: "Arcee",
            baseURL: "https://api.arcee.ai/api/v1",
            authType: .apiKey,
            subscriptionGated: false,
            docURL: nil
        ),
        // -- v0.12 additions ---------------------------------------------
        // Hermes v2026.4.30 added five overlay-only providers that
        // models.dev doesn't mirror. Provider IDs match HERMES_OVERLAYS
        // verbatim — drift here means the picker can't reach them.
        "gmi": HermesProviderOverlay(
            displayName: "GMI Cloud",
            baseURL: "https://api.gmi-serving.com/v1",
            authType: .apiKey,
            subscriptionGated: false,
            docURL: nil
        ),
        "azure-foundry": HermesProviderOverlay(
            displayName: "Azure AI Foundry",
            // Base URL is per-tenant — Hermes resolves it from the
            // AZURE_FOUNDRY_BASE_URL env var at runtime. Leave nil so the
            // settings UI shows "Tenant URL — set via env" instead of a
            // misleading default.
            baseURL: nil,
            authType: .apiKey,
            subscriptionGated: false,
            docURL: nil
        ),
        // Intentionally dormant on current caches: models.dev has since
        // absorbed lmstudio, so loadProviders() prefers the catalog entry
        // and this one only merges on hosts whose cache predates it
        // (Scarf supports Hermes back to v0.6). Hermes v0.16 still ships
        // it in HERMES_OVERLAYS; keep parity. check-hermes-tables.py
        // WARNs on it by design.
        "lmstudio": HermesProviderOverlay(
            displayName: "LM Studio",
            // v0.12 promotes LM Studio from custom-endpoint alias to a
            // first-class provider. 1234 is the LM Studio default port;
            // users with a non-default port set LM_BASE_URL.
            baseURL: "http://127.0.0.1:1234/v1",
            authType: .apiKey,
            subscriptionGated: false,
            docURL: nil
        ),
        "minimax-oauth": HermesProviderOverlay(
            displayName: "MiniMax (OAuth)",
            baseURL: "https://api.minimax.io/anthropic",
            authType: .oauthExternal,
            subscriptionGated: false,
            docURL: nil
        ),
        // Intentionally dormant on current caches — same story as
        // lmstudio above: models.dev absorbed it; kept for stale-cache
        // hosts and HERMES_OVERLAYS parity.
        "tencent-tokenhub": HermesProviderOverlay(
            displayName: "Tencent TokenHub",
            // Resolved from TOKENHUB_BASE_URL at runtime.
            baseURL: nil,
            authType: .apiKey,
            subscriptionGated: false,
            docURL: nil
        ),
        // -- v0.14 additions ---------------------------------------------
        // Hermes v2026.5.16 added two overlay-only providers:
        // xAI Grok OAuth (SuperGrok subscription) and NovitaAI. Wire IDs
        // match HERMES_OVERLAYS verbatim — `xai-oauth` is canonical
        // (`x-ai-oauth` / `grok-oauth` / `xai-grok-oauth` are accepted
        // aliases server-side, but Scarf only registers the canonical so
        // the picker shows one row).
        "xai-oauth": HermesProviderOverlay(
            displayName: "xAI (SuperGrok)",
            baseURL: "https://api.x.ai/v1",
            authType: .oauthExternal,
            subscriptionGated: true,
            docURL: nil
        ),
        "novita": HermesProviderOverlay(
            displayName: "NovitaAI",
            baseURL: nil, // Resolved at runtime from NOVITA_BASE_URL.
            authType: .apiKey,
            subscriptionGated: false,
            docURL: nil
        ),
        // -- v0.16 additions ---------------------------------------------
        // Hermes v0.16 added AWS Bedrock as overlay-only provider (not in
        // models.dev). Wire ID `bedrock` matches HERMES_OVERLAYS verbatim.
        // Uses AWS SDK for auth; no baseURL needed at Scarf level.
        "bedrock": HermesProviderOverlay(
            displayName: "AWS Bedrock",
            baseURL: nil,
            authType: .apiKey,
            subscriptionGated: false,
            docURL: nil
        ),
        // -- v0.20 additions ---------------------------------------------
        // Hermes v2026.8.3 added Fireworks AI as overlay-only (not in
        // models.dev). Wire ID `fireworks` matches HERMES_OVERLAYS
        // verbatim; env var FIREWORKS_API_KEY.
        "fireworks": HermesProviderOverlay(
            displayName: "Fireworks AI",
            baseURL: "https://api.fireworks.ai/inference/v1",
            authType: .apiKey,
            subscriptionGated: false,
            docURL: nil
        ),
        // Vertex authenticates via OAuth2 (service-account JSON / ADC),
        // not a static API key — resolved specially by Hermes's
        // agent/vertex_adapter.py (auth_type "vertex" in providers.py),
        // like bedrock's aws_sdk. Closest Scarf authType is
        // .oauthExternal. No base URL; no API key.
        "vertex": HermesProviderOverlay(
            displayName: "Google Vertex AI",
            baseURL: nil,
            authType: .oauthExternal,
            subscriptionGated: false,
            docURL: nil
        ),
        // Hermes v2026.8.18 added Actual Computer as overlay-only (not in
        // models.dev). Wire ID `actual` matches HERMES_OVERLAYS verbatim;
        // codex_responses transport; env var ACTUAL_API_KEY.
        "actual": HermesProviderOverlay(
            displayName: "Actual Computer",
            baseURL: "https://api.actual.inc/v1",
            authType: .apiKey,
            subscriptionGated: false,
            docURL: nil
        ),
        // Pre-existing gap (present since tag v2026.4.8 = v0.8.0, well below
        // Scarf's v0.6.0 floor, so — like every other row in this table —
        // it is offered unconditionally rather than capability-gated):
        // `kimi-for-coding` (`hermes_cli/providers.py:47` @ v2026.9.24,
        // `HermesOverlay(base_url_env_var="KIMI_BASE_URL")`, not an
        // aggregator) has never been in models.dev
        // (`models_dev_cache.json` carries `kimi-code-plan-cn` /
        // `kimi-code-plan-global` instead) nor in this table, so the picker
        // could never reach it despite `providerAliases` mapping `kimi` /
        // `kimi-coding` / `kimi-coding-cn` / `moonshot` onto it —
        // `scripts/check-hermes-tables.py` lane 3 catches exactly this
        // (`FAIL [overlay-only] Hermes overlay 'kimi-for-coding' isn't in
        // models.dev or overlayOnlyProviders`). Default base URL
        // `https://api.moonshot.ai/v1` — `hermes_cli/auth.py:196` and
        // `hermes_cli/doctor_connectivity.py:67`; a `sk-kimi-` key redirects
        // to `api.kimi.com/coding` at runtime (`auth_zai_kimi.py:24`), which
        // is Hermes's own resolution and not something Scarf's overlay
        // metadata needs to encode.
        "kimi-for-coding": HermesProviderOverlay(
            displayName: "Kimi / Moonshot",
            baseURL: "https://api.moonshot.ai/v1",
            authType: .apiKey,
            subscriptionGated: false,
            docURL: "https://platform.moonshot.cn/"
        ),
        // -- v0.21.0 additions --------------------------------------------
        // Hermes v2026.8.31 (0.21.0) added Tencent TokenPlan and Nebius
        // Token Factory, both overlay-only (not in models.dev). Wire IDs
        // match HERMES_OVERLAYS verbatim.
        "tencent-tokenplan": HermesProviderOverlay(
            displayName: "Tencent TokenPlan",
            // Resolved from TOKENPLAN_BASE_URL at runtime; default matches
            // providers.py's base_url_override.
            baseURL: "https://api.lkeap.cloud.tencent.com/plan/anthropic",
            authType: .apiKey,
            subscriptionGated: false,
            docURL: nil
        ),
        "nebius-token-factory": HermesProviderOverlay(
            displayName: "Nebius Token Factory",
            baseURL: "https://api.tokenfactory.nebius.com/v1",
            authType: .apiKey,
            subscriptionGated: false,
            docURL: nil
        ),
        // -- Plugin-registered providers (B7) ------------------------------
        // These four were NOT in `HERMES_OVERLAYS` when added (commandcode
        // has been one since v0.22.3, providers.py:73-75 @ v0.22.5; its row
        // stays here, a merge-if-absent fallback either way). They are bundled
        // `plugins/model-providers/<name>/` profiles that
        // `hermes_cli/models_catalog_static.py:353-368` auto-appends to
        // CANONICAL_PROVIDERS at import time (every registered provider whose
        // `auth_type` is outside the bespoke-UX skip set). Hermes's picker
        // reaches them; Scarf's could not, because it only merges models.dev
        // plus the overlay table — so they are mirrored here, with the base
        // URL / auth type read off each plugin's own `register_provider()`
        // call at v2026.9.7.
        //
        // NOT gated: all four predate v0.21.1 (commandcode v2026.8.16.2,
        // meta-ai v2026.8.18, router v2026.8.31) and this table is a
        // merge-if-absent fallback — a host without the plugin simply never
        // has the provider configured, exactly like the dormant entries above.
        // `check-hermes-tables.py` lane 4 is the drift gate.
        "meta-ai": HermesProviderOverlay(
            displayName: "Meta Model API",
            baseURL: "https://api.meta.ai/v1",
            authType: .apiKey,
            subscriptionGated: false,
            docURL: "https://developer.meta.com/ai/"
        ),
        "router": HermesProviderOverlay(
            displayName: "Ramp Router",
            baseURL: "https://api.router.com/v1",
            authType: .apiKey,
            subscriptionGated: false,
            docURL: "https://app.router.com/keys"
        ),
        "commandcode": HermesProviderOverlay(
            displayName: "CommandCode",
            baseURL: "https://api.commandcode.ai/provider/v1",
            authType: .apiKey,
            subscriptionGated: false,
            docURL: "https://commandcode.ai/"
        ),
        // Same account and the same COMMANDCODE_API_KEY as the row above; a
        // separate slug because the transport differs (Anthropic Messages vs
        // OpenAI chat) and Hermes registers it as its own profile.
        "commandcode-anthropic": HermesProviderOverlay(
            displayName: "CommandCode (Anthropic)",
            baseURL: "https://api.commandcode.ai/provider/v1",
            authType: .apiKey,
            subscriptionGated: false,
            docURL: "https://commandcode.ai/"
        ),
    ]

    /// `overlayOnlyProviders` entries for a provider Hermes REMOVED at a
    /// version floor — consulted only below that floor, so the picker and
    /// `overlayMetadata(for:)` keep offering the provider on a host that
    /// still runs it, and never on one that doesn't. Kept out of
    /// `overlayOnlyProviders` itself because that table is checked
    /// unconditionally against `providers.py` at Scarf's CURRENT target tag
    /// (`scripts/check-hermes-tables.py` lane 3), which no longer defines
    /// this provider at all.
    static let legacyOverlayOnlyProviders: [String: HermesProviderOverlay] = [
        // opencode-free: Hermes v2026.8.19 (v0.20.5) added the zero-auth
        // OpenCode tier as an overlay-only aggregator; removed at v0.21.4
        // (v2026.9.21) — see `HermesCapabilities.hasOpenCodeFreeProvider`.
        // Wire ID `opencode-free` matched HERMES_OVERLAYS verbatim (aliases
        // `free` / `opencode_free`, see `legacyProviderAliases`).
        // `keyless: true` mirrors the overlay flag: auth.py shipped a
        // deliberately empty `api_key_env_vars` because the tier was served
        // anonymously, so there was no credential to configure.
        "opencode-free": HermesProviderOverlay(
            displayName: "OpenCode Free",
            baseURL: "https://opencode.ai/zen/v1",
            authType: .apiKey,
            subscriptionGated: false,
            docURL: nil,
            keyless: true
        ),
    ]

    /// Provider-ID aliases — verbatim mirror of `ALIASES` in
    /// hermes_cli/providers.py (minus identity entries). Maps
    /// human-friendly / legacy names to canonical provider IDs, using
    /// models.dev IDs where possible. Used by `canonicalProviderID(_:)`
    /// so preflight checks compare what Hermes would actually resolve.
    /// Reconcile on every Hermes bump alongside the other tables here.
    public static let providerAliases: [String: String] = [
        // openrouter
        "openai": "openrouter",     // bare "openai" → route through aggregator
        // zai
        "glm": "zai",
        "z-ai": "zai",
        "z.ai": "zai",
        "zhipu": "zai",
        // xai
        "x-ai": "xai",
        "x.ai": "xai",
        "grok": "xai",
        "grok-oauth": "xai-oauth",
        "x-ai-oauth": "xai-oauth",
        "xai-grok-oauth": "xai-oauth",
        // nvidia
        "nim": "nvidia",
        "nvidia-nim": "nvidia",
        "build-nvidia": "nvidia",
        "nemotron": "nvidia",
        // kimi-for-coding (models.dev ID)
        "kimi": "kimi-for-coding",
        "kimi-coding": "kimi-for-coding",
        "kimi-coding-cn": "kimi-for-coding",
        "moonshot": "kimi-for-coding",
        // stepfun
        "step": "stepfun",
        "stepfun-coding-plan": "stepfun",
        // minimax-cn
        "minimax-china": "minimax-cn",
        "minimax_cn": "minimax-cn",
        // anthropic
        "claude": "anthropic",
        "claude-code": "anthropic",
        // github-copilot (models.dev ID)
        "copilot": "github-copilot",
        "github": "github-copilot",
        "github-copilot-acp": "copilot-acp",
        // opencode (models.dev ID for OpenCode Zen)
        "opencode-zen": "opencode",
        "zen": "opencode",
        // opencode-go
        "go": "opencode-go",
        "opencode-go-sub": "opencode-go",
        // openai-codex (v0.21.4 — `_ALIAS_GROUPS["openai-codex"] = ("chatgpt",
        // "chatgpt-codex")`, `hermes_cli/providers.py:122` @ v2026.9.21;
        // absent at v2026.9.14. Suppressed below that floor by
        // `canonicalProviderID` — see `HermesCapabilities.hasChatGPTCodexAliases`.
        "chatgpt": "openai-codex",
        "chatgpt-codex": "openai-codex",
        // kilo (models.dev ID for KiloCode)
        "kilocode": "kilo",
        "kilo-code": "kilo",
        "kilo-gateway": "kilo",
        // deepseek
        "deep-seek": "deepseek",
        // alibaba
        "dashscope": "alibaba",
        "aliyun": "alibaba",
        "qwen": "alibaba",
        "alibaba-cloud": "alibaba",
        "alibaba_coding": "alibaba-coding-plan",
        "alibaba-coding": "alibaba-coding-plan",
        "alibaba_coding_plan": "alibaba-coding-plan",
        // v0.18 removed google-gemini-cli (and its gemini-cli /
        // gemini-oauth aliases) in favor of the models.dev-backed
        // `vertex` provider (Google Vertex AI, OAuth2 SA/ADC). Vertex
        // needs no entry here: its aliases live in models.py's picker
        // table, not providers.py ALIASES, which this dict mirrors.
        // vercel (models.dev ID for AI Gateway)
        "ai-gateway": "vercel",
        "aigateway": "vercel",
        "vercel-ai-gateway": "vercel",
        // huggingface
        "hf": "huggingface",
        "hugging-face": "huggingface",
        "huggingface-hub": "huggingface",
        // novita
        "novita-ai": "novita",
        "novitaai": "novita",
        // xiaomi
        "mimo": "xiaomi",
        "xiaomi-mimo": "xiaomi",
        // tencent
        "tencent": "tencent-tokenhub",
        "tokenhub": "tencent-tokenhub",
        "tencent-cloud": "tencent-tokenhub",
        "tencentmaas": "tencent-tokenhub",
        "tokenplan": "tencent-tokenplan",
        "tencent-lkeap": "tencent-tokenplan",
        // bedrock
        "aws": "bedrock",
        "aws-bedrock": "bedrock",
        "amazon-bedrock": "bedrock",
        "amazon": "bedrock",
        // arcee
        "arcee-ai": "arcee",
        "arceeai": "arcee",
        // gmi
        "gmi-cloud": "gmi",
        "gmicloud": "gmi",
        // fireworks
        "fireworks-ai": "fireworks",
        "fw": "fireworks",
        // upstage
        "solar": "upstage",
        // Actual Computer
        "actual-computer": "actual",
        "actualcomputer": "actual",
        "aci": "actual",
        // Nebius Token Factory
        "nebius": "nebius-token-factory",
        "nebius-tokenfactory": "nebius-token-factory",
        "nebius-tf": "nebius-token-factory",
        "token-factory": "nebius-token-factory",
        "tokenfactory": "nebius-token-factory",
        // lmstudio
        "lm-studio": "lmstudio",
        "lm_studio": "lmstudio",
        // Local OpenAI-compatible servers → the generic `custom` provider
        // (`_ALIAS_GROUPS["custom"]`, providers.py:141 @ v0.22.5). Not
        // version-gated: before v0.21.6 providers.py grouped vllm/llama.cpp
        // under a `local` id, but that was never routable — auth.py sent
        // vllm/llamacpp to `custom` at every tag, and `local` reached
        // `custom` via the bundled custom plugin's aliases
        // (plugins/model-providers/custom/__init__.py:96 @ v2026.9.24). So
        // `custom` is what every host actually runs, and it keeps
        // `ModelPreflight.detectMismatch` from flagging the `provider: vllm`
        // configs Scarf itself writes.
        "ollama": "custom",  // bare "ollama" = local; use "ollama-cloud" for cloud
        "local": "custom",
        "vllm": "custom",
        "llamacpp": "custom",
        "llama.cpp": "custom",
        "llama-cpp": "custom",
    ]

    /// `providerAliases` entries mirroring Hermes ALIASES spellings that
    /// exist only BELOW a floor — the removed `opencode-free` aggregator
    /// (`free`, `opencode_free`; gone from `_ALIAS_GROUPS` at v0.21.4, see
    /// `HermesCapabilities.hasOpenCodeFreeProvider`). Consulted before
    /// `providerAliases` so a pre-0.21.4 host still resolves them exactly
    /// as it always has, and never consulted at or above the floor — the
    /// checker's mirror of `providers.py` at the CURRENT tag must not carry
    /// a provider Hermes no longer defines (`scripts/check-hermes-tables.py`
    /// lane 1), so these live here rather than in `providerAliases` itself.
    private static let legacyProviderAliases: [String: String] = [
        "free": "opencode-free",
        "opencode_free": "opencode-free",
    ]

    /// `providerAliases` keys that exist only AT OR ABOVE a floor — the new
    /// `chatgpt` / `chatgpt-codex` spellings for `openai-codex`
    /// (`HermesCapabilities.hasChatGPTCodexAliases`, floor v0.21.4). They
    /// stay IN `providerAliases` itself (Hermes's CURRENT tag defines them,
    /// so the checker requires the literal entry), but `canonicalProviderID`
    /// suppresses the resolution below the floor: a pre-0.21.4 host does
    /// not resolve either spelling either, so silently mapping it to
    /// `openai-codex` here would tell Scarf's diagnostics a broken
    /// `model.provider: chatgpt` config is fine when the host itself
    /// treats it as an unrecognized provider string.
    private static let floorGatedProviderAliasKeys: Set<String> = ["chatgpt", "chatgpt-codex"]

    /// Resolve aliases and normalize casing to a canonical provider ID —
    /// mirrors `normalize_provider` in hermes_cli/providers.py. Does not
    /// validate that the result names a known provider.
    ///
    /// `capabilities` defaults to `.empty` (undetected), which resolves
    /// exactly as this function always has for every existing unconditional
    /// caller: `hasOpenCodeFreeProvider` is true for `.empty` (so the
    /// removed provider's aliases still resolve — unchanged pre-0.21.4
    /// behavior), and `hasChatGPTCodexAliases` is false (so the new
    /// `chatgpt*` spellings are left unresolved — also unchanged, since
    /// they did not exist before this cycle). Pass the connected host's
    /// real capabilities to gate correctly once a version is known.
    public static func canonicalProviderID(
        _ name: String, capabilities: HermesCapabilities = .empty
    ) -> String {
        let key = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if capabilities.hasOpenCodeFreeProvider, let legacy = legacyProviderAliases[key] {
            return legacy
        }
        if let mapped = providerAliases[key] {
            if floorGatedProviderAliasKeys.contains(key), !capabilities.hasChatGPTCodexAliases {
                return key
            }
            return mapped
        }
        return key
    }

    /// Display-name overrides applied at `loadProviders()` time. Used
    /// when Hermes renames a provider's display string without changing
    /// the wire ID — `alibaba` → "Qwen Cloud" in v0.14 is the only
    /// entry today. Keys are the provider's wire ID; values are the
    /// preferred display name.
    ///
    /// **Why unconditional (no capability gate):** pre-v0.14 Hermes
    /// hosts still accept the `alibaba` provider ID, so showing
    /// "Qwen Cloud" cosmetically across all hosts matches what the
    /// world calls it (per the v0.14 release notes) and avoids the
    /// jarring "name changes when Hermes upgrades" UX. Mirror new
    /// entries to `hermes_cli/models.py`'s `ProviderEntry` table on
    /// Hermes version bumps so display drift stays minimal.
    public static let providerDisplayNameOverrides: [String: String] = [
        "alibaba": "Qwen Cloud",
        "upstage": "Upstage Solar",
    ]

    /// Whether a provider-picker search `query` finds this provider. Every
    /// word of the query must appear somewhere in the display name, the
    /// wire ID, or one of the provider's `providerAliases` spellings, so
    /// "openai codex", "codex" and "chatgpt" all find `openai-codex`
    /// ("ChatGPT or Codex Subscription"), and "claude" finds `anthropic`.
    /// Matching the whole query as one substring of the name or ID missed
    /// `openai-codex` for "openai codex" and steered users to `openai`
    /// (#158). The `openai` → `openrouter` alias is a routing rule, not a
    /// name for OpenRouter, so it is not searched.
    public static func providerMatchesSearch(
        _ query: String, providerID: String, providerName: String
    ) -> Bool {
        let words = query.lowercased().split(whereSeparator: { $0.isWhitespace })
        guard !words.isEmpty else { return true }
        let id = providerID.lowercased()
        var haystack = [providerName.lowercased(), id]
        haystack += providerAliases.filter { $0.value == id && $0.key != "openai" }.map(\.key)
        return words.allSatisfy { word in haystack.contains { $0.contains(word) } }
    }
}

/// Curated entry for the `image_gen.model` picker on the Auxiliary
/// tab. Hermes v0.13 honors a top-level `image_gen.model` key but the
/// models.dev catalog has no `image: true` tag, so we maintain a
/// short hand-curated allowlist keyed by display order. The picker
/// always allows free-form-typing too, so any provider's model ID
/// works regardless of whether it appears here.
public struct HermesImageGenModel: Sendable, Identifiable, Hashable {
    public let modelID: String
    public let display: String
    /// Hint at which provider serves this model — surfaced as a
    /// "Configure provider X first" advisory but never enforced.
    public let providerHint: String?
    public var id: String { modelID }

    public init(modelID: String, display: String, providerHint: String?) {
        self.modelID = modelID
        self.display = display
        self.providerHint = providerHint
    }
}

/// Scarf-side mirror of `HermesOverlay` from hermes-agent's
/// `hermes_cli/providers.py`. Describes a provider that isn't in the
/// models.dev catalog.
public struct HermesProviderOverlay: Sendable {
    public let displayName: String
    public let baseURL: String?
    public let authType: AuthType
    /// True for providers whose tool access is subscription-gated rather than
    /// BYO-API-key. Nous Portal is the only `true` entry today.
    public let subscriptionGated: Bool
    public let docURL: String?
    /// Mirrors `HermesOverlay.keyless` (hermes_cli/providers.py) — the
    /// provider is served anonymously, so no credential exists to
    /// configure and the API-key entry row must be suppressed.
    /// `opencode-free` is the only `true` entry today.
    public let keyless: Bool

    public init(
        displayName: String,
        baseURL: String?,
        authType: AuthType,
        subscriptionGated: Bool,
        docURL: String?,
        keyless: Bool = false
    ) {
        self.displayName = displayName
        self.baseURL = baseURL
        self.authType = authType
        self.subscriptionGated = subscriptionGated
        self.docURL = docURL
        self.keyless = keyless
    }

    public enum AuthType: String, Sendable {
        case apiKey
        case oauthDeviceCode
        case oauthExternal
        case externalProcess
        /// No credentials at all — the provider is a local virtual
        /// construct (e.g. `moa`, whose "models" are preset names).
        case virtual
    }
}
