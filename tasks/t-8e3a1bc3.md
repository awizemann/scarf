---
id: t-8e3a1bc3
title: Verify a cancelled permission card on Hermes v1.0.0
status: todo
added: 2026-12-10
priority: low
---

## Description

Hermes v1.0.0 closes a permission card when the question is answered elsewhere or times out (`_ask_card`, acp_adapter/gateway_server.py:1140-1150 @ v1.0.0; the tool_call update arrives as failed). Not traced: what Scarf does with a pending approval sheet when the request is cancelled under it.

Known: both live approval journeys (ParallelChatsLiveUITests) pass on a real 1.0.0 host, so normal approve flows work. The cancel path was not triggered; it needs a purpose-built scenario (answer the same request from a second client, or let it time out).

## Plan



## Artifacts



