# Hermes v1.1.0 audit (from target v1.0.8)

2026-12-23, Personal account. Read-only audit against tagged source (`~/.hermes/hermes-agent`, tags v1.0.8 and v1.1.0). Four parallel surface checks, key claims re-verified by hand.

## Verdicts
- **state.db schema: unchanged.** `hermes_state.py` only moves a deprecation date (v0.27.0 → v1.3.0); no DDL.
- **ACP wire: nothing new reaches Scarf.** The -2,673-line `acp_adapter` diff deletes the in-process server (`server.py`, `commands.py`) that never served ACP clients at v1.0.8 (`v1.0.8:acp_adapter/server.py:289-292` returned `GatewayACPAgent` always). Served methods identical (`v1.1.0:acp_adapter/gateway_server.py:171-937`). Replies still text/thought/tool only. Permission option ids unchanged. Cancel now scoped per input on the daemon side; same wire.
- **Light additive cycle**, not a parity push.

## Forced by v1.1.0
1. **Skills sources.** Hermes no longer searches skills.sh or ClawHub; the `--source` values stay accepted so scripts get a refusal (`v1.1.0:hermes_cli/subcommands/skills.py:12-16,22-26,44-52`; refusal helpers `_refuse_unsearched_source`, `unsearched_short_name_refusal` in `hermes_cli/skills_hub.py` / `tools/skills_hub_search.py`). Scarf still offers both: `ScarfCore/ViewModels/SkillsViewModel.swift:165`; copy names skills.sh at `scarf/Features/Skills/Views/SkillsView.swift:730`, `Scarf iOS/Skills/Hub/HubBrowseView.swift:80`. Fix behind a v1.1.0 flag (C1).
2. **New `skills check` statuses.** `revoked` (`v1.1.0:tools/skills_hub_install.py:388,417`) and `source_unsearched` (skills_hub.py diff). `HermesSkillsHubParser.swift:447-456` knows five statuses and skips unknown ones, so revoked skills vanish from Updates silently. Add both cases.

## Verify before shipping
- `plugins disable/remove` gained `--force` (`hermes_cli/plugins_cmd.py:934-942`); Scarf calls them without it (`PluginsViewModel.swift:633,711`). Confirm which case now refuses and that the refusal is not read as success (C5).
- Curator purge can now exit non-zero on partial success (`hermes_cli/curator.py` diff). Check `CuratorService` handling if Scarf runs purge.
- Dashboard one-use link: `web_server.py` +76 lines unread; Scarf opens the bare URL (`HealthViewModel.swift:1670-1679`). Release notes say the link already existed in v1.0.x; confirm.
- `installed` list marks revoked skills disabled (`skills_hub.py:1208-1216`); check whether Scarf parses it.

## Optional additions (each behind a v1.1.0 flag)
- `cron.proactive` (default on; `v1.1.0:hermes_cli/config_defaults.py:1738`, `cron/suggestions.py:99-132`) as a Settings toggle.
- New keys: `privacy.private_account_usage`, `approvals.tools`, `approvals.shared_chat_always`, `webapp.isolate_listener`, `plugins.system_prompt_sections_max_chars`.
- `display.file_mutation_verifier` removed at v1.1.0: fix the `hasFileMutationVerifier` doc comment (`HermesCapabilities.swift:726-731`) to a window ending before 1.1.0 (no consumer).

## No-ops (do not re-litigate)
- Gateway platforms: none added or removed; `gateway list` unchanged.
- Bundled skills roster unchanged (computer-use SKILL.md split only).
- MCP catalog: removed at v1.0.0 already; tombstone present at v1.0.8; Scarf gates with `hasMCPCatalogRemoved`.
- Gemini/Copilot left core before v1.0.8; Scarf gates (`hasGoogleLeftCore`, `hasCopilotLeftCore`). check-hermes-tables "GATED" lines are long-standing.
- Release-note "new" items already in v1.0.8 source: `lsp.enabled` off, `display.prompt_suggestions`, 250 max turns, stt provider, `terminal.env_passthrough`, `dashboard.public_url`, proxy token, plugin auto-update, new models (Helium, Astra, Inkling 2 Mini), image-gen models.
- `voice.gpt_live.model` migration (`_migrate_to_61`): Scarf does not read it.
- About 45 Scarf argv shapes unchanged.

## Pre-existing cleanups
- Stale source citations to deleted `acp_adapter/server.py` (`ChatSession.swift:1217`) and `mcp.py` (`HermesCLIOutcome.swift:2310`).
- 22 keys Scarf writes have no match in `config_defaults.py` at either tag (e.g. `security.tirith_*`, `voice.auto_tts`, `database.journal_mode`); separate pass.

## Not run
- check-hermes-tables lanes 3-4 (no `~/.hermes/models_dev_cache.json` on this Mac); 6/8 lanes ran, no FAIL.
- Nothing run against a live v1.1.0 host.
