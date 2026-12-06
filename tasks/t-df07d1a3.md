---
id: t-df07d1a3
title: v0.23.6 S2: check script reads multi-file provider plugins
status: done
added: 2026-12-05
priority: high
---

## Description

Branch feat/hermes-v0236-parity. Audit A10.

At v0.23.5 Hermes merged plugins/model-providers/gemini and /solstice into /google, which declares its profiles in api_key.py and account.py and registers them from __init__.py. scripts/check-hermes-tables.py reads only __init__.py, so --tag v0.23.6 reports gemini/google/solstice as gone (2 FAILs) though names, aliases and env vars are unchanged.

Fix the script to follow a plugin's sibling modules, bump HERMES_TARGET_TAG to v0.23.6, update the README "Current target" line the tag test pins, add script tests.

Done when: unit tests pass; --tag v0.23.6 exits 0 with every lane run; --tag v0.23.4 still exits 0.

## Plan



## Artifacts



