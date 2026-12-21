---
id: t-abc4433f
title: Audit Hermes v1.0.1 to v1.0.8 against Scarf
status: done
added: 2026-12-20
priority: high
---

## Description

Scarf 3.10.0 targets Hermes v1.0.0 (2e0157dd). Bring it to v1.0.8 (a6a70598, published 2026-12-20). Work happens on the Personal account (Alan, 2026-12-20: the project moved there from Friday).

Already known from the diff: hermes_state.py change is prune cleanup only; tools/mcp_tool.py and curator.py are byte-identical; provider alias, env-var and routable tables pass at v1.0.8 (6/8 lanes; lanes 3 and 4 need a models.dev cache). acp_adapter changed (8 files, +372/-68).

Goal: a source-cited report, then only the changes v1.0.8 forces plus cheap clear wins.

## Plan

1. Three read-only audits, one per surface group: (a) chat wire, schema, sessions, gateway; (b) CLI commands, MCP, cron, kanban, skills; (c) config keys, providers, platforms, plugins.
2. Report in documents/reports/hermes-v1.0.8-audit.md; one Memophant task per code slice.
3. Build on branch feat/hermes-v108-parity, gated per charter C1.
4. Tests, UI gate against a live v1.0.8 in the VM, fresh-eyes audit, commit, merge to main locally.

Blast radius: HermesCapabilities flags, ACP client and chat view model, config readers, check-hermes-tables.py target tag. Older hosts must render exactly as before.

## Artifacts



