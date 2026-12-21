# V12.5 Stage E integration acceptance

Scope: b33bf00, alongside the Google E-R1 worktree. Do not change backup engine/controller contracts here.
1. A cold rollback preserves import history and sync state. Only committed replacement can clear library-bound state. Test the host status branches.
2. Reset summaries, retry state and pending import UI on successful replacement. Reject late work. Preserve failed restores. Reload guest-visible history and reject inaccessible albums even for empty reports.
3. Fail closed on unreadable import references. Protect media readers during scheduled and manual maintenance, preserve shared thumbnails. Test journal and lease boundaries.
4. Keep ZIP level stable across both wax formats. Do not reveal or include vault content through decoy or locked export UI. Hide only duplicate voice projections.
5. Run focused regressions, analysis, full Flutter, native checks, Android build and code-only isolated emulator checks. Document remaining device gaps. No version bump, release or push.

## Restore host integration
Use 3889486 as a provisional integration input. Keep feat/v12.5-codex unchanged until replay safety is proven. Bind six native recovery outcomes to host behavior. Never clear live import files in host callbacks. Deny unsafe pending writes and distinguish committed cleanup from refusal in Flutter. Regression: recreate interrupted legacy enumeration, inject new records before retry, retain them through two restarts. Use synthetic fixtures and check both ordinary restore and migration. Verify code-only reconnect, voice, motion and multi-device targeting separately. No phase F.

## Integration revision 7360b9e
Replace the provisional engine with the corrected legacy capture and explicit keep-all flow. Preserve malformed and unknown transactions. On two Android 12 test instances, exercise committed, rolled back and uncertain cleanup across consecutive process starts. Confirm retained records by hash before and after user confirmation. Verify that locking closes the dialog.
For an uncached remote motion photo, require the original on disk before fetching the companion, share ownership with automatic hydration, and scope staged authorization to the exact photo and video. Check single retry, playback, file equality and restart. Test directed delivery, revocation and checkpoint gaps in the simulated transport suite separately.
