# Scarf v3.10.1

**GPT-Live calls start again on current Hermes, and Scarf now supports Hermes v1.0.8.** This release also shows Kanban cards as formatted Markdown and fixes a model picker that kept coming back. The Hermes changes are checked against the v1.0.8 release itself, and Scarf's test suite ran against a real v1.0.8 install. Anything that belongs to a newer Hermes appears only on a host that has it.

## GPT-Live calls start again (Hermes v0.23.6 and later)

Hermes v0.23.6 moved the code behind its GPT-Live voice mode. Scarf still looked in the old place, so a call could not start on v0.23.6 or later. Scarf now looks in the new place first, then the old one.

From v1.0.3, Hermes also prefers a ChatGPT sign-in for these calls when the host has one. That sign-in uses a different kind of connection, which Scarf doesn't support yet, so Scarf keeps using the host's OpenAI API key.

## Kanban cards show Markdown (gh#152)

Card descriptions and comments now show headings, bold text, lists and code instead of the raw Markdown. This is in Scarf for Mac now and reaches iPhone with the next ScarfGo build.

## The model picker no longer reopens on every chat (gh#158)

If `config.yaml` had its model settings on one line, such as `model: {default: gpt-5, provider: openai-codex}`, Scarf couldn't read them and asked you to pick a model at every new chat. It now reads one-line sections the same way as the usual layout.

Searching the model picker also matches each word separately, so "openai codex" finds the ChatGPT / Codex provider. Thanks to @JonLaliberte for both fixes.

## Hermes v1.0.1 to v1.0.8

- **Saving settings (v1.0.4+).** Hermes now leaves its lock file next to `config.yaml`. Scarf took that as "someone is still writing", so a save could fail for up to 30 seconds. Scarf now shares Hermes's own locks for `config.yaml` and `.env`.
- **Hermes Proxy (v1.0.1+).** The proxy now has its own API key and refuses requests without it. The Proxy screen says so and has a **Copy API key** button.
- **Hermes dashboard (v1.0.1+).** Dashboard pages need a one-use sign-in link. Scarf now lets Hermes open that link for you.
- **Plugins (v1.0.8).** A plugin whose manifest Hermes can't read shows as **enabled, not loading**, and you can still disable it.
- **Voice settings (v1.0.3+).** With nothing set, Scarf shows Hermes's new defaults: voice mode is **auto**, and the OpenAI voice follows the model.
- **Cron (v1.0.8).** Duplicating a job keeps its random delay (`jitter_seconds`).
- **Image models (v1.0.5+).** GPT Image 1.5 is no longer offered, because Hermes now runs GPT Image 2 in its place.

## Under the hood

- The provider-table check passes against both v1.0.8 and v1.0.0.
- The new Mac texts are translated into all six languages.
- The UI tests now check that a Kanban description is shown as Markdown.

## Upgrade notes

- Updates arrive via Sparkle's built-in updater; or grab the zip from this release.
- macOS 15.0+ (Apple Silicon and Intel).
- Compatible with Hermes v0.6.0 through v1.0.8. Features named above need the Hermes version given next to them.
- The iPhone side of these changes arrives with the next ScarfGo build.

## Privacy

Scarf for macOS collects **usage statistics** (event names + fixed-vocabulary properties, never content, paths, or hostnames) to guide development. A random per-install identifier is stored on your Mac and sent only as a hash, so active installs can be counted and followed over time without knowing who you are. Opt out any time in **Settings → Advanced → Usage Analytics**. ScarfGo for iOS collects nothing. Details in the [Privacy Policy](https://awizemann.github.io/scarf/privacy/). The one voice feature that sends data to a third party is [Live Voice (GPT-Live mode)](https://github.com/awizemann/scarf/wiki/Chat#voice-conversation-mac-and-scarfgo), and only when you start it: your voice streams directly from your Mac or phone to OpenAI, with recent chat messages as context and Hermes's replies so the voice can speak them, and both apps ask before the first session.
