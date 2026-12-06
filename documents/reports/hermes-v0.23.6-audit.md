# Hermes v0.23.5 + v0.23.6 audit

Date: 2026-12-05. Window: v0.23.4 (`8fc0374447`, last audited) → v0.23.5 (`a428f5344f`) → v0.23.6 (`a6d60eda2a`).
Source read at the tags in `~/.hermes/hermes-agent` (worktree `~/.hermes/hermes-agent-v0.23.6-audit`). No live host was exercised; every finding is from source. Hermes paths are at v0.23.6 unless marked. Scarf paths: `SC/` = `scarf/Packages/ScarfCore/Sources/ScarfCore/`, `App/` = `scarf/scarf/`.

## Verdict

- **Did state.db schema change?** No. No column, table, tokenizer or search-trigger edit. Additive only: three triggers on `sessions`, one partial index, one `state_meta` key, SCHEMA_VERSION 33 → 34 (data-only).
- **Does anything new reach the ACP client unhandled?** The wire is unchanged (advertised commands, notifications, modes, permissions, argv all byte-identical). One behaviour change does reach chat: 27 retired slash names are no longer registered, so on `hermes acp` they fall through as prompt text.
- **Every hermes argv Scarf passes still parses at v0.23.6**, and no success/failure marker Scarf matches was removed.
- Shape of the cycle: a light gating cycle. One left-core cluster (v0.23.6), one `config set` behaviour change (v0.23.5), a handful of copy and timeout fixes. No parity push.

`hermes --version` reports the same date string (`2026.9.24`) at all three tags (`hermes_cli/__init__.py:5`), so new flags must key on semver.

## A. Forced by the upgrade

### A1. Platforms left core for catalog plugins — v0.23.6 — GATE — high
- Moved: `feishu`, `qqbot`, `weixin` (official tier), `dingtalk`, `wecom` + `wecom_callback` (Hermes Labs, "not supported"). All present at v0.23.5.
- Hermes: `hermes_cli/left_core_migration/rows.py:237-304`; `plugins/platforms/{dingtalk,feishu,qqbot,wecom,weixin}/` deleted (26 dirs → 21); `Platform` enum members removed (`gateway/config.py`); `hermes_cli/platforms.py` rows removed; `plugin-catalog/{feishu,qqbot,weixin,dingtalk,wecom}.yaml`.
- Platform ids, `platforms.<x>` blocks and env names are declared unchanged by core.
- Auto-install: at `hermes update`, agent start and gateway start, once per home, and not when `security.allow_lazy_installs` is off. DingTalk/WeCom install only for homes that can prove prior use (config stamped below version 55); otherwise the user is told the install command.
- Scarf today: all five rows listed with no plugin note (`SC/Models/HermesTool.swift:96,197,200-202`); Feishu form has no `PluginRequiredNote` (`App/Features/Platforms/Views/PlatformsView.swift:206`).
- Precedent: `hasYuanbaoLeftCore` (`SC/Services/HermesCapabilities.swift:3022`), `KnownPlatforms.yuanbaoSetupCopy` (`HermesTool.swift:218-225`), `PluginRequiredNote` in `HomeAssistantSetupView.swift:17-18`.
- Release notes named four platforms; source moves five plugins (WeCom omitted). "Feishu is installed by default" is not supported by the in-tree catalog (`plugin-catalog/feishu.yaml:8` is `default: false`).
- Also left core, no Scarf reference: `google-meet`, `teams-pipeline` (`rows.py:165,172`). NO-OP.

### A2. Tools tab shows an empty list for a platform whose plugin is missing — v0.23.6 — CHANGE — high
- Hermes: `hermes tools list --platform <x>` prints `Unknown platform '<x>'. Valid: …` at exit 0 (`hermes_cli/tools_config_mcp.py:257-261`).
- Scarf: `App/Features/Tools/ViewModels/ToolsViewModel.swift:185-186` and `BotAgentViewModel.swift:42` parse that as zero toolsets, no explanation. Enable/disable already treats the marker as failure (`SC/Services/HermesCLIOutcome.swift:300`).
- Pre-existing for Yuanbao (v0.23.1+) and Home Assistant (v0.21.6+); v0.23.6 makes it reachable for five more platforms.

