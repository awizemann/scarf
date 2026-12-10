---
id: t-ee5df9f4
title: v1.0.0 S2: sub-agent step limit defaults to Unlimited
status: done
added: 2026-12-09
priority: high
---

## Description

Depends on S0. Files: ScarfCore Models/HermesConfig.swift (:783-786, :1517-1520), Parsing/HermesConfig+YAML.swift, scarf/scarf/Features/Settings/Views/Tabs/AdvancedTab.swift (:131), .../ViewModels/SettingsViewModel.swift (:1496), tests HermesCheckpointDelegationDefaultsTests / HermesV0204ConfigTests.
- On hasDelegationUnlimitedDefault hosts an absent, null, 0, -1 or "unlimited" delegation.max_iterations reads as Unlimited (Hermes resolve_turn_limit, hermes_cli/config.py:1579).
- The row offers Unlimited the same way agent.max_turns does (HermesConfig.swift:1394-1420, AgentTab.swift:23-27). Reuse that pattern; do not add a second one.
- Older hosts keep 250 and the 1...500 stepper.
Done: unit tests for read and write on both sides of the flag; the Settings row shows Unlimited on a 1.0.0 host.

## Plan



## Artifacts



