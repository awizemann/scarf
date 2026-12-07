# Scarf v3.9.2

**Scarf now supports Hermes v0.23.6.** Hermes v0.23.6 moved five messaging platforms and two memory providers out of its core into plugins, and retired 27 slash-command names. Scarf now says so plainly where it used to show an empty or misleading screen. Every change below is checked against the Hermes v0.23.5 and v0.23.6 releases themselves and against a real v0.23.6 install, and each appears only on a Hermes that has it. On an older host, Scarf looks and behaves exactly as 3.9.1 did.

## Platforms and memory providers that became plugins (Hermes v0.23.6)

- **Feishu / Lark, QQ Bot, Weixin, DingTalk and WeCom** are no longer part of Hermes itself. Their setup screens now tell you the plugin to install and point you to the Plugins tab, instead of showing a form Hermes would ignore.
- **RetainDB and ByteRover** memory providers moved to plugins too; the Memory settings show the same note.
- **Tools and Bot Agent.** Hermes answers "Unknown platform" when asked for the toolsets of a platform whose plugin isn't installed. Scarf used to show that as an empty list. It now explains why the list is empty and names the plugin.

## Saving platform settings shows what the gateway did (Hermes v0.23.5+)

From Hermes v0.23.5, a running gateway applies a changed platform setting straight away and reports back. Scarf now shows that report after you save:

- **Applied** — "Saved and applied to the running gateway".
- **Still working** — "Saved — the running gateway is still applying it".
- **Not applied** — "Saved." followed by Hermes's own reason, for example that the platform could not start, or that it needs a plugin. This message stays on screen until you dismiss it.

When Hermes reports nothing, Scarf keeps the earlier "Saved — restart gateway to apply" message. Each setting is now given 30 seconds to save instead of 15, because Hermes waits for the gateway's answer.

## Retired slash commands get an answer (Hermes v0.23.6)

Hermes v0.23.6 retired 27 slash names in favour of others — `/subgoal` is now `/goal add`, `/snapshot` is now `/backup snapshot`, and so on. In Scarf's chat a retired name was sent to the model as ordinary text. Scarf now answers with the new name instead, on Mac and in ScarfGo. A project or global command of your own with one of those names still runs as before. The Skills help text shows the current command names.

## Smaller fixes

- **Profile create** is given 150 seconds instead of 60. From Hermes v0.23.5, creating a profile can take up to two minutes while Hermes installs its default plugins, and Scarf was reporting a failure for profiles that were in fact created.
- **ScarfGo** shows a connection error when the server can't be reached, instead of the "no model set up" sheet.
- **Window positions.** macOS saved a new set of window-frame entries for every Scarf build and never removed them; one Mac had about 3,400. Scarf now clears them at launch.
- **Skills → Installed** no longer sits blank. It shows "Loading skills…" while Scarf reads the server, "No Skills Installed" when there are none, and "Couldn't Read Skills" when the Hermes home can't be found on that server.
- **First launch after updating** no longer stalls on a Mac that had many remembered Hermes versions; the old entries are removed in one step.

## Under the hood

- The provider-table check script reads provider plugins that Hermes v0.23.5 split across several files.
- The UI test fixture lists one-shot sessions with `--all`, which Hermes v0.23.6 requires.
- New tests cover the v0.23.6 version floors, the gateway's replies (including text captured from a real v0.23.6 host), the unknown-platform message and the retired slash names.

## Upgrade notes

- Updates arrive via Sparkle's built-in updater; or grab the zip from this release.
- macOS 15.0+ (Apple Silicon and Intel).
- Compatible with Hermes v0.6.0 through v0.23.6. Features named above need the Hermes version given next to them.
- The retired-slash-command answer and the connection-error fix reach iPhone with the next ScarfGo TestFlight build.