### A3. Memory providers `retaindb` and `byterover` left core — v0.23.6 — GATE — high
- Hermes: `plugins/memory/` holds only `__init__.py`, `config_schema.py`, `query_rewrite.py` (both dirs present at v0.23.5); `hermes_cli/memory_provider_migration.py:46,50-54`; `plugin-catalog/{retaindb,byterover}.yaml`.
- Not removed, despite the release note: moved to Labs catalog plugins, selection and stored memories kept, auto-installed at agent start when lazy installs are on.
- Scarf: picker keeps both (correct). `memoryProviderPlugin` returns nil for both, so no plugin-required note (`App/Features/Settings/ViewModels/SettingsViewModel.swift:183,197-207`; `MemoryTab.swift:29-35`).
- Test pinning old behaviour: `scarfTests/PluginsLeftCoreS6Tests.swift:31`.

### A4. `hermes config set` now live-reconciles the running gateway — v0.23.5 — CHANGE/GATE — high on mechanism, medium on timeout impact
- Hermes: `hermes_cli/config.py:3418-3419` → `hermes_cli/gateway_platform_live.py:14` (client timeout 15 s), `:24-57`, `:74-85` (applies to `platforms.*`, `gateway.*`, platform env keys); `gateway/run_platform_reconcile.py:52` (gateway answers within 10 s or says pending). File absent at v0.23.4.
- Scarf consequences:
  - Per-key limit is 15 s (`App/Features/Platforms/ViewModels/PlatformSetup/PlatformSetupHelpers.swift:282`, used `:144`). A slow gateway can outlast it, and Scarf reports "failed to update" for a value that was written.
  - One spawn per key (`PlatformSetupHelpers.swift:131-149`), so an N-key form triggers N reconciles (WhatsApp Cloud writes about 12 keys).
  - "Saved — restart gateway to apply" (`PlatformSetupHelpers.swift:162`; also `GatewayBehaviorViewModel.swift:278`, `WhatsAppSetupViewModel.swift:204`) is no longer accurate on v0.23.5+ with a running gateway.
  - New output lines (`Running gateway applied it now: …`, `⚠ Running gateway could not start <p>: …`, `Running gateway does not serve <X> yet…`) are discarded. The success verdict is still correct (`HermesCLIOutcome.swift:452,513-515`).
- Also affected: Settings `gateway.trust_env`, `gateway.multiplex_profiles` (`SettingsViewModel.swift:738,1330`; 60 s limit there, safe).

### A5. Retired slash names fall through to the model on ACP — v0.23.6 — CHANGE — high on source, medium on consequence (needs a live test)
- Hermes: `RETIRED_COMMANDS` (`hermes_cli/commands.py:382-409`) drops 27 names, including `subgoal` (→ `goal add`), `sessions` (→ `resume`), `codex-runtime`, `reload-mcp`, `reload-skills` (→ `reload mcp|skills`), `snapshot`, `export`, `import`, `heartbeat`, `focus` (→ `verbose focus`). `_slash_command` (`acp_adapter/gateway_server.py:25-43`) treats only a resolvable name or a `ROUTES` key as a command; anything else is prompt text. Not traced: whether the gateway owner re-intercepts the retired name after ACP forwards it as a prompt.
- Scarf:
  - `acpUnhandledSlashNotice` (`SC/ViewModels/RichChatViewModel.swift:1434-1457`) suppresses its notice on gateway-backed ACP because `subgoal` was registered. From v0.23.6 it is not.
  - `App/Features/Skills/Views/SkillsView.swift:70` tells users to type `/reload-skills`.
  - `hasSubgoal`, `hasSessionsSlashCommand`, `hasCodexRuntimeSlashCommand` (`HermesCapabilities.swift:526,547,560`) have floors and no ceiling. No UI readers found.

### A6. `hermes profile create` can take up to 120 s — v0.23.5 — CHANGE — medium
- Hermes: `PROFILE_CREATE_ENSURE_TIMEOUT = 120.0` (`hermes_cli/default_plugins_ensure.py:27`; `hermes_cli/profile_provision.py:248-267`).
- Scarf: 60 s (`App/Features/Profiles/ViewModels/ProfilesViewModel.swift:345`).
- Real impact depends on the network-fetched plugin catalog; the in-tree catalog has no active default, so with it the pass returns at once.

