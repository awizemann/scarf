# UI Gate Summary (release 3.10.1)

- Mode: unit tests on this Mac, UI tests in the scarf-ui Tart VM
- Git commit: 2ebe21e5 (clean tree when the gate started)

## UI Gate Summary

- Date: 2026-12-21 22:30:57 UTC
- Git commit: 2ebe21e5
- Hermes version: not used (--unit-only)
- Fixture build: none (--unit-only)
- DerivedData: /var/folders/1_/gpwt9pm55k915zn8blxdsj200000gn/T//scarf-ui-gate.wEubbA/DerivedData

| Plan | Result | Tests | Wall time | Result bundle |
| --- | --- | --- | --- | --- |
| Full (scarfTests only) | PASS | XCTest: 6 executed / 0 failed; Test run with 2213 tests in 305 suites passed | 405s | `/var/folders/1_/gpwt9pm55k915zn8blxdsj200000gn/T//scarf-ui-gate.wEubbA/Full.xcresult` |

Result: PASS

## UI Gate (Tart VM) Summary

- Date: 2026-12-21 23:20:54 UTC
- Git commit: 2ebe21e5
- VM: scarf-ui
- Scope: UI tests only (-only-testing:scarfUITests)
- Hermes: v1.0.8 (Hermes Agent v1.0.8 (2026.9.24) · stable · local a6a705983d77, installed by its own install.sh into ~/.hermes)

| Plan | Result | Tests (first run) | Wall time |
| --- | --- | --- | --- |
| Full | PASS | 40 executed / 22 passed / 0 failed / 18 skipped | 878s |
| Live | PASS | 18 executed / 17 passed / 0 failed / 1 skipped | 1771s |

Guest disk:

- Full: boot volume 69.3 GB free before, 69.1 GB after; macOS low-disk purges: 0, runner terminations by the purge: 0 (Full.guest-purge.log)
- Live: boot volume 69.1 GB free before, 68.5 GB after; macOS low-disk purges: 0, runner terminations by the purge: 0 (Live.guest-purge.log)

Result: PASS

Overall: PASS
