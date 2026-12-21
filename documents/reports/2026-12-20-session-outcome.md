# Outcome: PR #159, Hermes v1.0.8, Kanban Markdown

Date: 2026-12-20 (Personal account). Local main is `4a033dfc`, 15 commits ahead of origin. Nothing pushed or released.

## Done
- PR #159: security audit found it safe; approved and merged on GitHub. Issue #158 closed.
- Hermes v1.0.8: every item in section A of `hermes-v1.0.8-audit.md`, plus keeping cron `jitter_seconds` when a job is duplicated.
- Found after the audit was written: GPT-Live calls could not start on Hermes v0.23.6 or later, because Hermes moved its voice module. This affects shipped Scarf versions. Fixed.
- Issue #152: card descriptions and comments render as Markdown on Mac and iPhone.
- Eight new Mac texts translated into six languages.

## Checks on the combined code
| Check | Result |
| --- | --- |
| ScarfCore tests | 4,638 passed |
| Mac app tests | 2,213 passed, plus 6 XCTest |
| iPhone app build | succeeded |
| Script tests | 88 run, all passed except 1 skipped |
| Table checks | 8 of 8 lanes at v1.0.8 and v1.0.0 |
| UI tests on live v1.0.8, Full plan | 22 passed, 18 skipped |
| UI tests on live v1.0.8, Live plan | 17 passed, 1 skipped |

The first UI run had two failures. One was the test assuming plugin auto-update starts off (corrected). The other was a chat still showing "Creating session…" at the 60 second limit; it passed alone and in the next full run. The cause was not proven; a slow first Hermes start is likely.

## Not checked
- No real GPT-Live call was made.
- Kanban Markdown was seen on screen on the Mac, not on the iPhone.
- The proxy and dashboard changes were not clicked through in the live VM run.
- The voice import fix had no separate independent audit.

## Next
- Push and release when Alan says so; then reply on #152.
- December 27: close #146, #147 and #150 if nobody has replied.
