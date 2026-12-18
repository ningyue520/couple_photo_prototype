# V12.4 Codex delivery contract

Base aef80b2 (QA 5229). Preserve existing Flutter/Android APIs, LAN authentication, legacy payloads and private storage boundaries. No changes to page ownership. This contract describes acceptance targets. Only tested APIs in the handoff are ready for integration.

| ID | Producer and consumer contract | Verification |
| --- | --- | --- |
| H1 | Queue file progress stays independent from durable peer evidence. Scope evidence to the authenticated peer, space, album, photo, tier and content. A static image needs the original. A requested live pair needs both original and motion. Unsupported or absent evidence never counts. | Duplicate, wrong version, lost confirmation, incomplete live pair, legacy peer. 92 static + 7 complete live + 1 partial = 99/100. |
| H2 | Restore authorized unfinished intents after identity and library load. Never persist titles, paths or bytes. Resume only valid contiguous encrypted prefixes. Do not retry cancelled or revoked items. | Restart, failed read, rebind, changed content, stale callback. |
| H3 | Separate protected originals, reclaimable caches and staging. Unknown bytes stay unknown. Recheck users and references before deletion. | Active reader and concurrent transfer, inaccessible data, actual freed bytes. |
| H4 | Import outcomes must reconcile to the selection. Retry failed items only. Keep batch progress local and recheck visibility before organizing. | 300 selected, 280 imported, 15 skipped, 5 failed. Restart, permission loss and partial success. |
| H5 | Personal and mutual hearts use active visible identities only. Invalidate on withdrawal, hiding and unbinding. | Empty, solo, paired, revoked, hidden and stale data. |
| H6 | Preflight 1–50 authorized distinct local paths through the same JPEG/PNG stream parsers with a discard sink. Return per-item eligibility, no output files. Unknown host, invalid payload or revoked selection blocks protected sharing. Explicit originals only. Preserve both publication checks. | Verify actual JPEG and PNG output, unsupported inputs, no fallback or automatic private text. |

Order: establish baseline, implement each scoped service with regression tests, run combined analysis and tests, then validate the merged UI and signed artifact on hardware. Collect separate evidence for memory, frames, upgrades, restore and real LAN. Do not infer physical acceptance from automated runs.
