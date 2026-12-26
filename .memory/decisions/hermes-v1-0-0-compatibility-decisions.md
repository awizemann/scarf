---
title: Hermes v1.0.0 Compatibility Decisions
type: note
permalink: scarf/decisions/hermes-v1-0-0-compatibility-decisions
tags: [hermes-v1.0, compatibility, capability-gating]
source_paths: [scarf/Packages/ScarfCore/Sources/ScarfCore/Services/HermesCapabilities.swift, scarf/Packages/ScarfCore/Sources/ScarfCore/Services/HermesLeftCorePlugin.swift, scarf/Packages/ScarfCore/Sources/ScarfCore/Models/OptionalMCPCatalog.swift, scarf/Packages/ScarfCore/Sources/ScarfCore/Services/HermesCLIOutcome.swift, scarf/Packages/ScarfCore/Sources/ScarfCore/Models/HermesConfig.swift, scarf/scarf/Features/Settings/Views/Tabs/AdvancedTab.swift, scripts/check-hermes-tables.py]
source_paths_inferred: false
source_sha: 42faf70fe43d00c304760adaac26eaf289a045b3
created: 2026-12-10
updated: 2026-12-10
reviewed: 2026-12-21
reviewed_by: audit:claude-code (background)
---

Parity work for Hermes v1.0.0 (tag 2026-12-08), branch feat/hermes-v100-parity, 2026-12-09 to 12-10. Audit: documents/reports/hermes-v1.0.0-audit.md; outcome and commit list: documents/reports/hermes-v1.0.0-outcome.md. Source-audited at the tag and checked on a live v1.0.0 install in the scarf-ui VM (UI gate Smoke/Full/Live all pass). No ACP wire change; state.db gained only sessions.project_id, which Scarf does not read. Note: v1.1.0 support added 2026-12-24 (see v1.1.0 decisions tracked separately).

## Observations
- [decision] Hermes v1.0.0 deleted its MCP catalog (mcp catalog/install/picker). hasMCPCatalog is a window ending at 1.0.0 and hasMCPCatalogRemoved marks removal apart from never-had; on those hosts a catalog preset goes through the existing OAuth direct writer (HermesMCPInstallVerdict.installIdentifier returns nil) and OptionalMCPCatalog.entries(for:) keeps only entries with a URL and no install prompts, shown as MCP Presets #mcp
- [decision] delegation.max_iterations defaults to no cap at v1.0.0; on hasDelegationUnlimitedDefault hosts an unset key shows Unlimited and the stepper range opens to 0...500, writing 0 (Hermes resolve_turn_limit reads 0, negative and null as unlimited; confirmed stored as integer 0 on a live host). Same pattern as agent.max_turns; the 500 ceiling is Scarf's own #settings
- [decision] HermesLeftCorePlugin is the one table of providers that left core for a plugin: a Copilot row (hasCopilotLeftCore) and a Google row (hasGoogleLeftCore, v1.0.0). Routing, model roster, credential hint, OAuth error hint and PluginRequiredNote all ask it. Add a row here for the next provider that leaves core; check-hermes-tables.py reads each row's names from the tag #providers
- [gotcha] Each row carries installedByDefault, the answer used before any probe of the host: Google true (a default plugin on v1.0.0, present and under plugins.enabled on a fresh install), Copilot false (opt-in). ScarfGo never probes, so this default is its only answer #providers
- [constraint] Not done at v1.0.0: google-ai-ultra and google-account are plugin provider ids missing from HermesRoutableProviders; the ACP change that closes a permission card on cancel was not exercised (approve flows pass live); audit sections B and C are deferred to tasks #hermes-v1.0

## Relations
- relates_to [[Hermes v0.23.6 Compatibility Decisions]]
- relates_to [[Hermes v1.0.0 Audit Findings]]
- relates_to [[Hermes Capability Gating Pattern]]
- relates_to [[Hermes Version Compatibility Target]]
