---
title: v3.9.2 release cut: what stopped release.sh seven times and the fixes
type: note
permalink: scarf/operations/v3-9-2-release-cut-what-stopped-release-sh-seven-times-and
tags: [release, gate]
source_paths: [scripts/release.sh, scripts/ui-gate-vm.sh, scarf/scarfTests/MCPYAMLMapKeyP19Tests.swift, scarf/scarfUITests/CronKanbanJourneyUITests.swift]
source_paths_inferred: false
source_sha: b508a385e77c4c7b2c3ed1ff2c09f115451ed535
created: 2026-12-08
updated: 2026-12-08
reviewed: 2026-12-21
reviewed_by: audit:claude-code (background)
---

Scarf v3.9.2 published on 2026-12-08 on the eighth run of `./scripts/release.sh 3.9.2`. Each earlier stop had a different cause; none was a product bug. This note records the causes so the next cut does not rediscover them.

## Observations
- [gotcha] The `scarf-notary` login sits in the data-protection Keychain, so `notarytool` reports the profile as 'not set up' whenever the Mac screen is locked. The profile is not missing: unlock the Mac and keep it awake (`caffeinate -dimsu`) for the whole ~90 minute run #release #notary
- [gotcha] Memophant's background audit restamps `.memory` notes and makes release.sh's clean-tree preflight fail. Stash `.memory` before the run and restore it after; never commit it #release
- [gotcha] A Hermes v0.23.6 gateway started for the loopback remote home runs as launchd job `com.nousresearch.hermes.runtime.<hash>` and recreates the gate's run directory, so ui-gate-vm.sh cleanup boots those jobs out before sweeping (commit 1eba7232) #gate
- [gotcha] A unit test that feeds a Python helper through a stdin Pipe can hang the suite for hours; MCPYAMLMapKeyP19Tests now feeds it from a temp file (commit 821ae385). About ten other test files still use the pipe pattern. Check a long run's log rather than trusting silence #testing
- [gotcha] Hermes v0.23.6 runs a kanban dispatcher inside the gateway that hands assigned cards to real workers, so a UI test that needs a card to stay put must create it Unassigned (commit 4a632ead). Live-plan failures on deepseek-v4-flash are usually model wording and pass when rerun alone #gate

## Relations
- relates_to [[Build and Release Workflow]]
- relates_to [[Scarf UI gate runs in the scarf-ui Tart VM]]
