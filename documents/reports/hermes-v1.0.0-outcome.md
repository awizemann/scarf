# Hermes v1.0.0 parity: what was done

Date: 2026-12-10. Companion to `reports/hermes-v1.0.0-audit.md`. Branch `feat/hermes-v100-parity`, cut from `main` at `3a18aa4d` (Scarf v3.9.2). Nothing pushed.

## Commits

| Slice | Commit | What |
| --- | --- | --- |
| S0 | `4aa6689e` | Version floor for 1.0.0 and four flags: `hasMCPCatalogRemoved`, `hasDelegationUnlimitedDefault`, `hasGoogleLeftCore`; `hasMCPCatalog` now ends at 1.0.0. |
| S2 | `02b5cf02` | Sub-agent step limit shows Unlimited on 1.0.0 hosts (audit A2). |
| S1 | `bbb4190d` | Catalog presets are written directly on 1.0.0 hosts; preset list keeps only entries with a URL and no install prompts; `mcp add` never carries `--connect-timeout` there (audit A1, first item of B). |
| S3 | `880c37b8` | One left-core plugin table (Copilot + Google); `check-hermes-tables.py` passes 8/8 at v1.0.0 and v0.23.6; `HERMES_TARGET_TAG = "v1.0.0"` (audit A3). |
| — | `b69771a2` | Fixed a flaky restore test that failed about half of all full runs (unrelated to 1.0.0). |
| S4 | `500e2679` | Test using the `plugins:` block as a real 1.0.0 install writes it. |
| S5 | see git log | Picker reads "MCP Presets" / "Browse Presets…" on 1.0.0 hosts. |

## Verified on a real Hermes v1.0.0 host (scarf-ui VM, 2026-12-09)

- UI gate: Smoke 1/1; Full 22 passed, 18 skipped, 0 failed; Live 17 passed, 1 skipped, 0 failed.
- `hermes mcp --help`: add, remove, list, get, test, configure, login, logout, enable, disable. No catalog, install or picker. `mcp add --help` has no `--connect-timeout`. `mcp install figma` prints "'install' is not a `hermes mcp` command."
- `hermes config set -- delegation.max_iterations 0` stores the integer 0.
- A fresh install has `plugins/google` present and `google` under `plugins.enabled` (with hermes-mobile-app-connector, qqbot, weixin).
- Left-core rows at v1.0.0 are the v0.23.6 rows plus `google`; none of the platforms or memory providers that left at v0.23.6 came back.

## Corrections to the audit

- A3 listed six Google ids in the failing checker lanes; the plugin owns eight (adds `google-ai-ultra`, `google-account`). Scarf's routable table does not carry those two.
- A3's citation `hermes_cli/provider_use.py` is `hermes_cli/left_core_migration/provider_use.py`.
- A4 (permission card closed on cancel): approve flows pass live on 1.0.0; the cancel path itself was not triggered.
- F: live confirmation is now done (above).

## Not done

- The Unlimited stepper and the shortened preset list were not clicked on a 1.0.0 host; logic is unit-tested. Click both once before release.
- Audit sections B (rest) and C are filed as tasks.
- `scripts/tests/test_readme_hermes_target.py` is red until release prep updates the README target line.
