---
id: t-ce62dec3
title: Cut v3.10.1, then answer #152 and #158
status: done
added: 2026-12-20
priority: high
---

## Description

main is pushed (a6d77482) with release notes and README for v3.10.1. Alan runs the cut; steps are in documents/plans/2026-12-21-v3.10.1-release-prep.md. After it is out, reply on #152 and #158 and close #152. (Personal account)

## Plan



## Artifacts

2026-12-21 (Personal account): v3.10.1 published 23:34 UTC, both zips attached, appcast build 83 signed. Two gate runs failed first: a VM graphics-driver lockup (WindowServer stuck in the paravirtual GPU), then two Live tests that were model and timing problems; fixed in tests only, commit 42faf70f (Live 17 passed / 1 skipped). Replied on #152 (closed) and #158 (already closed). ScarfGo TestFlight build still separate.

