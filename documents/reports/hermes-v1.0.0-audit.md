# Hermes v1.0.0 audit against Scarf

Date: 2026-12-09. Range: tag `v0.23.6` (a6d60eda2aa6) to tag `v1.0.0` (2e0157dd9307), 4,716 commits. There is no tag between them, so every change below lands exactly at v1.0.0. Scarf at `3a18aa4d` (v3.9.2). Source read at the tag with `git show`; no `hermes` command was run. Nothing in Scarf was changed.

## Verdict

- **Did the state.db schema change?** One additive column: `sessions.project_id TEXT` (nullable) plus an index (`persistence/sqlite/_schema_ddl.py:256,727-729`). Scarf does not read it, so nothing breaks. `SCHEMA_VERSION` 34 → 35 is a data-only migration of `model_config._delegate_from` (`_schema_ddl.py:123-124`). `hermes_state.py` is byte-identical.
- **Does anything new reach the chat (ACP) client unhandled?** No new commands, notification types or permission shapes. One behaviour change: a permission card is now closed when the question is answered elsewhere or times out (`acp_adapter/gateway_server.py:1140-1150`, `_ask_card`).
- **So:** a light cycle. Two things the upgrade breaks (MCP catalog, sub-agent step limit), one provider move to model (Google), the rest optional.

## A. v1.0.0 forces this

### A1. [GATE] The built-in MCP catalog was deleted — high confidence
- Hermes: `optional-mcps/` (66 manifests) and `hermes_cli/mcp_catalog.py` are gone. `hermes mcp catalog`, `mcp install` and `mcp picker` are no longer subparsers (`hermes_cli/subcommands/mcp.py:21-66` at v1.0.0; `catalog` was `:65` at v0.23.6). The web route returns an empty catalog and 410 on install (`hermes_cli/web_routers/mcp.py:396-407`).
- Scarf:
  - `hasMCPCatalog` has a floor and no ceiling: `scarf/Packages/ScarfCore/Sources/ScarfCore/Services/HermesCapabilities.swift:901`.
  - "Browse catalog" runs `mcp catalog`: `scarf/scarf/Features/MCPServers/Views/MCPServersView.swift:236`, `…/ViewModels/MCPServersViewModel.swift:661`. On 1.0.0 the sheet would show an argparse usage error.
  - The OAuth catalog-preset add path runs `mcp install -- <id>` first (`…/Services/HermesCLIOutcome.swift:2315`, `scarf/scarf/Core/Services/HermesFileService.swift:757-793`). An argparse exit is neither "installed" nor "not in the catalog", so the add returns failure instead of falling through to the direct write.
  - The preset picker reads `OptionalMCPCatalog` (`…/Models/OptionalMCPCatalog.swift:155,744`), which mirrors manifests that no longer exist upstream.
- Fix shape: make `hasMCPCatalog` a window (`0.15.0 <= v < 1.0.0`); on 1.0.0 hide "Browse catalog" and skip `mcp install`, going straight to the direct write. Decision needed: keep Scarf's own preset list on 1.0.0 hosts (it still writes a valid server entry) or hide it.
- Checker: lane 7 of `scripts/check-hermes-tables.py` (`:126, 965-968, 1314-1318`) reports v1.0.0 as "pre-catalog Hermes" and skips. It needs a "catalog removed at 1.0.0" arm so the run is 8/8 again.

### A2. [CHANGE + GATE] `delegation.max_iterations` now defaults to unlimited — high confidence
- Hermes: `hermes_cli/config_defaults.py:1308` is `None` (250 at v0.23.6, same line). Config migration 56 → 57 deletes the key only when it equals 250 (`hermes_cli/config_migrations.py:1050`).
- Scarf: an absent key reads as 250 (`…/Models/HermesConfig.swift:1517-1520`); the stepper is `1...500` with no Unlimited (`scarf/scarf/Features/Settings/Views/Tabs/AdvancedTab.swift:131`). On a 1.0.0 host the row shows 250 while Hermes runs uncapped, and the first tap writes a finite cap.
- Fix shape: copy the `agent.max_turns` pattern (`HermesConfig.swift:1394-1420`, `AgentTab.swift:23-27`): 0 means Unlimited, behind a new v1.0.0 flag.

### A3. [GATE] Google / Gemini left core for the `google` plugin — high confidence on the move
- Hermes: `plugins/model-providers/google/` is absent at v1.0.0; new `LEFT_CORE` row (`hermes_cli/left_core_migration/rows.py:224-239`), ids in `_GOOGLE_PROVIDERS` (`hermes_cli/left_core_migration/provider_use.py:124-127`): gemini, google, google-gemini, google-ai-studio, google-ai-ultra, google-account, solstice, solstice-oauth. `plugin-catalog/google.yaml:9` is `default: ">=1.0.0"`, so new homes get it and existing Gemini users are migrated automatically.
- Scarf: `scripts/check-hermes-tables.py --tag v1.0.0` fails two lanes: `providerEnvVars` (GEMINI_API_KEY, GOOGLE_API_KEY) and `HermesRoutableProviders.providerIDs` (gemini, google, google-ai-studio, google-gemini, solstice, solstice-oauth).
- Fix shape: the same treatment Copilot got at v0.22.6 (`HermesCopilotPlugin.swift`, `hasCopilotLeftCore`, the GATED arm at `check-hermes-tables.py:1066-1090`): offer the Google ids on a 1.0.0 host only when `$HERMES_HOME/plugins/google` exists, with a "plugin required" note otherwise. Generalising the Copilot helper to a small table of left-core providers is better than a second copy.
- Real-world risk is low because the plugin is installed by default; the gap is a host where someone removed it.

