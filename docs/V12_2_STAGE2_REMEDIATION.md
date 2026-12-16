# V12.2 Stage 2 remediation

Baseline 8a3d974. Keep existing UX, privacy boundaries, compatibility, thresholds and assertions.
- B-01: only changes to actual capture data may send edits. Reproduce concurrent caption and city edits.
- B-02: seed shared photo edits on all entry paths, retain tags across partner changes.
- B-03: reconcile grouped and scalar clocks for events and snapshots in both orders.
- B-04: preserve cross-field AND matches without exposing stale or hidden records.
- Restore access to existing viewer actions and verify motion event teardown.
- Reproduce and test each fix, then analyze, run focused and full regressions and Android gates. Track N-12 and N-33 separately. No distribution until gates pass.
