---
title: Hermes v1.0.0 Audit Findings
type: note
permalink: scarf/decisions/hermes-v1-0-0-audit-findings
tags: [hermes-v1.0, audit, release-notes]
source_paths: [scripts/check-hermes-tables.py, scarf/Packages/ScarfCore/Sources/ScarfCore/Services/HermesCapabilities.swift, scarf/Packages/ScarfCore/Sources/ScarfCore/Models/OptionalMCPCatalog.swift, scarf/Packages/ScarfCore/Sources/ScarfCore/Models/HermesConfig.swift]
source_paths_inferred: false
source_sha: 42faf70fe43d00c304760adaac26eaf289a045b3
created: 2026-12-09
updated: 2026-12-09
reviewed: 2026-12-21
reviewed_by: audit:claude-code (background)
---

Source-grounded findings from the v0.23.6 → v1.0.0 audit (2026-12-09). No tag sits between the two, so every change lands exactly at v1.0.0. Scarf code was not changed in this pass; scope is awaiting Alan's decision. Full list with file:line and every verified no-op: documents/reports/hermes-v1.0.0-audit.md. NOTE: This audit documents the v1.0.0 release; v1.0.1–v1.0.8 introduced additional capability flags and features (see HermesCapabilities.swift:3107–3136).

## Observations
- [fact] Hermes v1.0.0 deleted the built-in MCP catalog: optional-mcps/ and hermes_cli/mcp_catalog.py are gone and `mcp catalog`, `mcp install`, `mcp picker` are no longer subparsers (hermes_cli/subcommands/mcp.py:21-66). Scarf's hasMCPCatalog has a floor of 0.15.0 and no ceiling, so Browse catalog and the OAuth preset add path fail on a 1.0.0 host #mcp #audit
- [fact] delegation.max_iterations defaults to None (unlimited) at v1.0.0, was 250 (hermes_cli/config_defaults.py:1308); migration 56→57 deletes a stored 250. Scarf reads an absent key as 250 and its stepper has no Unlimited #config
- [fact] Google/Gemini left core at v1.0.0 for the `google` catalog plugin (LEFT_CORE row, hermes_cli/left_core_migration/rows.py:224-239; ids in provider_use.py:124-127), installed by default (plugin-catalog/google.yaml default ">=1.0.0"). check-hermes-tables.py --tag v1.0.0 fails the provider-env-vars and routable-providers lanes until Google is modelled like Copilot #providers
- [gotcha] The v1.0.0 release notes are cumulative: they re-announce v0.23.x changes as new, say hermes_state is gone (the file is byte-identical; schema lives in persistence/sqlite/), and never mention the MCP catalog deletion #release-notes
- [fact] Schema at v1.0.0: one additive nullable column sessions.project_id (persistence/sqlite/_schema_ddl.py:256); SCHEMA_VERSION 34→35 is data-only. The release date string is still 2026.9.24, so flags key on semver; Scarf's SemVer compare handles major 1 #schema #versioning

## Relations
- relates_to [[Hermes v0.23.6 Audit Findings]]
- relates_to [[Hermes Version Compatibility Target]]
- relates_to [[Hermes Release Audit Process]]
