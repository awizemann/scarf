import Foundation

/// A plugin's activation state as Hermes itself reports it.
///
/// Verified against `hermes_cli/plugins_cmd.py::_plugin_status` at
/// **v2026.9.7** (v0.21.1) — the CLI reports exactly three states, derived
/// from the `plugins.enabled` / `plugins.disabled` **lists in
/// config.yaml**. There is no `.disabled` marker file anywhere in the
/// Hermes tree; Scarf used to invent one.
///
/// Verbatim at `:1290-1293`:
///
/// ```python
/// def _plugin_status(name: str, enabled: set, disabled: set, key: str = "") -> str:
///     """User-facing activation state for a plugin name or key."""
///     names = {name, key}
///     return "disabled" if names & disabled else "enabled" if names & enabled else "not enabled"
/// ```
///
/// (The three-branch `if` chain this comment used to quote was the
/// v2026.8.31 shape; the set-intersection ternary above replaced it with
/// no change in behaviour or in the three strings — but a paraphrase
/// presented as a quote is exactly what C2 forbids.)
///
/// `notEnabled` is a real, distinct state: the plugin is installed on
/// disk but absent from both lists, so the runtime never loads it.
/// Collapsing it into "enabled" (which the directory walk did) told the
/// user a plugin was live when it was inert.
public enum HermesPluginActivation: String, Sendable, Equatable, CaseIterable {
    case enabled
    case disabled
    /// Installed but in neither list — Hermes prints `not enabled`.
    case notEnabled
    /// Enabled in config.yaml, but its manifest doesn't parse, so the runtime
    /// can't load it. v1.0.8 prints `invalid manifest`
    /// (`hermes_cli/plugins_cmd_listing.py:101-102`); older hosts never do.
    case invalidManifest

    /// Maps the CLI's exact status strings. Unknown values fall back to
    /// `notEnabled` (fail closed: never claim a plugin is live).
    public static func from(cliStatus: String) -> HermesPluginActivation {
        switch cliStatus.trimmingCharacters(in: .whitespaces).lowercased() {
        case "enabled": return .enabled
        case "disabled": return .disabled
        case "invalid manifest": return .invalidManifest
        default: return .notEnabled
        }
    }

    /// True only for the state where the plugin actually loads.
    public var isActive: Bool { self == .enabled }

    /// True when config.yaml enables the plugin, whether or not it loads.
    public var isEnabledInConfig: Bool { self == .enabled || self == .invalidManifest }
}

/// One row of `hermes plugins list --json`.
///
/// Schema verified against `plugins_cmd.py::cmd_list` at v2026.9.7
/// (`:1324-1331`) —
/// the payload is a top-level JSON **array** of objects with exactly
/// these five string keys:
///
/// ```python
/// rows = [
///     (name, _plugin_status(name, enabled, disabled, key=key), str(version), description, source)
///     for name, version, description, source, _dir, key in entries
/// ]
/// if getattr(args, "json", False):
///     keys = ("name", "status", "version", "description", "source")
///     print(json.dumps([dict(zip(keys, row)) for row in rows], indent=2))
/// ```
///
/// `version` is `str(version)` CLI-side, so it is always a JSON string
/// even when the manifest carried a number.
public struct HermesPluginListEntry: Sendable, Equatable, Identifiable, Decodable {
    public var id: String { name }
    public let name: String
    public let status: HermesPluginActivation
    public let version: String
    public let description: String
    public let source: String
    /// The catalog kill-list reason when this installed plugin was removed
    /// from the plugin catalog, else nil. `removed` is the sixth key of
    /// `cmd_list`'s JSON row (`hermes_cli/plugins_cmd_listing.py:69` @ v0.21.6
    /// through v0.23.0), `null` when not removed (`plugins_cmd_catalog.py:
    /// 257-269` @ v0.23.0). Absent on older hosts. Decoded only — not yet
    /// rendered (C1: it predates v0.23.0, so showing it would change the
    /// row on every v0.21.6+ host).
    public let removed: String?

