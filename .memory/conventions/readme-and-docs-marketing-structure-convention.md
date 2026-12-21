---
title: README and docs marketing structure convention
type: note
permalink: scarf/conventions/readme-and-docs-marketing-structure-convention
source_paths: [README.md, wiki/Home.md, site/landing/index.html]
source_paths_inferred: false
source_sha: 42faf70fe43d00c304760adaac26eaf289a045b3
created: 2026-08-13
updated: 2026-10-05
reviewed: 2026-12-21
reviewed_by: audit:claude-code (background)
---

## Observations
- [convention] README.md carries ONLY the latest release's "What's New" section (4-6 bullets + link). All older versions live exclusively in the wiki Release-Notes-Index. Release prep must REPLACE the What's New section, never stack a new one on top. #readme #releases
- [convention] Same rule for wiki/Home.md: one "Latest release" paragraph + Release-Notes-Index link — no Previous/Earlier release stack.
- [done] Convention maintained through Scarf v3.10.1 and Hermes v1.0.8. Initial enforcement on 2026-09-26 (trimmed to latest-only rule standing in release runbook); every release since has followed the pattern (v3.7.0, v3.7.1, v3.8.0, v3.9.1, v3.9.2, v3.10.0, v3.10.1 with their one-section format + release notes link). The `scarf-release-prep` skill enforces it. #releases
- [positioning] Canonical one-liner still has alignment drift (2026-08-13 baseline, still present as of 2026-12-21): README.md line 8 correct: "The native Mac & iOS app for your Hermes AI agent." Wiki/Home.md line 11 says "for **the**" (missing "your"); site/landing/index.html h1 starts "Native" (missing "The"). All three should align to README's canonical form. #marketing
- [structure] README order: hero → Why Scarf (5 value-prop bullets) → ScarfGo → Privacy → What's New (latest only) → Features (matching real sidebar order: Projects first, then Monitor/Interact/Configure/Manage, ⚙ marks capability-gated) → multi-server → requirements/compat → install → dashboards → architecture → releases → contributing → support → license.
- [fact] Canonical Hermes upstream repo (verified 2026-12-06): github.com/NousResearch/hermes-agent. The earlier "hermes-ai/hermes-agent" was wrong (404); awizemann/hermes-agent is Alan's personal fork, never user-facing. Scarf's links updated to NousResearch throughout (README line 8, site/landing.html lines 72, 96 verified). Install anchor is #quick-install (upstream README "## Quick Install"); there is no #installation. In-app docs links should use hermes-agent.nousresearch.com/docs/...; verify against upstream before shipping. #links #hermes
- [gotcha] Marketing facts drift because they're hand-copied into five places: site/landing/index.html (visible FAQ AND its JSON-LD copy), site/landing/llms.txt, README.md, the wiki, and the hand-rendered gh-pages privacy page. Check claims against the source (project.pbxproj, ScarfBrand.xcassets, analytics code), not against each other. #site

## Relations
- relates_to [[Release Distribution and Updates]]
- relates_to [[Hermes Version Targeting Strategy]]
