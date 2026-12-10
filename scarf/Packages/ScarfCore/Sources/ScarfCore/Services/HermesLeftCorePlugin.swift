import Foundation
#if canImport(os)
import os
#endif

/// A model provider that LEFT Hermes core for a catalog plugin, one row per
/// plugin: GitHub Copilot (``copilot``) and Google (``google``).
///
/// On a host where a row has left core, core no longer routes its ids: the
/// provider only exists when the plugin is installed under the home, which
/// Hermes itself checks as `(home / "plugins" / plugin).is_dir()`
/// (`plugin_present`, `hermes_cli/left_core_migration/homes.py:176-178` @
/// v1.0.0). Scarf mirrors that check through the window's transport
/// (``isInstalled(context:capabilities:)``) and offers the row's providers
/// only when it passes.
///
/// On every older host (and an undetected one) ``isOffered(capabilities:pluginInstalled:)``
/// is `true`, so the tables behave exactly as before (charter C1).
public struct HermesLeftCorePlugin: Hashable, Sendable {
    /// The catalog plugin's name, which is also its directory under
    /// `$HERMES_HOME/plugins/` and the id ``PluginRequiredNote`` installs.
    public let pluginID: String
    /// User-facing provider name for ``PluginRequiredNote``.
    public let label: String
    /// Every provider id (and alias) core handed to the plugin.
    public let providerIDs: Set<String>
    /// Credential env vars only this provider read in core.
    public let envVars: Set<String>
    /// What to assume before any probe of the host has run. Copilot is
    /// opt-in, so absent; Google is a default plugin on v1.0.0
    /// (`plugin-catalog/google.yaml:9`), so present.
    let installedByDefault: Bool
    let leftCore: @Sendable (HermesCapabilities) -> Bool

    /// GitHub Copilot, out of core from v0.22.6 (``HermesCapabilities/hasCopilotLeftCore``)
    /// for `plugin-catalog/github-copilot.yaml`. Ids: `_COPILOT_API` and
    /// `_COPILOT_ACP` (`hermes_cli/left_core_migration.py:339-340` @ v0.23.0);
    /// env vars only Copilot read (`left_core_migration.py:353-358`).
    public static let copilot = HermesLeftCorePlugin(
        pluginID: "github-copilot", label: "GitHub Copilot",
        providerIDs: ["copilot", "github-copilot", "github-models", "github-model", "github",
                      "copilot-acp", "github-copilot-acp", "copilot-acp-agent"],
        envVars: ["COPILOT_GITHUB_TOKEN", "GH_TOKEN", "GITHUB_TOKEN"],
        installedByDefault: false,
        leftCore: { $0.hasCopilotLeftCore })

    /// Google (Gemini and Google AI Ultra), out of core from v1.0.0
    /// (``HermesCapabilities/hasGoogleLeftCore``): the `LEFT_CORE` row
    /// `hermes_cli/left_core_migration/rows.py:224-239` @ v1.0.0. Ids:
    /// `_GOOGLE_PROVIDERS` (`left_core_migration/provider_use.py:124-127`);
    /// env vars: the API keys in the row's `private_env` (`rows.py:237`).
    /// `plugin-catalog/google.yaml:9` (`default: ">=1.0.0"`) makes it a
    /// default plugin there, so it is normally installed; the note covers a
    /// home where it is not (removed, disabled, or the install never ran).
    public static let google = HermesLeftCorePlugin(
        pluginID: "google", label: "Google Gemini",
        providerIDs: ["gemini", "google", "google-gemini", "google-ai-studio",
                      "google-ai-ultra", "google-account", "solstice", "solstice-oauth"],
        envVars: ["GOOGLE_API_KEY", "GEMINI_API_KEY"],
        installedByDefault: true,
        leftCore: { $0.hasGoogleLeftCore })

    public static let all: [HermesLeftCorePlugin] = [.copilot, .google]

    public static func == (lhs: Self, rhs: Self) -> Bool { lhs.pluginID == rhs.pluginID }
    public func hash(into hasher: inout Hasher) { hasher.combine(pluginID) }

    /// The row owning any spelling of `providerID` (trimmed, case-insensitive).
    public static func owning(_ providerID: String?) -> HermesLeftCorePlugin? {
        guard let id = providerID?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !id.isEmpty else { return nil }
        return all.first { $0.providerIDs.contains(id) }
    }

    /// True for any spelling of one of this row's provider ids.
    public func owns(_ providerID: String?) -> Bool { Self.owning(providerID) == self }

    /// Whether this row's providers may be offered on this host.
    public func isOffered(capabilities: HermesCapabilities, pluginInstalled: Bool) -> Bool {
        !leftCore(capabilities) || pluginInstalled
    }

    /// Whether `providerID` is one of this row's ids this host can't route
    /// because the plugin is missing — the case that shows ``PluginRequiredNote``.
    public func needsPlugin(
        _ providerID: String?, capabilities: HermesCapabilities, pluginInstalled: Bool
    ) -> Bool {
        owns(providerID) && !isOffered(capabilities: capabilities, pluginInstalled: pluginInstalled)
    }

    /// The rows whose providers this host can't offer, given which plugins are installed.
    public static func missing(
        capabilities: HermesCapabilities, installed: Set<HermesLeftCorePlugin>
    ) -> Set<HermesLeftCorePlugin> {
        Set(all.filter { !$0.isOffered(capabilities: capabilities, pluginInstalled: installed.contains($0)) })
    }

    /// Whether any row has left core on this host (a probe is worth making).
    public static func anyLeftCore(_ capabilities: HermesCapabilities) -> Bool {
        all.contains { $0.leftCore(capabilities) }
    }

