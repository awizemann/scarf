# UI Gate Summary (release 3.9.2)

- Mode: unit tests on this Mac, UI tests in the scarf-ui Tart VM
- Git commit: 4a632ead (clean tree when the gate started)

## UI Gate Summary

- Date: 2026-12-08 08:31:19 UTC
- Git commit: 4a632ead
- Hermes version: not used (--unit-only)
- Fixture build: none (--unit-only)
- DerivedData: /var/folders/1_/gpwt9pm55k915zn8blxdsj200000gn/T//scarf-ui-gate.SFEpRf/DerivedData

| Plan | Result | Tests | Wall time | Result bundle |
| --- | --- | --- | --- | --- |
| Full (scarfTests only) | PASS | XCTest: 6 executed / 0 failed; Test run with 2205 tests in 304 suites passed | 363s | `/var/folders/1_/gpwt9pm55k915zn8blxdsj200000gn/T//scarf-ui-gate.SFEpRf/Full.xcresult` |

Result: PASS

## UI Gate (Tart VM) Summary

- Date: 2026-12-08 09:17:24 UTC
- Git commit: 4a632ead
- VM: scarf-ui
- Scope: UI tests only (-only-testing:scarfUITests)
- Hermes: v0.23.6 (Hermes Agent v0.23.6 (2026.9.24) · stable · local a6d60eda2aa6, installed by its own install.sh into ~/.hermes)

| Plan | Result | Tests (first run) | Wall time |
| --- | --- | --- | --- |
| Full | PASS | 40 executed / 22 passed / 0 failed / 18 skipped | 913s |
| Live | PASS | 18 executed / 17 passed / 0 failed / 1 skipped | 1566s |

Guest disk:

- Full: boot volume 69.8 GB free before, 69.6 GB after; macOS low-disk purges: 0, runner terminations by the purge: 0 (Full.guest-purge.log)
- Live: boot volume 69.6 GB free before, 69.1 GB after; macOS low-disk purges: 0, runner terminations by the purge: 0 (Live.guest-purge.log)

Result: PASS

Overall: PASS
