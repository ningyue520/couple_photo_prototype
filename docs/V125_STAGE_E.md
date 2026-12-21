# V12.5 Stage E integration acceptance

Scope: b33bf00, alongside the Google E-R1 worktree. Do not change backup engine/controller contracts here.
1. A cold rollback preserves import history and sync state. Only committed replacement can clear library-bound state. Test the host status branches.
2. Reset summaries, retry state and pending import UI on successful replacement. Reject late work. Preserve failed restores. Reload guest-visible history and reject inaccessible albums even for empty reports.
3. Fail closed on unreadable import references. Protect media readers during scheduled and manual maintenance, preserve shared thumbnails. Test journal and lease boundaries.
4. Keep ZIP level stable across both wax formats. Do not reveal or include vault content through decoy or locked export UI. Hide only duplicate voice projections.
5. Run focused regressions, analysis, full Flutter, native checks, Android build and code-only isolated emulator checks. Document remaining device gaps. No version bump, release or push.
