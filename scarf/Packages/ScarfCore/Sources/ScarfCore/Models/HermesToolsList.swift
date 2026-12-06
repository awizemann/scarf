import Foundation

/// Parser for `hermes tools list --platform <p>` stdout.
///
/// Lifted verbatim out of the app target's `ToolsViewModel` (which now calls
/// this) so the per-bot Agent surface can read a bot's toolsets through the
/// **same** parse the root Tools screen uses. Reading them any other way would
/// have meant guessing: a bot's `config.yaml` only ever pins
/// `platform_toolsets.<platform>` when the user has changed something, and
/// Hermes computes the default set at read time (`_get_platform_tools`), so
/// the pinned list alone can never enumerate what the agent actually loads.
/// `tools list` prints the effective set with a ✓/✗ per row, which is exactly
/// the truth a toggle needs.
public enum HermesToolsList {

    /// Parse the ✓/✗ rows. Lines that are not a toolset row (headers, blank
    /// lines, hints) are skipped rather than guessed at.
    public static func parse(_ output: String) -> [HermesToolset] {
        var tools: [HermesToolset] = []
        for line in output.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let isEnabled: Bool
            if trimmed.hasPrefix("✓ enabled") {
                isEnabled = true
            } else if trimmed.hasPrefix("✗ disabled") {
                isEnabled = false
            } else {
                continue
            }
            let rest = trimmed
                .replacingOccurrences(of: "✓ enabled", with: "")
                .replacingOccurrences(of: "✗ disabled", with: "")
                .trimmingCharacters(in: .whitespaces)

            let parts = rest.split(separator: " ", maxSplits: 1)
            guard let namePart = parts.first else { continue }
            let name = String(namePart)
            let rawDesc = parts.count > 1 ? String(parts[1]) : name

            let icon = extractEmoji(from: rawDesc)
            let description = rawDesc
                .unicodeScalars.filter { !$0.properties.isEmoji || $0.isASCII }
                .map { String($0) }.joined()
                .trimmingCharacters(in: .whitespaces)

            tools.append(HermesToolset(name: name, description: description, icon: icon, enabled: isEnabled))
        }
        return tools
    }

    /// Whether `tools list` output is Hermes's unknown-platform refusal rather
    /// than a (possibly empty) toolset list. Hermes prints
    /// `_print_error(f"Unknown platform '{platform}'. Valid: …")` and returns
    /// with exit 0 (`hermes_cli/tools_config_mcp.py:257-261` @ v0.23.6, same
    /// arm at `:257` @ v0.23.4) — for a platform whose catalog plugin is not
    /// installed, e.g. feishu at v0.23.6+. Anchored on the text, not the
    /// `✗` glyph: disabled toolset rows start with `✗` too.
    public static func isUnknownPlatformRefusal(_ output: String) -> Bool {
        output.components(separatedBy: "\n").contains {
            HermesCLIVerdict.unglyphed($0).hasPrefix("Unknown platform '")
        }
    }

    /// The note shown in place of the toolset list after
    /// ``isUnknownPlatformRefusal(_:)``. `pluginID` is
    /// `HermesCapabilities.platformPlugin(for:)` for the platform.
    public static func unknownPlatformMessage(platformDisplayName: String, pluginID: String?) -> String {
        if let pluginID {
            return String(localized: "Hermes on this server has no \(platformDisplayName) platform. Install the `\(pluginID)` plugin from the Plugins tab, then reload.")
        }
        return String(localized: "Hermes on this server doesn't recognise the \(platformDisplayName) platform.")
    }

    public static func extractEmoji(from text: String) -> String {
        for scalar in text.unicodeScalars where scalar.properties.isEmoji && !scalar.isASCII {
            return String(scalar)
        }
        return "🔧"
    }
}
