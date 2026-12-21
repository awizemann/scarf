---
title: Hermes v0.23.6 Audit Findings
type: note
permalink: scarf/decisions/hermes-v0-23-6-audit-findings
tags: [hermes-v0.23, audit, release-notes]
source_paths: [scripts/check-hermes-tables.py, scarf/Packages/ScarfCore/Sources/ScarfCore/Services/HermesCapabilities.swift, scarf/Packages/ScarfCore/Sources/ScarfCore/ViewModels/RichChatViewModel.swift]
source_paths_inferred: false
source_sha: b508a385e77c4c7b2c3ed1ff2c09f115451ed535
created: 2026-12-05
updated: 2026-12-05
reviewed: 2026-12-21
reviewed_by: audit:claude-code (background)
---

Source-grounded findings from the v0.23.5 + v0.23.6 audit (2026-12-05), kept so the next audit does not re-derive them. Full list with file:line, including every verified no-op: documents/reports/hermes-v0.23.6-audit.md.

## Observations
- [fact] hermes_cli/left_core_migration/rows.py (LEFT_CORE; a single file hermes_cli/left_core_migration.py through v0.23.5) is the one table of everything that left Hermes core for a plugin. Diffing its rows between tags is the fastest way to find a left-core move; at v0.23.6 it added dingtalk, wecom, wecom_callback, weixin, qqbot, feishu, google-meet, teams-pipeline #audit
- [gotcha] The v0.23.6 release notes were wrong three ways: they named four platforms (WeCom also moved), said ByteRover and RetainDB were removed (they moved to catalog plugins with auto-install), and said Feishu is installed by default (plugin-catalog/feishu.yaml is default: false at the tag) #release-notes
- [fact] Over gateway-backed ACP only slash.exec (gateway/session_commands.py) and the messaging path (gateway/run_inbound.py) answer a retired or unknown slash name; a chat prompt goes through prompt.submit (gateway/session_controls.py submit), which never inspects the text, so anything acp_adapter/gateway_server.py _slash_command does not resolve reaches the model #acp
- [gotcha] hermes --version reports date 2026.9.24 at v0.23.4, v0.23.5 and v0.23.6 (hermes_cli/__init__.py __release_date__), so a flag in this range can only key on semver #versioning
- [fact] From v0.23.5 the gemini and solstice provider plugins are one plugins/model-providers/google package whose profiles live in api_key.py and account.py, and the google→gemini alias moved from the static _PROVIDER_ALIASES table onto the plugin profile; check-hermes-tables.py now follows sibling-module imports and counts a profile's own aliases #providers

## Relations
- relates_to [[Hermes v0.23.6 Compatibility Decisions]]
- relates_to [[Hermes Release Audit Process]]


## Live pass on a real v0.23.6 host (2026-12-05, scarf-ui VM, Hermes installed by its own installer)
- [fact] `hermes tools list --platform feishu` prints `✗ Unknown platform 'feishu'. Valid: …` and exits 0; `plugins/platforms/` has no feishu, qqbot, weixin, dingtalk, wecom or yuanbao. Matches S3 and S4. #confirmed
- [fact] `hermes config set` contacts the running gateway only for an env key a platform owns (`TELEGRAM_BOT_TOKEN`, `FEISHU_APP_ID`) or a `platforms.*` / `gateway.*` path (`hermes_cli/gateway_platform_live.py` `_can_change_a_platform`). A dotted key such as `telegram.require_mention` never does. When the gateway answers but changed nothing, no line is printed, so Scarf keeps its older "restart gateway to apply" message there. #confirmed
- [fact] Real replies seen: `Running gateway is starting telegram (still connecting)`, `⚠ Running gateway could not start telegram: see \`hermes logs\``, `Running gateway does not serve Feishu / Lark yet. … install it with \`hermes plugins install feishu\`.` All three parse as S5 expects; pinned in `HermesConfigSetGatewayReplyTests.realHostOutputs`. "applied it now" was not seen live (needs a real bot token). #confirmed
- [fact] The installed chat adapter's `_slash_command("/subgoal add x")` returns None while `/verbose`, `/retry`, `/title` return their names; `RETIRED_COMMANDS` has 27 entries and the notice is "`/subgoal` is now `/goal add`." Matches S6. #confirmed
- [gotcha] **Missed by the source audit:** from v0.23.6 `hermes sessions list` and `browse` leave out sessions from cron, webhook, push, kanban, tool and one-shot sources and sessions with no messages, unless given `--all` (`hermes_cli/sessions_cmd.py` `_AUTOMATED_SOURCES`, `_listing_scope`). The Scarf app never runs `sessions list` (it reads state.db), so no product change. `scripts/ui-fixture/make-ui-fixture.sh` counted 0 seeded sessions and now passes `--all` when the tag offers it. #gotcha

- [fact] VM gate at v0.23.6, commit 32e88453 (2026-12-05): Smoke PASS, Full PASS (21 passed, 0 failed), Live 15 of 17 passed in-plan; the two failures (`ChatJourneyUITests/testKanbanChipCountFollowsTheChatAndCountsReview`, the known in-plan flake, and `ParallelChatsLiveUITests/testApprovalRaisedBehindTheBudgetSheetAppearsWhenItCloses`, "Timed out while evaluating UI query") both passed when rerun alone. That Live run also left a loopback-remote gateway (`gateway run --quiet --idle-exit`) alive in the guest, which kept its run folder; killed by hand. #confirmed #flaky