### A7. Named-profile gateway restart can exceed Scarf's 60 s — v0.23.6 — VERIFY-FURTHER — medium
- Hermes: `hermes_cli/gateway_profile_lifecycle.py:26,29-62` follows a pending answer for up to 30 s per request; restart makes two.
- Scarf: 60 s (`GatewayViewModel.swift:135`, `HealthViewModel.swift:701`). Output strings unchanged.

### A8. Credential pools: agent-CLI providers are per-profile — v0.23.6 — CHANGE — high on source, low impact
- Hermes: `hermes_cli/auth.py:936-960`, `hermes_cli/auth_plugin_providers.py:327-330`.
- Scarf: `SC/Services/HermesAuthFallback.swift:78-85` inherits every provider's pool from root, so a named profile would show a root agent-CLI login Hermes ignores. Applies only to catalog plugins such as copilot-acp.

### A9. Session-list details — CHANGE — cosmetic to medium
- Compression-chain step excludes markerless `created_source='subagent'` children (v0.23.6, `persistence/sqlite/conversation/_store/compression.py:31-47`); Scarf's mirror does not (`SC/Services/HermesDataService.swift:2285-2321`). Could pick a different resume tip. Medium.
- Projected tip title inherits the nearest titled segment (v0.23.5, `_store/session_list.py:28-32,51`); Scarf uses the root only (`SC/Models/HermesSession.swift:219`). Cosmetic.

### A10. Provider-table check script false alarm — v0.23.5 — FIX SCRIPT
- `plugins/model-providers/gemini/` and `/solstice/` merged into `/google/`, with the profiles declared in `api_key.py:107-111` and `account.py:151-154`. Names, aliases and env vars are identical to v0.23.4.
- `scripts/check-hermes-tables.py --tag v0.23.6` reads only `__init__.py`, reports gemini/google/solstice as gone, and exits with 2 FAILs. No Swift table change is needed; the script must follow the plugin's sibling modules. `HERMES_TARGET_TAG` (`:135`) moves to v0.23.6.

## B. Verify on a real v0.23.6 host

- B1. Cron inbox (v0.23.6, `cron/inbox.py:98-113`): inbox-delivered runs set the cron session unread, so Scarf's unread dot will appear on cron sessions (`HermesDataService.swift:305,3057-3061`; `ChatSessionListPane.swift:574`). A run continued in Desktop/Web keeps `source='cron'`, so Scarf's cron filter still classes it as cron.
- B2. Raw `[STILL IN PROGRESS — …]` re-statement rows: Hermes now folds them for display (`session_rules/turns.py:430,901`); Scarf has no handling. Visible on older hosts too if such rows are displayable.
- B3. `/pause` (global emergency stop) became runnable from a typed ACP prompt (`hermes_cli/commands.py:132`; `gateway/session_commands.py:30-31`). Not advertised. Decide whether Scarf should warn.
- B4. Plugin-side readers for `dingtalk.allowed_chats` and `FEISHU_CONNECTION_MODE` / `FEISHU_DOMAIN` now live in external plugin repos pinned by `plugin-catalog/{dingtalk,feishu}.yaml:3`. Parity unconfirmed.

## C. Optional additions

- `inbox` as a cron deliver target (free text already accepts it; placeholder at `CronView.swift:1819-1825`). Note: no CLI-side check stops `--deliver inbox` on a `--no-agent` job, which then fails on every fire.
- `hermes auth disconnect <provider> [--sub]` (`subcommands/auth.py:71-74`) for Credential Pools.
- `hermes mcp login` now adopts OAuth on an HTTP server with no auth and no headers (`hermes_cli/mcp_config.py:935-949`). Scarf offers Sign-in only when `auth == "oauth"` (`MCPServersView.swift:408-409`). If widened, the new refusal text is not in `mcpLoginFailure` (`HermesCLIOutcome.swift:705-712`).
- Restore prints a second warning, `⚠ Kanban board data replaced by older backup contents:` (`hermes_cli/backup_restore.py:634-643`); Scarf matches only the "Session data" one (`HermesCLIOutcome.swift:3152`).
- Qwen OAuth is labelled discontinued (`hermes_cli/models_catalog_static.py:410`).
- New keys: `whatsapp.web_version`, `platforms.matrix.extra.catch_up_window_seconds`, `approvals.approvers_only`, `secrets.preserve_existing`.
- `sessions_list_revision` change stamp in `state_meta` (`persistence/sqlite/_schema_ddl.py:466-493`) could replace list polling.
- Codex model retirements (`hermes_cli/model_retirement.py:42-49`): Hermes only warns, never rewrites, so no alias.

