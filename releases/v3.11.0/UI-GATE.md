# UI Gate Summary (release 3.11.0)

- Mode: unit tests on this Mac, UI tests in the scarf-ui Tart VM
- Git commit: d080f2bb (clean tree when the gate started)

## UI Gate Summary

- Date: 2026-12-27 22:17:42 UTC
- Git commit: d080f2bb
- Hermes version: not used (--unit-only)
- Fixture build: none (--unit-only)
- DerivedData: /var/folders/1_/gpwt9pm55k915zn8blxdsj200000gn/T//scarf-ui-gate.FH88FK/DerivedData

| Plan | Result | Tests | Wall time | Result bundle |
| --- | --- | --- | --- | --- |
| Full (scarfTests only) | PASS | XCTest: 6 executed / 0 failed; Test run with 2213 tests in 305 suites passed | 788s | `/var/folders/1_/gpwt9pm55k915zn8blxdsj200000gn/T//scarf-ui-gate.FH88FK/Full.xcresult` |

Result: PASS

## UI Gate (Tart VM) Summary

- Date: 2026-12-27 23:19:45 UTC
- Git commit: d080f2bb
- VM: scarf-ui
- Scope: UI tests only (-only-testing:scarfUITests)
- Hermes: v1.1.0 (Hermes Agent v1.1.0 (2026.9.24) · stable · local 064c0c9df2d1, installed by its own install.sh into ~/.hermes)

| Plan | Result | Tests (first run) | Wall time |
| --- | --- | --- | --- |
| Full | PASS | 40 executed / 22 passed / 0 failed / 18 skipped | 1065s |
| Live | PASS | 18 executed / 17 passed / 0 failed / 1 skipped | 2026s |

Guest disk:

- Full: boot volume 69.3 GB free before, 69.1 GB after; macOS low-disk purges: 0, runner terminations by the purge: 0 (Full.guest-purge.log)
- Live: boot volume 69.1 GB free before, 68.4 GB after; macOS low-disk purges: 0, runner terminations by the purge: 0 (Live.guest-purge.log)

Result: PASS

Overall: PASS