    /// `plugin_present(<plugin>, home)` through the window's transport.
    /// Synchronous transport I/O (an `ssh` stat on a remote host): call it off
    /// the main actor. Returns `false` without any I/O on hosts where the row
    /// is still core — the answer is irrelevant there.
    public nonisolated func isInstalled(
        context: ServerContext, capabilities: HermesCapabilities
    ) -> Bool {
        guard leftCore(capabilities) else { return false }
        let installed = isInstalled(pluginsDir: context.paths.pluginsDir, transport: context.makeTransport())
        record(installed, for: context)
        return installed
    }

    /// ``isInstalled(context:capabilities:)`` for every row.
    public nonisolated static func installed(
        context: ServerContext, capabilities: HermesCapabilities
    ) -> Set<HermesLeftCorePlugin> {
        Set(all.filter { $0.isInstalled(context: context, capabilities: capabilities) })
    }

    /// ``isInstalled(pluginsDir:transport:)`` for every row that left core
    /// on this host, for callers that already hold a transport.
    public nonisolated static func installed(
        pluginsDir: String, transport: any ServerTransport, capabilities: HermesCapabilities
    ) -> Set<HermesLeftCorePlugin> {
        Set(all.filter { $0.leftCore(capabilities) && $0.isInstalled(pluginsDir: pluginsDir, transport: transport) })
    }

    /// Last probe result per plugin and connection (``HermesVersionCache/key(for:)``),
    /// so callers that must not do I/O (error-hint classification) reuse it.
    #if canImport(os)
    private static let lastProbe = OSAllocatedUnfairLock<[String: Bool]>(initialState: [:])
    #endif

    private func probeKey(_ context: ServerContext) -> String {
        pluginID + "\u{0}" + HermesVersionCache.key(for: context)
    }

    func record(_ installed: Bool, for context: ServerContext) {
        #if canImport(os)
        let key = probeKey(context)
        Self.lastProbe.withLock { $0[key] = installed }
        #endif
    }

    /// Whether this row is offered for `context`, from what is already known —
    /// no I/O. True on hosts where it is still core (and undetected ones),
    /// so they behave as before; on a left-core host it is the last
    /// ``isInstalled(context:capabilities:)`` result, and ``installedByDefault``
    /// until one ran.
    public func knownOffered(context: ServerContext, capabilities: HermesCapabilities) -> Bool {
        guard leftCore(capabilities) else { return true }
        #if canImport(os)
        let key = probeKey(context)
        return Self.lastProbe.withLock { $0[key] } ?? installedByDefault
        #else
        return installedByDefault
        #endif
    }

    /// The rows not ``knownOffered(context:capabilities:)``, with this
    /// process's cached `hermes --version` result (``HermesVersionCache/cached(for:)``,
    /// a lock read); an unprobed host counts as undetected.
    public static func knownMissing(context: ServerContext) -> Set<HermesLeftCorePlugin> {
        let capabilities = HermesVersionCache.shared.cached(for: context) ?? .empty
        return Set(all.filter { !$0.knownOffered(context: context, capabilities: capabilities) })
    }

    /// Installed AND loadable, for callers that already hold a transport.
    ///
    /// The directory alone is not enough: `plugin_present` is only Hermes's
    /// migration-notice check ("enabled or not"). Routing needs the plugin
    /// LOADED, and the loader is opt-in — it skips a plugin in
    /// `plugins.disabled` or missing from `plugins.enabled`
    /// (`hermes_cli/plugins.py:1337-1349` @ v0.23.0). `plugins install` asks
    /// "Enable now? [y/N]" (`plugins_cmd_install.py:628`), so installed but
    /// not enabled is an ordinary state. Same rule as
    /// `HermesPluginDirectoryScanner` / `PluginsViewModel.isPluginReady`.
    /// `config.yaml` is the home's, i.e. the parent of `pluginsDir`.
    public nonisolated func isInstalled(pluginsDir: String, transport: any ServerTransport) -> Bool {
        guard transport.stat(pluginsDir + "/" + pluginID)?.isDirectory == true else { return false }
        let configPath = (pluginsDir as NSString).deletingLastPathComponent + "/config.yaml"
        let yaml = (try? transport.readFile(configPath)).map { String(decoding: $0, as: UTF8.self) } ?? ""
        let lists = HermesPluginList.parseConfigActivationLists(yaml)
        return HermesPluginList.status(name: pluginID, enabled: lists.enabled, disabled: lists.disabled) == .enabled
    }
}

/// The ``HermesLeftCorePlugin/copilot`` row under its original name.
public enum HermesCopilotPlugin {
    public static var pluginID: String { HermesLeftCorePlugin.copilot.pluginID }
    public static var providerIDs: Set<String> { HermesLeftCorePlugin.copilot.providerIDs }

    public static func needsPlugin(
        _ providerID: String?, capabilities: HermesCapabilities, pluginInstalled: Bool
    ) -> Bool {
        HermesLeftCorePlugin.copilot.needsPlugin(providerID, capabilities: capabilities, pluginInstalled: pluginInstalled)
    }

    public nonisolated static func isInstalled(context: ServerContext, capabilities: HermesCapabilities) -> Bool {
        HermesLeftCorePlugin.copilot.isInstalled(context: context, capabilities: capabilities)
    }

    public static func knownOffered(context: ServerContext, capabilities: HermesCapabilities) -> Bool {
        HermesLeftCorePlugin.copilot.knownOffered(context: context, capabilities: capabilities)
    }
}