## D. Verified no-ops (do not re-litigate)

- state.db: every column Scarf names exists at v0.23.6; FTS tables, triggers, `FTS_STORAGE_VERSION = 3` and high-water keys untouched; session `source` and `end_reason` sets unchanged.
- ACP: `COMMANDS` (`acp_adapter/gateway_session_meta.py:28-43`) and `ROUTES` (`gateway_commands.py:281-295`) byte-identical; session_update discriminators, modes, config options, permission shapes, load/resume/list/fork, `hermes acp` argv all in files with empty diffs.
- Release-note slash claims: `/mute` is messaging-only and refused on ACP; `/loop --forever|--later` and `/verbose` run only when typed and are not advertised.
- CLI: empty argparse diffs for cron, gateway, profile, plugins, skills, mcp, config, curator, webhook, backup, tools, pairing, doctor, security, update, dashboard, acp, kanban. `hermes --version` line format unchanged.
- Config: none of the ~170 keys Scarf writes was renamed, moved, removed or re-typed. `_config_version` 54 → 56 (Scarf never reads it).
- Gateway: launch shape, process matcher inputs, `gateway list`/`status` output unchanged. The "default-plugins preflight" runs in Docker, Desktop and `profile create` only, not `gateway start`.
- MCP: `tools/mcp_tool.py` −672 lines is a move to `tools/mcp/client.py`; server keys, argparse, list/test output and the optional-MCP roster unchanged.
- Skills/curator: empty diffs; no bundled skill added, removed or moved.
- Cron: `jobs.json` fields unchanged apart from a nested `unreachable_retry.cause` that Scarf carries in `extra`; CLI and output shapes unchanged.
- Plugins: `plugins list --json` keys and status words unchanged; no new state.
- Models: `modelAliases`, `demotedProviders`, `imageGenModels`, `providerDisplayNameOverrides` need no change.
- Managed scope and FTS sanitizer: no change.

## E. Pre-existing Scarf issues found in passing

- Credential status `dead` is unhandled (`App/Features/CredentialPools/Views/CredentialPoolsView.swift:599-606`); it exists since v0.23.4 (`agent/credential_pool.py:88`) and v0.23.6 `auth list` renders it as "signed out".
- `/reload-skills` help text may never have worked over ACP (no `reload` entry found in the served sets at either tag). Medium confidence.
- Stale Hermes citations in comments: `SettingsViewModel.swift:197`, `HermesRoutableProviders.swift:100`, `ProfileRoutesSection.swift:428-435`, `HermesTool.swift:197,200`, `HermesCLIOutcome.swift:300,690-704`, `RichChatViewModel.swift:1438-1449`.

## F. Proposed scope

Phase 1 — gating (required for v0.23.6 hosts)
1. `isV0235OrLater` / `isV0236OrLater` plus flags: platforms left core (five), memory providers left core (two), live gateway reconcile on `config set`, retired slash names. Capability tests mirroring the v0.23.1–v0.23.4 cluster.
2. Plugin-required notes for the five platforms and two memory providers.
3. Tools tab: show "plugin not installed" instead of an empty list (fixes Yuanbao and Home Assistant too).
4. Platform save: raise the per-key limit, fix the "restart gateway" copy on v0.23.5+, surface the gateway's reply line.
5. Slash names: restore the `/subgoal` notice on v0.23.6+, version the `/reload skills` copy.
6. `profile create` limit to 150 s.
7. Fix `check-hermes-tables.py` for multi-module provider plugins; bump `HERMES_TARGET_TAG`.

Phase 2 — after a real-host pass
8. Items B1–B4 and A7, decided on evidence.
9. Compression-chain subagent exclusion and tip title (A9), credential pool inheritance (A8), `dead` status (E).

Phase 3 — optional additions in section C, each on its own merit.