    public init(name: String, status: HermesPluginActivation, version: String, description: String, source: String, removed: String? = nil) {
        self.name = name
        self.status = status
        self.version = version
        self.description = description
        self.source = source
        self.removed = removed
    }

    /// Unknown keys are ignored: a keyed container only reads these.
    private enum CodingKeys: String, CodingKey {
        case name, status, version, description, source, removed
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        status = HermesPluginActivation.from(cliStatus: try c.decodeIfPresent(String.self, forKey: .status) ?? "")
        version = (try? c.decodeIfPresent(String.self, forKey: .version)) .flatMap { $0 } ?? ""
        description = (try? c.decodeIfPresent(String.self, forKey: .description)).flatMap { $0 } ?? ""
        source = (try? c.decodeIfPresent(String.self, forKey: .source)).flatMap { $0 } ?? ""
        removed = (try? c.decodeIfPresent(String.self, forKey: .removed)).flatMap { $0 }
    }
}

/// Readers for plugin activation state.
///
/// Two paths, because `--json` has a version floor:
///
/// * **v0.16.0+** — `hermes plugins list --json`. Verified: the flag is
///   absent from the `plugins list` parser at v2026.5.29.2 (v0.15.2) and
///   present at v2026.6.5 (v0.16.0), so pre-v0.16 hosts fail the whole
///   command at argparse time. Gate on
///   `HermesCapabilities.hasPluginsListJSON`.
/// * **below that** — read the same two lists straight out of
///   config.yaml. That is byte-identical to what `_plugin_status` does,
///   so both paths agree; only the transport differs.
public enum HermesPluginList {

    /// Decodes `hermes plugins list --json` stdout.
    ///
    /// Returns `nil` (not `[]`) when the payload is unparseable, so the
    /// caller can distinguish "host really has no plugins" from "we did
    /// not understand the output" and fall back instead of rendering an
    /// empty list as fact.
    public static func parseJSON(_ output: String) -> [HermesPluginListEntry]? {
        // Rich/`hermes` can print banners before the payload on some
        // hosts; scan for the first `[` that begins a decodable array.
        guard let start = output.firstIndex(of: "[") else { return nil }
        let candidate = String(output[start...])
        guard let data = candidate.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode([HermesPluginListEntry].self, from: data)
    }

    /// Extracts `plugins.enabled` / `plugins.disabled` from config.yaml.
    ///
    /// Hermes writes both as block sequences under a `plugins:` mapping
    /// (`_save_enabled_set` / `_save_disabled_set` assign a sorted list
    /// and round-trip through the YAML dumper), e.g.
    ///
    /// ```yaml
    /// plugins:
    ///   enabled:
    ///   - chrome-profiles
    ///   disabled:
    ///     - noisy-plugin
    /// ```
    ///
    /// Flow sequences (`enabled: [a, b]`) are accepted too, because a
    /// hand-edited config.yaml may use them.
    public static func parseConfigActivationLists(_ yaml: String) -> (enabled: Set<String>, disabled: Set<String>) {
        var enabled: Set<String> = []
        var disabled: Set<String> = []

        var inPlugins = false
        /// Which list we are currently collecting items into.
        var currentKey: String?
        /// Indentation of the `enabled:` / `disabled:` key, so a deeper
        /// unrelated mapping cannot silently continue the sequence.
        var keyIndent = 0

        func indent(of line: Substring) -> Int {
            line.prefix(while: { $0 == " " }).count
        }

        for rawLine in yaml.components(separatedBy: "\n") {
            let line = Substring(rawLine)
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            let col = indent(of: line)

            if col == 0 {
                inPlugins = (trimmed == "plugins:")
                currentKey = nil
                continue
            }
            guard inPlugins else { continue }

            // A sequence item belonging to the list we are collecting.
            if trimmed.hasPrefix("-"), let key = currentKey, col > keyIndent - 1 {
                let item = scalar(String(trimmed.dropFirst()))
                guard !item.isEmpty else { continue }
                if key == "enabled" { enabled.insert(item) } else { disabled.insert(item) }
                continue
            }

            // A new key inside `plugins:`.
            currentKey = nil
            for key in ["enabled", "disabled"] where trimmed.hasPrefix(key + ":") {
                let rest = String(trimmed.dropFirst(key.count + 1)).trimmingCharacters(in: .whitespaces)
                keyIndent = col
                if rest.isEmpty {
                    currentKey = key            // block sequence follows
                } else if rest.hasPrefix("[") {
                    let inner = rest.dropFirst().prefix(while: { $0 != "]" })
                    let items = inner.split(separator: ",").map { scalar(String($0)) }.filter { !$0.isEmpty }
                    if key == "enabled" { enabled.formUnion(items) } else { disabled.formUnion(items) }
                }
                break
            }
        }
        return (enabled, disabled)
    }

