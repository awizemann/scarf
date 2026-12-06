# Hermes v0.23.6 parity — plan

Date: 2026-12-05. Branch: `feat/hermes-v0236-parity` (from `main` at `f585066d`). Source of findings: `documents/reports/hermes-v0.23.6-audit.md`.

## Session goal

Scarf behaves correctly on Hermes v0.23.5 and v0.23.6 hosts for the seven audited items, and renders exactly as today on every older host. Done means: all seven slices committed on the branch, ScarfCore tests and the app build green, each slice audited by a fresh reader, memory and tasks updated, nothing pushed.

Not in this session: the real-host items (cron inbox unread dot, named-profile restart timing, external plugin repos), the optional additions, the pre-existing issues listed in the audit. They stay as follow-up tasks.

## Design positions

1. **Prefer reading Hermes's output over adding a version flag.** Three of the seven items (Tools tab, platform save reply, restore copy) can be decided from the text Hermes prints. Older hosts never print that text, so they stay identical with no flag to maintain. Flags are added only where Scarf must decide before running anything.
2. **Only three new flags**, all at v0.23.6: platforms left core, memory providers left core, slash names retired. Plus the two version predicates `isV0235OrLater` / `isV0236OrLater`.
3. **Timeouts are raised for every host, ungated.** A longer limit changes nothing a user sees on a host that answers quickly.
4. **A left-core move is modelled as "v0.23.6 or later"** because v0.23.6 is the newest tag. The audit skill's rule is that a removal stays a window until a later tag confirms it; the next audit must re-check these three.
5. **Reuse the existing pieces**: `PluginRequiredNote`, `KnownPlatforms.yuanbaoSetupCopy` shape, `memoryProviderPlugin`, `HermesConfigSet.judge`, `HermesToolsList`, `acpUnhandledSlashNotice`. No new view types.

## Slices

Swift slices run one at a time in the single working tree (two builders compiling the same package at once break each other). The Python slice runs alongside. Each slice: build → its own tests → fresh-eyes audit of that commit → fix → commit.

| # | Slice | Files (blast radius) | Depends on |
|---|---|---|---|
| S1 | Version predicates and three flags, with tests | `SC/Services/HermesCapabilities.swift`, new `HermesCapabilitiesV0236Tests.swift`, `CapabilityFixtures.swift` | — |
| S2 | Check script reads multi-file provider plugins; target tag → v0.23.6 | `scripts/check-hermes-tables.py`, `scripts/tests/test_check_hermes_tables.py`, `scripts/tests/test_readme_hermes_target.py` if it pins the tag | — (parallel with S1) |
| S3 | Plugin-required notes: five platforms, two memory providers | `SC/Models/HermesTool.swift`, `App/Features/Platforms/Views/PlatformsView.swift`, `FeishuSetupView.swift`, `SettingsViewModel.swift` (`memoryProviderPlugin`), `scarfTests/PluginsLeftCoreS6Tests.swift` | S1 |
| S4 | Tools tab says why a platform has no toolsets | `SC` tools-list parser (`HermesToolsList`), `ToolsViewModel.swift`, `BotAgentViewModel.swift`, the Tools view that shows the list | S1, S3 (plugin id lookup) |
| S5 | Platform save: per-key limit 15 → 30 s, show the gateway's reply, correct the "restart gateway" message when the gateway already applied it | `PlatformSetupHelpers.swift`, `SC/Services/HermesCLIOutcome.swift` (`HermesConfigSet`), `GatewayBehaviorViewModel.swift`, `WhatsAppSetupViewModel.swift`, `PlatformSetupR07Tests` / `HermesConfigSetP39Tests` | — |
| S6 | Retired slash names: trace what Hermes does with them on chat, fix `/subgoal` notice, update the Skills help text | `SC/ViewModels/RichChatViewModel.swift`, `App/Features/Skills/Views/SkillsView.swift`, slash tests | S1 |
| S7 | Profile create limit 60 → 150 s | `App/Features/Profiles/ViewModels/ProfilesViewModel.swift` | — |

