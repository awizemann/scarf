# Scarf v3.10.0

**Scarf now supports Hermes v1.0.0.** Hermes v1.0.0 removed its built-in MCP catalog, lifted the default limit on how many steps a sub-agent may take, and moved Google / Gemini out of its core into a plugin. Scarf follows all three. Every change below is checked against the Hermes v1.0.0 release itself and against a real v1.0.0 install, and each appears only on a Hermes that has it. On an older host, Scarf looks and behaves exactly as 3.9.2 did.

## MCP presets replace the removed catalog (Hermes v1.0.0)

Hermes v1.0.0 deleted its MCP catalog and the commands that listed and installed from it. On a v1.0.0 host:

- **"Browse catalog" is gone from the MCP Servers screen.** It ran a command Hermes no longer has.
- **Add Custom → "Browse Presets…"** opens Scarf's own list of well-known servers, titled "MCP Presets". Picking one fills in its name and address, and Scarf adds it directly. Before this release, adding one of these on v1.0.0 failed, because Scarf first asked Hermes to install it from the catalog.
- **The list is shorter than the old catalog.** It keeps the servers that need only a web address. Servers that Hermes used to set up with install questions, or that run as a local command, are left out, since Scarf can't complete those steps for you.

Hosts older than v1.0.0 keep "Browse catalog" and the full list.

## Sub-agent step limit shows Unlimited (Hermes v1.0.0)

From Hermes v1.0.0, a sub-agent has no step limit unless you set one; before, the default was 250. In Settings → Advanced, **Max Iterations** now shows **Unlimited** on a v1.0.0 host when no limit is set, and you can step down to Unlimited to remove one. Before this release Scarf showed 250 there while Hermes was in fact running without a limit, and the first tap wrote a limit you hadn't asked for.

Older hosts still show 250 and the 1–500 range.

## Google / Gemini is a plugin (Hermes v1.0.0)

Hermes v1.0.0 moved its Google providers (Gemini, Google AI Studio, Google AI Ultra) into a `google` plugin, which it installs and turns on by default. So on most hosts nothing changes. Where the plugin has been removed or turned off:

- **Chat** tells you the provider needs the Google Gemini plugin and points you to the Plugins tab, instead of a generic "can't use this provider" warning.
- **The model picker** leaves the Google providers out, since Hermes can't route to them.
- **The "no model credentials" check** no longer counts a Gemini or Google API key that Hermes would ignore.

GitHub Copilot, which became a plugin in Hermes v0.22.6, behaves exactly as before.

## Under the hood

- The provider-table check script understands providers that left Hermes's core for a plugin as one list (Copilot and Google), and treats the MCP catalog's removal at v1.0.0 as a checked result. It passes against both v1.0.0 and v0.23.6.
- New tests cover the v1.0.0 version floors, the MCP command lines sent to v1.0.0 and to older hosts, the step-limit display and write, and the Google plugin check against the settings a real v1.0.0 install writes.
- A backup-restore test that failed at random about half the time now watches its own work folder.

## Upgrade notes

- Updates arrive via Sparkle's built-in updater; or grab the zip from this release.
- macOS 15.0+ (Apple Silicon and Intel).
- Compatible with Hermes v0.6.0 through v1.0.0. Features named above need the Hermes version given next to them.
- The Google plugin handling in chat reaches iPhone with the next ScarfGo TestFlight build.