    /// Resolves one plugin's state exactly as `_plugin_status` does,
    /// including the registry `key` alias (`observability/langfuse`)
    /// that `_discover_all_plugins` emits alongside the bare name.
    public static func status(
        name: String,
        key: String = "",
        enabled: Set<String>,
        disabled: Set<String>
    ) -> HermesPluginActivation {
        if disabled.contains(name) || (!key.isEmpty && disabled.contains(key)) { return .disabled }
        if enabled.contains(name) || (!key.isEmpty && enabled.contains(key)) { return .enabled }
        return .notEnabled
    }

    private static func scalar(_ raw: String) -> String {
        var value = raw.trimmingCharacters(in: .whitespaces)
        if let hash = value.firstIndex(of: "#"), value.first != "#" {
            // Trailing comment — only when preceded by whitespace, so a
            // plugin name containing '#' is not truncated.
            let before = value.index(before: hash)
            if value[before] == " " { value = String(value[..<hash]).trimmingCharacters(in: .whitespaces) }
        }
        if value.count >= 2, let f = value.first, let l = value.last, f == l, f == "\"" || f == "'" {
            value = String(value.dropFirst().dropLast())
        }
        return value
    }
}

/// Outcome of `hermes plugins install`.
///
/// The CLI `sys.exit(1)`s on a blocked scan or a resolve failure, so a
/// nonzero exit is trustworthy — but a **zero** exit says nothing about
/// whether the plugin ended up enabled. `cmd_install` prints one of two
/// mutually exclusive lines, and Scarf reported "Installed" for both.
public struct HermesPluginInstallOutcome: Sendable, Equatable {
    /// True when the CLI confirmed `Plugin <name> enabled.` **and** no
    /// config-write refusal was printed alongside it — see
    /// ``configWriteRefusal``, which is why the line alone is not enough.
    public let enabled: Bool
    /// True when it printed `Plugin installed but not enabled.`
    public let installedDisabled: Bool
    /// `requires_env` names the plugin declared but that are unset in
    /// `~/.hermes/.env` — the CLI prints these and Scarf swallowed them.
    public let missingEnvVars: [String]
    /// True when the CLI emitted its `hermes gateway restart` reminder.
    public let needsGatewayRestart: Bool
    /// True when `_run_capability_consent`'s non-TTY arm fired
    /// (`plugins_cmd.py:1092-1098`) — the plugin is installed but every
    /// capability it declared stayed UNGRANTED. `cmd_install` (:764) discards
    /// the `bool` that says so, so the line it printed is the only signal.
    /// First possible at v2026.8.13 (where the consent call arrives); an
    /// older host never prints it, so this is always `false` there.
    public let capabilitiesNotGranted: Bool
    /// The plugin's `after-install.md` (or default confirmation) and any
    /// dependency notes, verbatim, for display.
    public let notes: String
    /// The refusal line `install --enable` printed when Hermes declined to
    /// write the enable into config.yaml — `nil` when nothing was refused.
    ///
    /// **P47 / round-5 decision 1: `plugins install --enable` is a sixth
    /// `save_config` door.** `cmd_install` (`plugins_cmd.py:702`) calls
    /// `_set_plugin_enabled` (`:754`) → `_write_config_value` (`:115-120`) →
    /// `save_config`, whose managed arm prints
    /// `Cannot save configuration: …` and bare-`return`s
    /// (`hermes_cli/config.py:2315-2318` @ `v2026.9.7`) — and `:755` then
    /// prints `✓ Plugin <name> enabled.` regardless, at exit 0. The Plugins
    /// pane now renders read-only on a host whose `.managed` marker Scarf can
    /// see; this field is the FALLTHROUGH for the env-var-only
    /// (`HERMES_MANAGED`) managed host, which the marker probe cannot detect
    /// (see ``HermesManagedInstall``).
    ///
    /// Matched with ``HermesCLIMarkers/managedRefusalAnchored`` — anchored at
    /// column 0 after glyph-stripping, never as a bare substring, because
    /// `cmd_install` echoes text Hermes does not author at column 0: the
    /// `[dim]` community-index lines carry the entry's own `ref` and
    /// `install_identifier` straight through (`:694-697`). The plugin's
    /// `after-install.md` is NOT that hazard — `_display_after_install`
    /// (`:391-404`) renders it inside a rich `Panel`, so every line of it
    /// arrives behind a `│` and could never anchor (P47b review, finding 4).
    public let configWriteRefusal: String?
    /// Why `install --enable` left the plugin installed but disabled, from
    /// `✗ Cannot enable <name>: <reason>` — `nil` when nothing was refused.
    ///
    /// v0.21.6+: a plugin that declares Python dependencies needs consent
    /// before they enter the shared environment, and with no terminal
    /// `_consent_python_deps` refuses (`hermes_cli/plugins_cmd_install.py:145-150`
    /// @ v0.21.6 and v0.22.5); `cmd_install` then prints this line, keeps the
    /// plugin installed but disabled, and exits 0 (`:631-639` @ v0.21.6,
    /// `:675-683` @ v0.22.5). `git grep "Cannot enable" v2026.9.24 --
    /// hermes_cli/` finds no plugins line, so an older host never sets it.
    public let enableRefusal: String?
    /// The `<name>` of that same line — the INSTALLED plugin name
    /// (`installed_name`, `plugins_cmd_install.py:676` @ v0.22.5), which is
    /// what `plugins enable` takes; the install identifier may be a URL.
    public let enableRefusedPlugin: String?
    /// The installed plugin is a memory provider left unselected:
    /// `_select_memory_provider(select=False)` prints `Memory provider
    /// installed but not active. Run \`hermes memory setup\` …`
    /// (`plugins_cmd_install.py:729-730` @ v0.22.5, `:682-683` @ v0.21.6).
    /// `cmd_install` takes that arm for every memory provider whose enable
    /// did not happen (`:689-690`), so it tells the two follow-ups apart.
    public let memoryProviderNotActive: Bool
    public static let memoryProviderNotActiveMarker = "Memory provider installed but not active."

