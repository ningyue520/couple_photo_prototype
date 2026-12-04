# V6.0 Backend Reliability Fix

## Acceptance

- Successful Android photo import closes its progress dialog and persists the album immediately. Cancelling the progress subscription completes even while native events are still available, with or without any progress events.
- Native recovery counts each selected item exactly once and keeps existing errors and committed photos. Pre-fix journals without a total remain recoverable. Stable import IDs and acknowledgement semantics remain unchanged.
- A missing primary state file and an invalid or unreadable backup surface a read failure. A clean first launch still reads as absent, and a valid backup can recover an absent or damaged primary.
- After deleting photos or albums, interaction updates follow a successful library snapshot and can be retried after process death or write failure. Active references are protected. If a deleted photo ID was retained because another ID shared its file, it is cleaned when the last reference disappears.
- Use existing channel names and backward-compatible state formats. Keep viewer gestures and UI presentation outside this backend change.

## Plan and verification

1. Reproduce and fix the idle progress subscription with a channel-level regression.
2. Persist the original picker total before copying. Recover each missing item and retain legacy recovery behavior.
3. Exercise the storage read matrix and make missing distinct from corrupt or unreadable.
4. Exercise restart and shared-reference deletion boundaries. Persist and replay the smallest necessary cleanup information.
5. Run focused regressions, full Flutter analysis and tests, Kotlin compilation and an Android release build. Verify an in-place upgrade, successful import and restart on the named MuMu instance with synthetic fixtures. Recheck worktree ownership before staging.

The journal and state read changes must avoid treating damaged data as a fresh library. Simulator fault injection may require a separate debuggable build because the release package does not expose private files to ADB.