### A4. [VERIFY-FURTHER] Permission card closed from the Hermes side
- Hermes: `_ask_card` closes the card when the wait is cancelled (`acp_adapter/gateway_server.py:1140-1150`). Not yet traced: what Scarf does with a pending approval sheet when the request is cancelled under it. Check in the VM.

## B. Latent or cosmetic

- [REMOVE] `mcp add --connect-timeout` is gone (`subcommands/mcp.py:21-30`). Scarf can build it (`…/Parsing/HermesMCPAdd.swift:274,347`) but no caller passes it. Drop or gate.
- [CHANGE] After `mcp add`, Hermes now says open sessions pick up the change by themselves (`hermes_cli/mcp_config.py:1038`). Scarf still shows a restart banner (`MCPServersViewModel.swift:161,184,230`); likely unnecessary on 1.0.0.
- [VERIFY] `display.streaming` is no longer seeded in new installs (`cli-config.yaml.example:2112`); the classic CLI defaults true, `DEFAULT_CONFIG` false. Scarf shows false for an absent key (`…/Parsing/HermesConfig+YAML.swift:923`). Same semantics as v0.23.6, newly visible.
- [VERIFY] `last_delivery_error` on a cron job is no longer rewritten after a silent or queued run (`cron/jobs.py:2424`), so an old error can linger. Check Scarf's delivery-error badge.
- [VERIFY] `gateway run --sessions-only` (dashboard-started gateway with no messaging and no cron ticker, `gateway/run_sessions_only.py`). Scarf would read it as a normal running gateway.
- [VERIFY] `hermes dashboard` is deprecated in favour of `hermes webapp` (`hermes_cli/subcommands/dashboard.py:20,109,115`). Flags still parse. Scarf: `HealthViewModel.swift:1695`.
- [VERIFY] New `gateway install` success line on macOS (`hermes_cli/gateway_launchd.py:767`); new "cannot pause a finished job" error (`cron/jobs.py:2164`); `kanban schedule` rejects an unreadable `SCHEDULED_UNTIL=` marker (`hermes_cli/kanban.py:1010-1017`).
- [NO-OP, dead branch] `approvals suggest --json` now only ever returns `kind: "glob"` (`hermes_cli/approvals_suggest.py:48,362`); Scarf's `"class"` branch is dead on 1.0.0.

## C. Optional additions

- `cron runs` rows carry `delivery=<label>` (`hermes_cli/cron.py:353-379`); Scarf parses the row but drops the outcome (`HermesCronRunsParser.swift:82-96`).
- Kanban `scheduled_until` and `kanban schedule --until <ISO8601>` (`hermes_cli/kanban_parser.py:329`, `kanban_output.py:22`).
- `mcp list --json`, `mcp get [--json] [--probe]`, `mcp enable|disable`, `mcp logout`, `mcp login --all` (`subcommands/mcp.py:35-67`). `mcp enable|disable` also covers MCP servers that plugins provide.
- `dashboard.sessions: legacy|gateway` (`hermes_cli/config_runtime_keys.py:34`); `plugins.mcp_tools` (`config_defaults.py:1682`); `delegation.auto_resume`.
- `hermes cloud list|move|undo` (`hermes_cli/subcommands/cloud.py:14-34`); `gateway service-status --json` (`subcommands/gateway.py:156`).
- `sessions.project_id` (Hermes's own project membership), probe with `PRAGMA table_info` if wanted.
- `/mcp` is a new CLI-only slash name (`hermes_cli/commands.py:242-243`); add it to `cliOnlySlashNames` for a friendlier notice.

## D. Verified no-ops

- `hermes --version` line shape unchanged; release date still reads 2026.9.24 (`hermes_cli/__init__.py:5`), so flags must key on semver. Scarf's `SemVer` comparison handles major 1.
- Retired slash table unchanged (`hermes_cli/commands.py:384`); ACP command files unchanged.
- Skills, curator, skills hub: parsers and handlers byte-identical; bundled roster unchanged.
- Plugins: `plugins list --json` keys identical; Scarf does not parse the catalog YAML.
- Web, memory, image-gen, video-gen, TTS backend rosters identical.
- Platform roster identical; launchd label prefix unchanged; `config set` gateway reply lines textually identical; `gateway status/list` strings Scarf matches unchanged.
- Cron `jobs.json`: three new keys, no renames; `cron list/status` text unchanged.
- Log line format: `hermes_logging.py` has no diff.
- `.env` catalog modules: no diff. No config key renamed or moved.
- CLI verbs byte-stable: cron, curator, skills, sessions, pairing, webhook, security audit, memory, config set/unset/check, profile, tools, peer, acp, auth, update, status, doctor.

## E. Release-note claims the source contradicts

- The v1.0.0 notes re-announce v0.23.x work (platforms to plugins, slash consolidation, `/mute`) as new. They are cumulative; none of it is new at 1.0.0.
- The notes say `hermes_state` is "gone". The file is byte-identical at the tag; the schema lives in `persistence/sqlite/`.
- The MCP catalog deletion is not in the upgrade notes at all.

## F. Not covered

- Live confirmation on a real v1.0.0 host (the scarf-ui VM is on v0.23.6).
- `hermes_cli/auth*` handler diffs and `backup_restore.py` were not read line by line.
- Per-adapter platform config keys were not diffed line by line (roster only).