`SC/` = `scarf/Packages/ScarfCore/Sources/ScarfCore/`, `App/` = `scarf/scarf/`.

## Blast radius

- **`HermesCapabilities.swift`** is read by nearly every screen. S1 only adds; no existing flag changes. Test: older-host fixtures must report all three new flags off.
- **`HermesCLIOutcome.swift`** judges every `hermes config set` in Settings and all fifteen platform forms. S5 must not change the success/failure verdict, only extract an extra line. Existing P39 tests guard the verdict.
- **`PlatformSetupHelpers.swift`** is the single save path for all platform forms, so the message change reaches every form at once. That is the intent; the old message must remain when Hermes prints no gateway line.
- **`HermesTool.swift` roster** feeds both the Platforms list and the Tools tab platform menu. S3 must not remove or reorder rows; it only adds copy.
- **`SettingsViewModel.memoryProviderPlugin`** drives the Memory tab note. An existing test asserts nil for retaindb/byterover and must be rewritten to assert nil below v0.23.6 and the plugin id from v0.23.6.
- **`RichChatViewModel` slash notice** is consumed by Mac chat, the session info bar and the iOS chat view. A wrong notice misstates what was sent to the model, so S6 changes it only as far as the source trace supports.
- **Localization**: new user-facing strings land in `Localizable.xcstrings` on build. Only English is added; other languages fall back to English until translated.
- **iOS (ScarfGo)**: shares ScarfCore. Only S1 and S6 can reach it. It must still build.

## Potential issues

1. **No v0.23.6 host is installed here** (local Hermes is v0.21.5). Tests use Hermes's exact output strings copied from the tagged source. I will try running the v0.23.6 source read-only against an empty scratch home to capture real output for `tools list --platform feishu`; if its dependencies do not match the installed environment, the fixtures stay source-derived and a live pass remains an open task.
2. **S6 has an unknown.** Source shows ACP forwards a retired name as prompt text, but the gateway also knows retired names (`hermes_cli/commands.py:539,569`). If the gateway answers with its own rename notice, Scarf must not add one. The slice starts with that trace and builds only what it proves.
3. **S5 limit is a judgement.** Hermes's client waits up to 15 s plus start-up. 30 s covers it; a fifteen-key form on a wedged gateway could then take minutes. Accepting that: the alternative is reporting failure for values that were saved.
4. **Shared files between slices**: S3 and S4 both read `HermesTool.swift`; S4 and S5 both touch `HermesCLIOutcome.swift`. Running Swift slices one at a time removes the conflict.
5. **Managed tiers stay uncommitted** (`documents/`, `.memory/`, `TASKS.md`, `tasks/`). Each commit names its files explicitly.
6. **Audit drift.** Auditors get the task statement and the commit, and answer two questions only: is the task done, and is the change sound. New edge cases outside the task are listed separately, not fixed.

## Testing per slice

- ScarfCore: `swift test --package-path scarf/Packages/ScarfCore --filter <suite>` for the slice, full suite at the end.
- App: `xcodebuild -project scarf/scarf.xcodeproj -scheme scarf -configuration Debug build`; the touched `scarfTests` suites via `xcodebuild test -only-testing`.
- Script: `python3 -m unittest discover -s scripts/tests -t .`, then `scripts/check-hermes-tables.py --tag v0.23.6` must exit 0 with all lanes run, and `--tag v0.23.4` must still pass.
- End: launch the dev copy with `./scripts/build-detached.sh` and check the Platforms, Tools and Memory screens against the local v0.21.5 host for no visible change.

## Cleanup at the end

- Remove the audit worktree `~/.hermes/hermes-agent-v0.23.6-audit` (created this session). Leave `-v0.22.5-audit` and every Scarf worktree and branch that existed before this session.
- Remove scratch files under the session scratchpad.
- Keep the fetched Hermes tags `v0.23.5` / `v0.23.6` (the check script reads them).