    /// `_ConsentRefusal("dependency install skipped (non-interactive)", …)`
    /// (`plugins_cmd_install.py:150` @ v0.21.6 and v0.22.5) — the refusal an
    /// explicit `--yes-deps` answers. A user's "no" (`dependency install
    /// declined`, `:156`) or a bad declaration is not this one.
    public static let nonInteractiveDepsRefusal = "dependency install skipped (non-interactive)"

    /// The enable was refused ONLY for want of dependency consent, so
    /// `hermes plugins enable <name>` — Hermes's own next step
    /// (`plugins_cmd_install.py:148`) — is the fix.
    public var needsDependencyConsent: Bool { enableRefusal == Self.nonInteractiveDepsRefusal }

    public init(
        enabled: Bool,
        installedDisabled: Bool,
        missingEnvVars: [String],
        needsGatewayRestart: Bool,
        notes: String,
        capabilitiesNotGranted: Bool = false,
        configWriteRefusal: String? = nil,
        enableRefusal: String? = nil,
        enableRefusedPlugin: String? = nil,
        memoryProviderNotActive: Bool = false
    ) {
        self.memoryProviderNotActive = memoryProviderNotActive
        self.enabled = enabled
        self.installedDisabled = installedDisabled
        self.missingEnvVars = missingEnvVars
        self.needsGatewayRestart = needsGatewayRestart
        self.notes = notes
        self.capabilitiesNotGranted = capabilitiesNotGranted
        self.configWriteRefusal = configWriteRefusal
        self.enableRefusal = enableRefusal
        self.enableRefusedPlugin = enableRefusedPlugin
    }

