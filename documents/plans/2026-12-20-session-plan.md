# Session plan, 2026-12-20

**Goal:** main has PR #159, Hermes v1.0.8 support and Kanban Markdown (#152), each tested and audited. Ready for a release decision; no release is cut and local commits are not pushed without Alan's word.

| Slice | Task | Touches | Main risk | Done when |
| --- | --- | --- | --- | --- |
| 1. PR #159 | gh#158 | YAML parser, provider search | Every config reader sees new values for one-line sections | Security audit clean, merged on GitHub |
| 2. Retest requests | gh#146, #147, #150 | GitHub only | none | Posted 2026-12-20; close on 2026-12-27 if silent |
| 3. Hermes v1.0.8 | t-abc4433f | Capabilities, chat wire, config readers, table checker | Older hosts must render exactly as before (charter C1); release notes are not evidence (C2) | Report, gated changes, UI gate on a live v1.0.8 host |
| 4. Kanban Markdown | gh#152 | Mac inspector and ScarfGo detail sheet | Worker-written links must stay restricted to http, https, mailto | Rendered on both apps, unsafe links dropped |

**Order:** 1, then 3, then 4 in review order. Slice 4 shares no files with 3, so it is built alongside in its own worktree.

**Per slice:** build, real test, fresh-eyes audit limited to the slice, one clean commit with only its own files. Memophant-managed folders are left for Alan to commit.

**Clean-up:** scratch worktrees, extracted Hermes sources, temporary branches once merged.
