import Testing
import Foundation
@testable import ScarfCore

/// Google left Hermes core at v1.0.0 (`hasGoogleLeftCore`) for the `google`
/// plugin (`hermes_cli/left_core_migration/rows.py:224-239` @ v1.0.0).
/// v0.23.6 must behave exactly as before; v1.0.0+ offers Google only when
/// `$HERMES_HOME/plugins/google` exists AND config.yaml enables it. The
/// Copilot row must answer as it always did on both.
@Suite struct HermesGooglePluginGatingTests {

    static let v0236 = HermesCapabilities.parse("Hermes Agent v0.23.6 (2026.9.24)")
    static let v100 = HermesCapabilities.parse("Hermes Agent v1.0.0 (2026.9.24)")

    /// The Google ids Scarf's routable table carries (the rest of
    /// `_GOOGLE_PROVIDERS` were never core-routable there).
    static let routableGoogleIDs = ["gemini", "google", "google-ai-studio", "google-gemini",
                                    "solstice", "solstice-oauth"]

    @Test func tableRows() {
        #expect(HermesLeftCorePlugin.all.map(\.pluginID) == ["github-copilot", "google"])
        #expect(HermesLeftCorePlugin.owning(" Gemini ") == .google)
        #expect(HermesLeftCorePlugin.owning("github") == .copilot)
        #expect(HermesLeftCorePlugin.owning("anthropic") == nil)
        #expect(HermesLeftCorePlugin.copilot.providerIDs == HermesCopilotPlugin.providerIDs)
        #expect(HermesLeftCorePlugin.copilot.pluginID == HermesCopilotPlugin.pluginID)
    }

    @Test(arguments: routableGoogleIDs)
    func routableTableGating(id: String) {
        // v0.23.6: plain core, whatever is installed.
        #expect(HermesRoutableProviders.isRoutable(id, capabilities: Self.v0236) == true)
        #expect(HermesRoutableProviders.isRoutable(id, capabilities: Self.v0236, pluginsInstalled: [.google]) == true)
        // v1.0.0: only with the `google` plugin; Copilot's plugin doesn't count.
        #expect(HermesRoutableProviders.isRoutable(id, capabilities: Self.v100) == false)
        #expect(HermesRoutableProviders.isRoutable(id, capabilities: Self.v100, pluginsInstalled: [.copilot]) == false)
        #expect(HermesRoutableProviders.isRoutable(id, capabilities: Self.v100, pluginsInstalled: [.google]) == true)
    }

    @Test(arguments: Array(HermesCopilotPlugin.providerIDs))
    func copilotAnswersUnchangedAtV100(id: String) {
        #expect(HermesRoutableProviders.isRoutable(id, capabilities: Self.v100) == false)
        #expect(HermesRoutableProviders.isRoutable(id, capabilities: Self.v100, pluginsInstalled: [.google]) == false)
        #expect(HermesRoutableProviders.isRoutable(id, capabilities: Self.v100, pluginsInstalled: [.copilot]) == true)
        #expect(HermesCopilotPlugin.needsPlugin(id, capabilities: Self.v100, pluginInstalled: false))
        #expect(!HermesCopilotPlugin.needsPlugin(id, capabilities: Self.v100, pluginInstalled: true))
    }