    /// Parses `hermes plugins install` stdout.
    ///
    /// Sentinels verified in `plugins_cmd.py::cmd_install` at v2026.8.31:
    /// `✓ Plugin <name> enabled.` / `Plugin installed but not enabled.` /
    /// `Restart the gateway for the plugin to take effect:`. Rich strips
    /// its own markup before printing, so the tags never reach stdout,
    /// but the ✓/glyph prefix and indentation both vary — match on the
    /// stable substrings only.
    public static func parse(_ output: String) -> HermesPluginInstallOutcome {
        let lower = output.lowercased()
        let printedEnabled = lower.contains("] enabled.")
            || lower.range(of: "plugin .* enabled\\.", options: .regularExpression) != nil
        let disabled = lower.contains("installed but not enabled")
        // P47: `failureWins`, applied here rather than at the call site. The
        // refusal and the `✓ Plugin <name> enabled.` line arrive in the SAME
        // run at exit 0 (`plugins_cmd.py:754-755`), so the printed success
        // line is not evidence on its own. See ``configWriteRefusal``.
        let refusal = HermesCLIVerdict.significantLines(output).first { line in
            let head = HermesCLIVerdict.unglyphed(line)
            return HermesCLIMarkers.managedRefusalAnchored.contains { head.hasPrefix($0) }
        }
        let enabled = printedEnabled && refusal == nil
        // `✗ Cannot enable <name>: <reason>` — anchored at column 0 after the
        // glyph, the reason is everything after the first `: ` (a plugin name
        // carries no colon-space); the name sits between the prefix and it.
        let refusedLine = HermesCLIVerdict.significantLines(output).lazy
            .map(HermesCLIVerdict.unglyphed)
            .first { $0.hasPrefix("Cannot enable ") }
        let refusedSplit = refusedLine.flatMap { head in head.range(of: ": ").map { (head, $0) } }
        let enableRefusal = refusedSplit.map { String($0.0[$0.1.upperBound...]) }
        let enableRefusedPlugin = refusedSplit
            .map { String($0.0[$0.0.index($0.0.startIndex, offsetBy: "Cannot enable ".count)..<$0.1.lowerBound]) }
            .flatMap { $0.isEmpty ? nil : $0 }
        var missing: [String] = []
        for raw in output.components(separatedBy: "\n") {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            // `_prompt_plugin_env_vars` lists each unset var on its own
            // line; the names are shell-style uppercase identifiers.
            guard trimmed.range(of: "^[•\\-*]?\\s*[A-Z][A-Z0-9_]{2,}\\s*$", options: .regularExpression) != nil else { continue }
            let name = trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "•-* "))
            if !name.isEmpty { missing.append(name) }
        }
        return HermesPluginInstallOutcome(
            enabled: enabled && !disabled,
            installedDisabled: disabled,
            missingEnvVars: missing,
            needsGatewayRestart: lower.contains("restart the gateway"),
            notes: output.trimmingCharacters(in: .whitespacesAndNewlines),
            capabilitiesNotGranted: output.contains(HermesCLIMarkers.pluginsConsentRefusal),
            configWriteRefusal: refusal,
            enableRefusal: enableRefusal,
            enableRefusedPlugin: enableRefusedPlugin,
            memoryProviderNotActive: HermesCLIVerdict.significantLines(output)
                .contains { HermesCLIVerdict.unglyphed($0).hasPrefix(Self.memoryProviderNotActiveMarker) }
        )
    }
}
