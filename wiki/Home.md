---
title: Home
type: note
permalink: scarf-wiki/home
updated: 2026-12-21
created: 2026-05-29
---

# Scarf

**The native Mac & iOS app for the [Hermes AI agent](https://github.com/NousResearch/hermes-agent).** Full visibility into what Hermes is doing, when, and what it creates — on your Mac against one local install or many remote ones, and from your iPhone over SSH with **ScarfGo**.

**Latest release:** [v3.10.1](https://github.com/awizemann/scarf/releases/tag/v3.10.1) — **GPT-Live calls start again, and Hermes v1.0.8 support.** Hermes v0.23.6 moved its voice code, so GPT-Live calls from Scarf could not start on that version or later; now they can. Settings saves share Hermes's own lock files, the Hermes Proxy screen can copy the proxy's API key, and the dashboard opens through its one-use sign-in link. Kanban descriptions and comments show formatted Markdown, and one-line `model:` settings no longer reopen the model picker on every chat. All earlier versions: [Release Notes Index](Release-Notes-Index).

**Mobile:** [Download ScarfGo on the App Store](https://apps.apple.com/us/app/scarfgo/id6763763341) — free. Prefer beta builds? [Join the public TestFlight](https://testflight.apple.com/join/qCrRpcTz). See [ScarfGo](ScarfGo) for the feature tour and [ScarfGo Onboarding](ScarfGo-Onboarding) for the one-minute SSH setup.

**Targets Hermes:** v1.0.8, with surfaces gated on their own floors (the v1.0.1–v1.0.8 set — proxy API key and dashboard sign-in link on v1.0.1, voice defaults on v1.0.3, GPT Image 1.5 retired on v1.0.5, cron jitter on v1.0.8; the v1.0.0 set — MCP presets in place of the removed catalog, the Unlimited sub-agent step limit, Google / Gemini as a default plugin — on v1.0.0; the v0.23.5–v0.23.6 set — plugin notes for platforms and memory providers that left core, retired slash names, the gateway's reply after a platform save — on v0.23.5 or v0.23.6 each; the v0.23.1–v0.23.4 patch set — clarify timeout, webhook signature and masked secret, cron wrap_response, gateway restart-when-idle, cache TTL auto — on v0.23.1, v0.23.2 or v0.23.3 each; the v0.23 set — reasoning/service-tier chat options, cron cancel and catch-up, plugin Update All/auto-update, Copilot and Camofox as plugins — on v0.22.3, v0.22.6 or v0.23.0 each) — Hermes Voice playback and chained voice conversation on v0.20.1+, GPT-Live on v0.21.3, multiplex-by-default routing on v0.21.4, parked profiles on v0.21.5, strict config loading and the first plugin moves on v0.21.6, gateway-backed chat, chat `/undo` and `/retry`, and the live-session stop/restart guard on v0.22.3 (and the one-release v0.22.1). Everything newer than a host's version is capability-gated or schema-detected — Hermes v0.6.0 through v1.0.0 hosts keep working exactly as before, with newer-only surfaces hidden gracefully. History: [Hermes Version Compatibility](Hermes-Version-Compatibility).

**Available in:** English, Simplified Chinese (zh-Hans), German (de), French (fr), Spanish (es), Japanese (ja), Brazilian Portuguese (pt-BR). See [Localization](Localization). _ScarfGo is English-only in v1._

## Quick links

- [Installation](Installation) — download, first launch, system requirements (Mac)
- **[ScarfGo](ScarfGo)** — the iPhone companion (free on the App Store; TestFlight for betas)
- **[ScarfGo Onboarding](ScarfGo-Onboarding)** — SSH keys, paste-public-key, connection test
- [Platform Differences](Platform-Differences) — Mac vs iOS feature matrix
- [First Run](First-Run) — what Scarf expects in `~/.hermes/`
- [Projects & Profiles](Projects-and-Profiles) · [Mini-Apps](Mini-Apps) · [Fleet & Portfolio](Fleet-and-Portfolio) — the Projects cockpit
- [Project Templates](Project-Templates) — `.scarftemplate` bundles, install / export / author
- **[Slash Commands](Slash-Commands)** — author project-scoped slash commands (v2.5+)
- **[Hermes Proxy](Hermes-Proxy)** — OpenAI-compatible local server for Codex / Aider / Cline / VS Code Continue (v2.9+, Hermes v0.14+)
- **[Design System](Design-System)** — ScarfColor / ScarfFont / components reference
- [Architecture Overview](Architecture-Overview) — MVVM-F, services, transport, ScarfCore
- [Performance Monitoring](Performance-Monitoring) — ScarfMon: opt-in perf instrumentation
- [Servers & Remote](Servers-and-Remote) — adding remote Hermes hosts over SSH
- [Localization](Localization) — supported languages + how to contribute a new one
- [Release Notes Index](Release-Notes-Index) — every version's notes
- [Troubleshooting: Update "improperly signed"](Troubleshooting-Sparkle-Update) — recovery if Sparkle rejects an update
- [Privacy Policy](Privacy-Policy) · [Support](Support) — what data the apps access; how to get help
- [Wiki Maintenance](Wiki-Maintenance) — how this wiki is edited and kept in sync

## What Scarf does

Scarf mirrors Hermes's surface area through a sidebar UI, with **Projects first** — selecting a project opens a unified cockpit (Dashboard, Sessions, Board, Site, Context, Cron, Memory, Secrets, Templates, Slash, Mini-apps, Fleet):

- **Projects** — cockpit, agent-generated dashboards, Kanban, mini-apps, fleet drift + apply.
- **Monitor** — Dashboard, Insights, Sessions, Activity. See what Hermes is doing.
- **Interact** — Chat (ACP rich chat + real terminal), Memory, Curator, Skills.
- **Configure** — Platforms, Personalities, Quick Commands, Credential Pools, Plugins, Webhooks, Profiles, Models, Hermes Proxy.
- **Manage** — Tools, MCP Servers, Messaging Gateway, Cron, Health, Logs, Settings.

Capability-gated sections (Kanban, Curator, Models, Proxy, and many settings) appear only when the connected host's Hermes version supports them.

Scarf 2.0+ is a multi-window app — one window per Hermes server, local or remote. Remote hosts are reached over plain SSH using your existing `~/.ssh/config`, agent, ProxyJump, and ControlMaster.

## Project status

Open-source (MIT), actively maintained. See [Roadmap](Roadmap) for what's coming.

---
_Last updated: 2026-12-21 — Scarf 3.10.1 (GPT-Live fix, Hermes v1.0.8 support)._
