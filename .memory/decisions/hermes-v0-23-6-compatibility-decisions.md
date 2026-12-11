---
title: Hermes v0.23.6 Compatibility Decisions
type: note
permalink: scarf/decisions/hermes-v0-23-6-compatibility-decisions
tags: [hermes-v0.23, compatibility, capability-gating]
source_paths: [scarf/Packages/ScarfCore/Sources/ScarfCore/Services/HermesCapabilities.swift, scarf/Packages/ScarfCore/Sources/ScarfCore/Services/HermesCLIOutcome.swift, scarf/Packages/ScarfCore/Sources/ScarfCore/Models/HermesToolsList.swift, scarf/Packages/ScarfCore/Sources/ScarfCore/ViewModels/RichChatViewModel.swift, scarf/scarf/Features/Platforms/ViewModels/PlatformSetup/PlatformSetupHelpers.swift, scarf/scarf/Features/Profiles/ViewModels/ProfilesViewModel.swift, scripts/check-hermes-tables.py]
source_paths_inferred: false
source_sha: 8c615e9c6945bc388d1b1279f44fdcc09bf8377c
created: 2026-12-05
updated: 2026-12-05
reviewed: 2026-12-10
reviewed_by: audit:claude-code (background)
---

Audit of v0.23.4 → v0.23.5 → v0.23.6 (2026-12-05), branch feat/hermes-v0236-parity, seven slices. Full report: documents/reports/hermes-v0.23.6-audit.md; plan: documents/plans/hermes-v0.23.6-parity-plan.md. No state.db or ACP wire change. Source-audited only: no v0.23.6 host was exercised, follow-ups in task t-e49a63bf.

## Observations
- [decision] Three flags at v0.23.6 only (hasV0236PlatformsLeftCore, hasCatalogRetainDBByteRover, hasRetiredSlashCommands) plus HermesCapabilities.platformPlugin(for:), the one lookup for which catalog plugin provides a gateway platform on this host (feishu, qqbot, weixin, dingtalk, wecom, wecom_callback→wecom, yuanbao, homeassistant) #capability-gating
- [decision] Where Hermes prints the answer, Scarf reads the text instead of adding a version flag: HermesConfigSet.gatewayReply(output:) for the v0.23.5 live gateway apply after config set, HermesToolsList.isUnknownPlatformRefusal for a platform whose plugin is missing. Older hosts never print those lines so they stay identical with nothing to maintain #capability-gating
- [decision] Retired slash names (RETIRED_COMMANDS, 27 at v0.23.6) are caught in RichChatViewModel.clientSideSlashCommand through the existing .cliOnly path and answered with Hermes's own rename notice, because over ACP they fall through prompt.submit to the model; a project or global Scarf command of the same name is exempt via isScarfCommand #chat
- [decision] Timeouts raised for every host with no gate: platform config set 15 → 30 s per key (Hermes waits up to 15 s on the gateway), profile create 60 → 150 s (default-plugins pass up to 120 s). A gateway-reported problem after a save uses OutcomeMessage.unconfirmed so Hermes's reason stays on screen #timeouts
- [constraint] The v0.23.6 left-core moves are modelled as v0.23.6-or-later because it was the newest tag; the next audit must confirm the five platforms and two memory providers stayed out of core (a patch tag once restored a removed surface) #hermes-v0.23

## Relations
- relates_to [[Hermes v0.23.4 Compatibility Decisions]]
- relates_to [[Hermes Capability Gating Pattern]]
- relates_to [[Hermes Version Compatibility Target]]
