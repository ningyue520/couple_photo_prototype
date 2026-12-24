# V12.5 final integration

Combine QA 5239 (acdd3ef) and the album and viewer candidate (15ce183)
on an isolated local branch. Preserve both histories, user data, version,
timeline behavior and edge spacing. No distribution or physical device work.

1. Resolve documentation overlap. Check media identity and focus continuity,
   including edits during a hold, duplicate IDs and overlapping tiles.
2. Require focused evidence before changing product behavior. Check all
   archived reproducers unmodified, static analysis, the full Flutter suite,
   native import tests, debug build and merged manifests.
3. Replay the 5000-photo profile probe on disposable Android x64 emulators
   with both graphics configurations. Report 3-to-4 timings separately
   from functional acceptance. Device pacing and long runs remain separate.
4. Archive results, limitations and the exact review range outside the tree.

## Follow-up to independent audit 5852648

Reproduce the overlapping row clocks, viewport clamping and conflicting
overlap capture. Verify active edits keep the held photo and old row
continuous and that the next crossing uses actual viewport bounds. Check
viewer placeholders against the target media. Keep the same QA 5239
boundaries and run the original reproducers, full suite and Android gates.

## QA 5240 polish

Check reduced-motion filmstrip snapping and screen-reader actions on the
gallery card and filmstrip. Require a single activation, no unavailable
long-press action, and alignment to the selected frame without animation.
Keep pointer gestures and thumbnail layout unchanged. Run the full suite,
analyzer and the V12 QA gate with split ARM64 code 5240 before archiving.

## 5241 gesture polish

Verify curved swipes on the viewer front before locking horizontal intent for the
contact. Preserve deliberate flip, dismiss, zoom and filmstrip gestures. Give
pinch detents a stronger leading impulse while preserving other cues, cooldowns,
zoom thresholds and system preferences. Reduce album fine movement by 8%,
with a maximum correction of 0.05 stops per gesture. Keep the timeline
mapping unchanged. Protect the snap from a boundary effect for 42 ms.
Check widget and native regressions,
then verify the signed ARM64 QA upgrade from 5240. Motor feel needs device QA.

## Home paging after QA 5241

After a 320 dp category drag on a 390 dp phone, the first vertical drag
at 160 ms must move the destination list. Keep short intentional flicks,
long drags, tab taps and selection locks. Limit the change to horizontal
home paging. Keep touch protection during motion and avoid overshoot.
Run widget regressions before and after, analyze and check feel on hardware.

In a two-page Flutter widget probe at 390 × 844 dp, DPR 3, sample
isScrollingNotifier every 16 ms after a zero-velocity release. A 220 dp
drag settled in 768 ms with the old physics and 176 ms with the new one.
A 320 dp drag went from 688 ms to 160 ms. These are simulated frame times.
The app regression checks list movement during the next contact.
