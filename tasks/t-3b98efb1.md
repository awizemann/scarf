---
id: t-3b98efb1
title: v0.23.6 S3: plugin-required notes for 5 platforms + 2 memory providers
status: done
added: 2026-12-05
priority: high
---

## Description

Branch feat/hermes-v0236-parity. Audit A1, A3. Needs S1.

On v0.23.6+ hosts, Feishu, QQ Bot, Weixin, DingTalk and WeCom panels and the Memory tab (retaindb, byterover) say the feature comes from a catalog plugin, reusing PluginRequiredNote and the Yuanbao/Home Assistant precedent. Older hosts unchanged. Rewrite scarfTests/PluginsLeftCoreS6Tests.swift:31 for the new floor.

Done when: tests cover both sides of the floor for all seven, app builds, roster rows not removed or reordered.

## Plan



## Artifacts



