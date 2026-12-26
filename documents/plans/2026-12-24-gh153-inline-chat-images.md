# gh#153 — Inline images in Hermes chat replies (Mac + ScarfGo)

Design by @johnkiniston (issue #153); he handed it to us 2026-12-22. Credit him in the release notes.
Plan written 2026-12-24, Personal account. Hermes v1.1.0 re-checked: replies are still text only (`acp_adapter/content.py`, `gateway_reply`), so client-side parsing is the right approach.

## Goal
Settled assistant bubbles show images inline: markdown images, `MEDIA:<path>` tags, bare image paths, and ACP image blocks if Hermes ever sends them. Host files load over the existing connection. Remote images are consent-gated like dashboard widgets.

## Blast radius
- Shared (ScarfCore): new parser, loader, consent purpose, view. No change to streaming path.
- Mac: `RichMessageBubble.swift:386-409` settled branch only (`message.id != 0`).
- iOS: `Scarf iOS/Chat/ChatView.swift:4002` `MessageBubble` settled branch.
- `ImageHostConsentStore.swift:76` gains `.chatImage` (own key prefix + signed payload version, per server not per project).
- `ACPMessages.swift:722,755` stops dropping image/resource blocks (forward compatible).
- No Hermes version gate needed: purely client-side text parsing; works on every host (C1 not triggered — nothing is Hermes-release-gated). ACP block decoding tolerates absence.
- Risk areas: chat scroll performance (gh#140), privacy (beacon), reading arbitrary host files.

## Reuse
- `ImageHostConsentStore` (new purpose), `beaconConsentCard` from `ImageWidgetView.swift:191` (extend to Load Once + Always Allow).
- `WidgetFileRead.read(_:cap:transport:)` (`WidgetHelpers.swift:111`): stat-then-read with cap; move to ScarfCore if needed. Cap at 20 MB per design.
- ImageIO thumbnail decode (`ImageWidgetView.swift:338`).
- `ServerTransport.readFile` (Local / SSH `cat` / Citadel SFTP).

## Phases (each: build → real test → fresh-eyes audit → commit)
1. **Parser (ScarfCore, pure).** `ChatImageExtractor`: from settled text, return image refs with source ranges — `![alt](https…)`, `![alt](data:image/…;base64,…)`, `MEDIA:` tags (Hermes quoting rules from `gateway` `extract_media`, cite source), bare absolute or `~/` paths with image extensions. Skip fenced code and inline code. Non-image MEDIA stays text. Swift Testing suite.
2. **Loader + safety (ScarfCore).** Host file: image extension, regular non-empty non-symlink file, ≤20 MB, stat before read (needs a `stat`/lstat on transport — check what SSH/Citadel offer; reuse WidgetFileRead's approach). Remote: https only, ephemeral URLSession (no cookies), refuse cross-host redirects, size cap. Data URLs decoded with cap. Decode via ImageIO to a bounded thumbnail. Tests incl. `~/.ssh/id_ed25519`, symlink to `/dev/zero`, http URL, redirect.
3. **Consent.** `.chatImage` purpose keyed per server+host; card with host name, Load Once, Always Allow. Chat consent never allows dashboards and vice versa. Host files on the connected server load without a prompt (Alan decided 2026-12-24).
4. **Mac UI.** Images under their source line in the settled bubble; click opens full-size viewer with Share and Save (NSSavePanel; lands on the Mac per C6). Keep Equatable memoization; parse once per settled message.
5. **ScarfGo UI.** Same in `MessageBubble`; tap → full-screen viewer with ShareLink and Save to Photos (needs NSPhotoLibraryAddUsageDescription — check Info.plist).
6. **ACP blocks.** Decode `image`, image `resource_link`, image `resource` in `ACPMessages.swift` into the same image refs. Tests with synthetic blocks.

## Open questions for Alan
- DECIDED 2026-12-24: host files load without a prompt; only remote URLs ask.
- DECIDED 2026-12-24: add Save to Photos on iOS (add-only photo permission, NSPhotoLibraryAddUsageDescription).

## Test plan
- Unit suites per phase; real run on local Hermes and a remote SSH host; ScarfGo on simulator via Citadel; a long chat scroll check for gh#140 regressions.
