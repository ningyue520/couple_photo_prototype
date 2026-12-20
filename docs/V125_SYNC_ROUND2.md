# Round 2 – LAN recovery guard

Owner: Codex. Start at bdcc5f4. Leave import code, versioning, signing, physical devices and publication untouched.

- After realtime receive pressure drains, request history from the affected authorized online device. Coalesce concurrent requests and throttle repeated manual pulls. An unsolicited peer, a late session, or a successful send cannot resolve pending work. Do not expose operation lists to unverified senders.
- Capture only processed LAN instances before exporting a persisted snapshot. Release them only after that exact write succeeds in the same session. Never release a later arrival, a failed projection or an uncommitted pull page.
- Reject an invalid filtered checkpoint batch before its first frame. Preserve indivisible entities and fail visibly on an impossible budget.
- Reproduce on the old implementation, test controlled failure, save retries, explicit targeting, and normal traffic. Run analysis, Flutter regression, Android build and MuMu smoke tests. Distinguish frame requests, actual redelivery and complete reconciliation. No durable cross-process or end-to-end receipt claim.

## Results on 2026-12-20

- The new save/ack and automatic request cases failed on bdcc5f4. Both now pass. Request only currently authorized online peers, suppress concurrent requests and wait five seconds before another manual attempt. The recovery hello deliberately carries no local operation IDs or state digest. Successful submission does not clear a gap.
- A filtered snapshot with 402 aliases split between two photo entities sends multiple frames. A single entity with 401 aliases exceeds the collection budget and sends no prefix. This guards the preflight boundary, not a network failure after a valid prefix.
- Analysis clean, 1,475 Flutter tests passed, 91 JVM passed, both manifests and Debug build succeeded. On isolated MuMu 2 (API 32), created WithYouR2 with two synthetic images under the previous Debug build. Reinstalled Debug 3232 in place. UID and first-install time retained, both original hashes matched and two photo cells remained visible. No matching crash entries observed. Same-version Debug replacement does not verify QA upgrades.
- Antigravity 4955aaa passed 40 import tests in isolation, but review found missing-file, journal retention, startup visibility and concurrent cleanup risks. Review the follow-up independently before integration.
- Outstanding: feedback proving coverage by a new checkpoint, durable recovery after process death, handling indivisible oversized records and paired emulator network trials. This phase does not issue a QA APK.

## Import integration acceptance

Review 0b41320 before committing the merge. Preserve both old JSON and potentially newer temporary journals on scan, acknowledgement and orphan cleanup. Do not show a transient active import as abandoned. Keep confirmed library paths with pending acknowledgements reachable without inventing missing photos. Run negative fixtures, the combined suites, and a populated emulator reinstall. Full triage reconstruction, retries across every picker and batch history remain separate work.