    @Test func preflightAndPluginNote() {
        #expect(!ModelPreflight.isUnroutable("gemini", customProviders: .none, capabilities: Self.v0236))
        #expect(ModelPreflight.isUnroutable("gemini", customProviders: .none, capabilities: Self.v100))
        #expect(!ModelPreflight.isUnroutable("gemini", customProviders: .none, capabilities: Self.v100,
                                             pluginsInstalled: [.google]))
        let google = HermesLeftCorePlugin.google
        #expect(google.needsPlugin("google-ai-ultra", capabilities: Self.v100, pluginInstalled: false))
        #expect(!google.needsPlugin("google-ai-ultra", capabilities: Self.v100, pluginInstalled: true))
        #expect(!google.needsPlugin("gemini", capabilities: Self.v0236, pluginInstalled: false))
        #expect(!google.needsPlugin("copilot", capabilities: Self.v100, pluginInstalled: false))
        // v0.23.6: Copilot has already left core, Google has not.
        #expect(HermesLeftCorePlugin.missing(capabilities: Self.v0236, installed: []) == [.copilot])
        #expect(HermesLeftCorePlugin.missing(capabilities: .empty, installed: []).isEmpty)
        #expect(HermesLeftCorePlugin.missing(capabilities: Self.v100, installed: [.copilot]) == [.google])
    }

    @Test func credentialsGating() {
        for key in ["GEMINI_API_KEY", "GOOGLE_API_KEY"] {
            let env = [key: "x"]
            #expect(HermesProviderCredentials.environmentHasProviderKey(env, provider: "gemini"))
            #expect(!HermesProviderCredentials.environmentHasProviderKey(env, provider: "gemini",
                                                                        missingPlugins: [.google]))
            #expect(HermesProviderCredentials.environmentHasProviderKey(env, provider: "gemini",
                                                                       missingPlugins: [.copilot]))
            #expect(!HermesProviderCredentials.dotEnvHasProviderKey("\(key)=x\n", missingPlugins: [.google]))
        }
        // A missing Google plugin leaves Copilot's tokens alone.
        #expect(HermesProviderCredentials.environmentHasProviderKey(
            ["GITHUB_TOKEN": "x"], provider: "copilot", missingPlugins: [.google]))
    }

    @Test func acpOAuthHintGating() {
        let msg = "401 Unauthorized from gemini"
        #expect(ACPErrorHint.classify(errorMessage: msg, stderrTail: "")?.oauthProvider == "gemini")
        #expect(ACPErrorHint.classify(errorMessage: msg, stderrTail: "", missingPlugins: [.google])?.oauthProvider != "gemini")
        #expect(ACPErrorHint.classify(errorMessage: msg, stderrTail: "", missingPlugins: [.copilot])?.oauthProvider == "gemini")
    }

    /// The roster: models.dev `google`, gated on `plugins/google` next to the cache.
    @Test(arguments: [("v0.23.6", false, true), ("v0.23.6", true, true),
                      ("v1.0.0", false, false), ("v1.0.0", true, true)])
    func rosterGating(tag: String, pluginPresent: Bool, expectGoogle: Bool) throws {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("scarf-google-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let cache = home.appendingPathComponent("models_dev_cache.json")
        try Data(#"{"google":{"id":"google","name":"Google","models":{}},"anthropic":{"id":"anthropic","name":"Anthropic","models":{}}}"#.utf8)
            .write(to: cache)
        if pluginPresent {
            try FileManager.default.createDirectory(
                at: home.appendingPathComponent("plugins/google"), withIntermediateDirectories: true)
            try "plugins:\n  enabled:\n  - google\n"
                .write(to: home.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
        }
        let caps = tag == "v0.23.6" ? Self.v0236 : Self.v100
        let ids = Set(ModelCatalogService(path: cache.path).loadProviders(capabilities: caps).map(\.providerID))
        #expect(ids.contains("anthropic"))
        #expect(ids.contains("google") == expectGoogle)
    }

    /// Probes are kept per plugin: finding `google` says nothing about Copilot.
    @Test func knownOfferedIsPerPlugin() throws {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("scarf-google-known-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let ctx = ServerContext.local(home: home)
        let google = HermesLeftCorePlugin.google
        #expect(google.knownOffered(context: ctx, capabilities: Self.v0236))
        // Unprobed: Google is a default plugin on v1.0.0, so assumed present;
        // Copilot is opt-in, so assumed absent.
        #expect(google.knownOffered(context: ctx, capabilities: Self.v100))
        #expect(!HermesCopilotPlugin.knownOffered(context: ctx, capabilities: Self.v100))
        #expect(!google.isInstalled(context: ctx, capabilities: Self.v0236))   // still core: no probe
        // A probe that finds it missing overrides the assumption.
        #expect(!google.isInstalled(context: ctx, capabilities: Self.v100))
        #expect(!google.knownOffered(context: ctx, capabilities: Self.v100))
        try FileManager.default.createDirectory(
            at: home.appendingPathComponent("plugins/google"), withIntermediateDirectories: true)
        try "plugins:\n  enabled:\n  - google\n"
            .write(to: home.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
        #expect(HermesLeftCorePlugin.installed(context: ctx, capabilities: Self.v100) == [.google])
        #expect(google.knownOffered(context: ctx, capabilities: Self.v100))
        #expect(!HermesCopilotPlugin.knownOffered(context: ctx, capabilities: Self.v100))
    }

    /// The `plugins:` block exactly as a fresh Hermes v1.0.0 install writes it
    /// (read off a real host, 2026-12-09): comments and `clone_timeout_seconds`
    /// sit above `enabled:`, and Google is one of four default plugins.
    @Test func realV100ConfigShapeCountsGoogleAsInstalled() throws {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("scarf-google-real-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: home.appendingPathComponent("plugins/google"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        try """
            plugins:
              # Deadline for each Git clone, fetch or checkout during plugin install. Default: 300
              # seconds. Subdirectory installs download only that folder.
              # Raise this for large repositories or slow connections. Maximum: 3600.
              clone_timeout_seconds: 300

              enabled:
                - google
                - hermes-mobile-app-connector
                - qqbot
                - weixin
              disabled: []
            model:
              default: gemini-2.5-pro
            """.write(to: home.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
        let ctx = ServerContext.local(home: home)
        #expect(HermesLeftCorePlugin.google.isInstalled(context: ctx, capabilities: Self.v100))
        #expect(!HermesLeftCorePlugin.copilot.isInstalled(context: ctx, capabilities: Self.v100))
    }
}
