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

## QA 5243 home swipe continuity

Measure the first ten 16 ms steps after a 320 dp drag on a 390 dp page.
Limit each step to 17% of the remaining travel at release, with no reversal.
Keep the 160 ms vertical handoff and the 180 ms timeline flick test. Keep
page selection, pinch and selection locks, edge bounce and tap navigation.
Remove per-frame album page scaling so the page tracks the finger directly.
Test both directions, short drags, fast releases and bounds, then run the
suite and signed QA checks. Simulated motion cannot prove GPU frame rates.

The previous category snap consumed 23.26% of remaining travel in the
first 16 ms. The updated app probe with 16 consecutive 20 dp drag steps
and a stationary release at DPR 3 measured 2.86%, 7.74%, 11.39%, 13.80%,
14.98%, 14.91%, 13.61%, 11.08%, 7.30% and 2.32% of release travel.
The physics tests also sample at 8 ms intervals and check both outer edges.

## QA 5244 home swipe follow-up

Start from f382c4f. Compare home and timeline first-drag rebuild counts with
the same 10/100/1000/5000-photo probe. Warm only immediate neighbors while
idle, preserve scroll ownership and tap-back after a swipe. Check reverse
swipes, selection, data changes and page eviction. Keep QA 5243 physics.
Run analyzer, Flutter regressions and Android QA verification.

### Widget measurements

Google's unmodified home swipe rebuild audit counted all calls to
debugOnRebuildDirtyWidget in each sampled interval, including first builds.
The fixtures contained 10, 100, 1000 and 5000 photos. The table uses 5000.
The probe waits 450 ms on the album tab and 400 ms on the timeline before
the first drag. A cold swipe before the 200 ms idle window can still build
the neighbor on demand. Counts exclude the idle warmup itself.

| Sample | 5243 f16bb1c | Google f382c4f | 5244 |
| --- | ---: | ---: | ---: |
| Album first three moves | 246 | 242 | 167 |
| Album release and settle | 829 | 80 | 80 |
| Album return to All | 1186 | 519 | 192 |
| Timeline first three moves | 3104 | 877 | 0 |
| Timeline midpoint | 11858 | 296 | 240 |
| Timeline reverse and forward | 23704 | 228 | 228 |
| Timeline release and settle | 440 | 2070 | 301 |

The day-list probe found 18 onstage cards in both builds.
Total card builds while opening the timeline fell from 414 to 84.
These are widget counts, not frame durations. The x64 debug emulator
exercised a four-photo album, category return by tap, filter reversal,
three-photo drag selection and cold reopen. ARM64 hardware frame pacing
and upgrade remain device checks.

## QA 5245 album category motion

Restore subtle depth and a longer glide for album categories only. Retain the
quick handoff on nearly complete drags, the existing timeline physics, reduced
motion and QA 5244 neighbor retention. Avoid an arrival buzz. Reset the
outgoing list and preview only after a successful change. Verify intermediate
frames, cancellation, reversal, tap navigation and return to the first card.

QA 5245 keeps the existing velocity-aware interpolation. With half a page
remaining, the nominal glide is about 309 ms instead of 165 ms. Remaining
distances up to 24% of a page keep a 160 ms finish. The page transform
tops out at 12 logical pixels of parallax and 3.2% scale reduction. Gesture
settles are silent. Direct category taps use light feedback.

The x64 debug emulator showed the preview at 2/4 after a canceled swipe and
1/4 after switching away and back. The All category returned to the top.
Measured frame pacing and perceived touch response on ARM64 remain unverified.
