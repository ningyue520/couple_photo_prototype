# V12.5 stage 5 performance specification

Baseline 1fe7b52. Test whether retained card keys, repeated album projections,
or image work scale with library size on density changes, scrolling and exit.
No product changes before measurement.

1. Use deterministic synthetic local files, separate shared and unique paths,
   measure warm and first visits repeatedly on the same isolated x64 Android
   debug emulator. Record engine build/raster timings, cache and memory samples.
   Compare structural counts separately from elapsed time.
2. Bound measured pinch costs while preserving painted focus, neighbour motion,
   hit ordering, re-grabs, immediate drag and feedback.
3. Address measured gallery or loading waste without changing decode quality,
   privacy boundaries, cache limits, media ordering or home behaviour.
4. Exercise page and viewer churn, gestures, data and lifecycle changes.
   Distinguish reachable history from cache and allocator retention.
5. Replay identical probes, original reviews, full tests, analyzer and debug build.

Risks include stale identities after edits, in-flight image listeners, stale
geometry and overinterpreting JIT noise. Require the existing subpixel gates,
correct transitions, no new failures and repeatable reductions in targeted
work. Keep production pacing and hardware feedback pending device QA.
Revert each isolated change in reverse order on regression. No schema changes.

## Baseline evidence and decisions

The independent API 28 debug probe (5000 JPEGs, four loops) recorded 68
pinch frames, UI p95 57.64 ms, raster p95 49.10 ms. Four changes rebuilt
200 cards per loop. The 3x widget fixture measured 15112 ID reads entering
the grid, 5000 unused drag keys and 25005059 reads opening the viewer.
The adjacent provider differed in all 18 samples. Gate drag work, share
grid providers, index repeated album lookups locally, and test stale key
retention. Keep original quality and gesture timing. The review package
includes probe.dart, gallery.py, stats.py and the raw S5 records.

## Additional acceptance evidence from the independent review

Five new Google cases failed identically on 1fe7b52 and 7153960. Rebuilding
a caught tile lost 95.89 px. A second release moved the old row 56.04 px,
and returning to it drifted 31.59 px. Preserve the actual settling row owner
separately from the latest contact. Keep caught travel attached by photo ID
until release, replacement, or disposal. Do not keep obsolete album data.
Replay all five original cases and prior trajectory, teardown and pinch gates,
then repeat the device probe. Isolate this fix for comparison with stage 4.

## Verification record

Verified the final product tree at 1f6b943 with Flutter analysis, the standard
Android x64 Debug entry point, 1616 full-suite passes and 91 overlapping
targeted passes including independent review files. The Profile probe used
four identical loops per build on a 60 Hz API 28 x64 emulator. The viewer
response median (including a fixed 50 ms touch) changed from 132 to 92.5 ms.
Viewer ID reads fell from 25005059 to 10060 for 5000 photos. Pinch raster
p95 changed from 81.32 to 63.26 ms, but the longest consecutive misses rose
from 3 to 7. Do not claim a pacing or memory pass from these results.
Hardware, sustained thermal load and native display latency remain unverified.
See the external V12.5 stage 5 evidence and review handoff for reproduction.

## Candidate verification after the joint review

Base the isolated candidate on fcc2224. Keep the stage 5 work bounds and the
viewer thumbnail reuse change. Reconcile a33db31 without duplicating row clocks
or tile listeners. Keep reflow, row compensation and caught tile transforms
composed through host and library updates. Invalidate stale physical rows on
index changes. Require all eight joint review jumps below one logical pixel
and final alignment after release. Verify matched and mismatched viewer media,
the 5000-item filmstrip, historical review files, work counts, lifecycle,
analyzer, full tests and Android x64 Debug. Treat device timing as unverified.

### Candidate checks

The untouched joint suite failed 8/8 at fcc2224 and passed 8/8 at a33db31.
The candidate preserves the stage 5 key sweep and edit-release fallback.
Seven rebuild deltas measured zero. The reverse crossing after moving the
first photo measured 0.060 logical pixels horizontally. The four prior
review files and the eight additional edit, trajectory and teardown tests
passed. The 5000-photo fixture recorded 10064 viewer ID reads in all three
trials and reused the neighbor provider. These are work counts, not timings.

The zoom transition now checks media identity before reusing the original
thumbnail. A same-ID/different-path regression failed before this guard.
Motion Moments passes the digest to both source and viewer thumbnails.
Registered disk provider keys are checked at 3, 5, 6 and 8 columns.

## Isolated 3-to-4 frame study on dc8a137

Link each actual column transition to FrameTiming.frameNumber. Require a
complete frame log and four 3-to-4 crossings per process. Compare the
previous, crossing and next move, the whole pinch, viewer and exit counts.
Use a separate synthetic probe for an idle-only trial on already mounted
images, at most one per frame, interrupted on input. Preserve production
rendering, cache policy, animation and gesture timing. Reject a trial if
the gain is not repeatable, if work moves to adjacent windows, or if idle
raster exceeds 8 ms. Report first visits separately from repeats. Do not
generalize emulator results to hardware.

### Result: reject idle offscreen drawing

The external WithYou-V12.5-Frame34-dc8a137-Evidence package contains the
probe, parser, logs and replay instructions. One x64 API 28 emulator ran the
same Profile binary and 5000 synthetic JPEGs. Each backend ran two baseline
and two paced processes in ABBA order, four visits per process. All 7647
frame records matched the run counts. The ninth move crossed from three
columns to four in all 32 visits. Raster times below are in milliseconds.

| Backend | Mode | Prior | Crossing | Next | Crossings >16.67 | Pinch frames >16.67 |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| ES 3.1 | Base | 9.00 | 25.68 | 20.07 | 7/8 | 44/136 |
| ES 3.1 | Paced | 9.37 | 22.63 | 20.90 | 7/8 | 41/136 |
| ES 2.0 | Base | 6.76 | 58.64 | 41.78 | 8/8 | 41/136 |
| ES 2.0 | Paced | 13.09 | 38.68 | 31.45 | 6/8 | 46/136 |

The trial drew 36 already mounted images individually into 8x8 offscreen
targets. It added 36 idle frames per visit. The mean accumulated async
wait was 215 ms on ES 3.1 and 275 ms on ES 2.0, within an existing idle
window. Maximum idle frame raster was 7.98 and 7.13 ms respectively.
On ES 2.0 the first crossings averaged 12.73 ms with preparation but repeat
visits still averaged 47.33 ms. The preceding frame regressed and total
over-budget pinch frames increased. ES 3.1 missed the crossing budget just
as often. Keep the product unchanged. No hardware acceptance is implied.
