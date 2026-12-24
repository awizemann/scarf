---
title: Hermes v1.1.0 compatibility decisions
type: note
permalink: scarf/decisions/hermes-v1-1-0-compatibility-decisions
tags: [hermes, compatibility, v1.1.0]
source_paths: [scarf/Packages/ScarfCore/Sources/ScarfCore/Services/HermesCapabilities.swift, scripts/check-hermes-tables.py]
source_paths_inferred: false
source_sha: 206bd95e572d6ad5945a8e603b5bcb2e34b6e7d5
created: 2026-12-23
updated: 2026-12-23
---

Audit 2026-12-23 (full findings: documents/reports/hermes-v1.1.0-audit.md). Shipped on branch feat/hermes-v110-parity, commit 206bd95e, not pushed.

## Observations
- [fact] v1.1.0 left state.db schema and the ACP wire unchanged; the -2,673 line acp_adapter diff deleted the dead in-process server #hermes
- [decision] v1.1 flags (isV110OrLater): skills.sh/ClawHub unsearched, revoked/source_unsearched statuses, plugin running-elsewhere refusal, curator purge partial exit, cron.proactive, privacy.private_account_usage, approvals.shared_chat_always #capabilities
- [decision] hasFileMutationVerifier is a window v0.14 to v1.0.8; removed at v1.1.0 #capabilities
- [decision] Skipped approvals.tools (needs an editor), webapp.isolate_listener and plugins.system_prompt_sections_max_chars (internal tuning) #scope
- [gotcha] Most v1.1.0 release-note 'new' items (Gemini/Copilot left core, MCP catalog removal, lsp off, prompt suggestions, new models) were already in v1.0.8 source #hermes

## Relations
- relates_to [[Hermes Version Compatibility Target]]
