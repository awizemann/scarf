---
title: Hermes v1.0.8 Compatibility Decisions
type: note
permalink: scarf/decisions/hermes-v1-0-8-compatibility-decisions
tags: [hermes, compatibility]
source_paths: [scarf/Packages/ScarfCore/Sources/ScarfCore/Services/HermesCapabilities.swift, scripts/check-hermes-tables.py, scarf/scarfUITests/ConfigJourneyUITests.swift]
source_paths_inferred: false
source_sha: 3129b7225f64cc35fae13d4588211f3b16e1abf0
created: 2026-12-20
updated: 2026-12-20
reviewed: 2026-12-24
reviewed_by: audit:claude-code (background)
---

Cycle of 2026-12-20, from v1.0.0 (2e0157dd) to v1.0.8 (a6a70598). No state.db column Scarf reads changed and nothing new in ACP goes unhandled. Findings with file and line: documents/reports/hermes-v1.0.8-audit.md. Results: documents/reports/2026-12-20-session-outcome.md. The project moved from the Friday account to Alan's Personal account on this date.

## Observations
- [decision] Scarf shares Hermes's own config.yaml.lock and .env.lock and keeps its private locks in .config.yaml.scarf-lock and .env.scarf-lock, because Hermes v1.0.4 leaves config.yaml.lock on disk and an exclusive create then failed for up to 30 seconds #config
- [gotcha] Hermes v0.23.6 moved tools.voice_live to speech.voice.live, so GPT-Live calls could not start from any shipped Scarf on v0.23.6 or later; the host script imports the new path first, then the old one #voice
- [decision] GPT-Live is forced onto the OpenAI API key: from v1.0.3 Hermes prefers a ChatGPT sign-in whose protocol Scarf does not speak, so the call would connect and do nothing #voice
- [decision] From v1.0.1 the proxy needs its own API key (Scarf offers Copy API key, and refuses a linked file or one over 4096 bytes) and the dashboard opens through Hermes's one-use sign-in link #security
- [fact] Plugin auto-update is on by default from v1.0.4 when plugins.auto_apply is unset, so a test must read the switch and not the config file for the starting state #testing

## Relations
- relates_to [[Hermes Version Compatibility Target]]
- relates_to [[GPT-Live session exchange runs as a host script, not via the Hermes dashboard]]
