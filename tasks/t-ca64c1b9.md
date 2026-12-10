---
id: t-ca64c1b9
title: Post gh#150 retest comment once ScarfGo clears Apple review
status: todo
added: 2026-12-08
---

## Description

gh#150 (slow chat open in ScarfGo, reporter slydlake). The fixes are in the code from v3.9.1 (4e80a38f, 683ae28e) plus the connection-error fix in v3.9.2 (7adadfbe). The reporter is on iOS, so hold the comment until the ScarfGo build is approved (in Apple review as of 2026-12-08).

Draft, fill in the build and channel:

ScarfGo **[version/build]** is out on **[TestFlight / the App Store]** with the changes for this.

- **The model check is remembered per server.** Before, ScarfGo asked Hermes whether a model was configured before every chat, which on a Docker install meant starting Hermes from cold up to twice. It now asks once and shows "Connecting…" right away.
- **Reopening an old chat does one database lookup** instead of several.
- **If the server can't be reached, ScarfGo says so** instead of showing the "no model set up" sheet.

Could you retest opening an existing chat and starting a new one, and tell me roughly how long each takes now? Hermes's own part was about 6 seconds in your log, so that is the floor on your setup.

If it is still slow, these would help me find the rest:
- Does Hermes run in Docker on that host, or is it installed directly?
- Which Hermes version is it?
- If you have the Mac app connected to the same host, are chats slow to open there too?

Before posting: confirm the approved build actually contains those three commits, and check where the per-step timing can be seen so the reporter can send it.

## Plan



## Artifacts



