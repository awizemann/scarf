# Hermes v1.0.8 audit (from v1.0.0)

Date: 2026-12-20. Tags compared: v1.0.0 (`2e0157dd`) to v1.0.8 (`a6a70598`). Source reading by three agents; the starred items were re-read in source by the lead session. "First" is the first tag that has the change.

**Verdict:** a light cycle. No database column Scarf reads changed, and nothing new in chat goes unhandled. Eight things need changing, mostly outside chat.

## A. Must change

| # | What | First | Hermes | Scarf |
| --- | --- | --- | --- | --- |
| 1* | Hermes locks `config.yaml.lock` and leaves it there; Scarf creates the same file exclusively, so direct saves fail for up to 30 s after a Hermes write. `.env.lock` had this earlier. | v1.0.4 | `hermes_cli/config_backend.py:252` | `RegistryWriteLock.swift` `hermesLockedFileNames` |
| 2* | GPT-Live prefers a ChatGPT sign-in, whose protocol Scarf does not speak: the call connects but does nothing. | v1.0.3 | `speech/voice/live_auth.py:68` | `VoiceLiveHostExchange.swift` `pythonBody` |
| 3* | `hermes proxy` needs its own token on every request. | v1.0.1 | `hermes_cli/proxy/server.py:268` | `HermesProxyView.swift:130,199` |
| 4* | Dashboard pages need a one-use sign-in link. | v1.0.1 | `hermes_cli/main_dashboard.py:1138` | `HealthViewModel.swift:1695,1742,1892` |
| 5* | `plugins list --json`: new `invalid manifest` status and a stderr warning. | v1.0.8 | `hermes_cli/plugins_cmd_listing.py:107` | `PluginsViewModel.swift:186`, `HermesPluginList.swift:37` |
| 6 | Defaults: `voice.voice_chat_mode` is `auto`; `tts.openai.voice` is empty (chosen by model). | v1.0.3 | `config_defaults_voice.py:21`, `config_defaults.py:1077` | `HermesConfig+YAML.swift:334,388` |
| 7 | `fal-ai/gpt-image-1.5` and `-2` both run `openai/gpt-image-2`. | v1.0.5 | `tools/image_generation_catalog.py:129,414` | `ModelCatalogService.swift:905` |
| 8 | Voice turn note reworded; Scarf keeps a copy. | v1.0.3 | `speech/voice/live_policy.py:93` | `VoiceLiveTurnNote.swift:18` |

## B. Check on a live host
- Plugin auto-update is on by default from v1.0.4; Scarf reads the state from the CLI, so its switch should show On.
- Bots chat: Hermes can store a reply hidden, then unhide it in place (v1.0.7). Scarf's poll does not notice an unhide (`HermesDataService.swift:2039`). Narrow window.
- The reasoning effort list depends on the model from v1.0.6. Scarf draws what Hermes sends.
- `context_engine`, `discord` and `discord_admin` toolsets no longer appear in `tools list` (v1.0.3).

## C. Optional
- Cron `jitter_seconds` (v1.0.8): keep it when duplicating a job. Taken into slice S3.
- Merge compaction duplicates by `message_uid`; `session/close`; Gemini speech-to-text; `google/nano-banana-3`; webhook batching; cron delivery labels; ChatGPT and Nous sign-in for GPT-Live.

## Unchanged or harmless
- ACP: no new update type, permission option, stop reason or slash command; the matched error strings are still there.
- state.db: additions only (`tool_attempts`, a session change journal, `session_admissions.transcript_mark`).
- CLI: every verb and flag found in Scarf still parses. Parsers for mcp, curator, security, doctor, backup, import, update, pairing, auth, sessions, config, memory, logs, status are identical.
- Providers, platforms, web and speech rosters, retired-model table, left-core list: no change.
- `check-hermes-tables.py --tag v1.0.8`: six lanes ran and passed; lanes 3 and 4 need a models.dev cache and were compared by hand.

Not run live in this pass.
