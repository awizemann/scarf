---
id: t-af5f41d2
title: v0.23.6 S1: version predicates + three left-core/retired flags
status: done
added: 2026-12-05
priority: high
---

## Description

Branch feat/hermes-v0236-parity. Plan: documents/plans/hermes-v0.23.6-parity-plan.md. Audit: documents/reports/hermes-v0.23.6-audit.md (A1, A3, A5).

Add to HermesCapabilities.swift: isV0235OrLater, isV0236OrLater, and three v0.23.6 flags — five platforms left core (feishu, qqbot, weixin, dingtalk, wecom incl. wecom_callback), memory providers retaindb/byterover left core, slash names retired. Add a HermesCapabilitiesV0236Tests suite mirroring the V0234 one: version-line parse, all on at v0.23.6, all off at v0.23.5 and v0.23.4, still on at a later patch.

Done when: suite passes, existing capability suites pass, no existing flag changed.

## Plan



## Artifacts



