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
