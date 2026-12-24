# Album grid pinch continuity

Scope: grid tile size at density changes only. Keep the home timeline, editorial layout, single-photo viewer, feedback settings and reduced-motion behavior intact. Share actual grid spacing and available width with the pinch calculation, including the capped tablet layout. Keep the adaptive phone landscape default until the user changes density.

Measure the first rendered grid cell across a threshold at nearly identical finger distances. Require less than one logical pixel of width discontinuity, correct final column count, settling at native tile size and reversible gestures. Check plain and chapter grids and the existing gesture tests. No frame-rate or anchor-position claim follows from a geometry test.

## Step 2: Keep the focal photo

Capture the nearest visible grid tile at second contact. Preserve its fractional point through column changes, including preceding partial chapter rows. Correct scroll before paint within real extents. Temporarily displace only the affected row horizontally and return it to reading order on release. Skip stale data or unsupported layouts. Test the same photo immediately across forward and reverse thresholds (under one logical pixel for a stationary focus), release, cancel, chapter boundaries and ordinary scrolling. Keep header geometry and stored order unchanged. Verify with synthetic Android data separately from hardware and timing.

Flicker checks: disable the 170 ms canvas pulse for album grids only. Keep the pinned toolbar outside the zoom transform. Check the focal Image state, the absence of a full-stage translucent veil, and single-finger scroll after release. Inspect synthetic Android frames separately. This does not certify all thumbnails, full-grid reflow or production frame time.

## Step 3: Reflow neighbouring photos

Preserve the last painted position by photo ID at each density switch, including a reversal before the previous animation finishes. Ease retained neighbours into their new slots without a full-page fade or wraparound jumps on release. Keep the focal point stationary and match the selected dial label to the committed density. Honour reduced motion, invalidate stale coordinates, and avoid per-frame scans of the library. Check first-frame displacement (<1 logical pixel at a slow threshold) for retained neighbours, final native geometry and immediate scrolling. Inspect a separate Android synthetic gallery for blank frames. Incoming uncached images and physical frame pacing require separate evidence.
Also verify a second pinch during release. Draw the focal tile last within its grid so a returning edge tile cannot cover it. Measure intermediate motion separately from the threshold discontinuity budget.

## Step 4: Native-grade gesture feel, release settle, row fill and edge polish

1. **Direct tracking & pan continuity (P0-1)**: Keep the default `DetentPinchMath.computeContinuousIndex` (`directTracking: false`) identical to `14f0e53` so the home timeline detent mapping (`100 -> 55 => z≈2.935, idx=3`) is completely unchanged. Enable `directTracking: true` only for album grids (`gridLayout != null`), removing the `0.32..1.0` start deadzone and reversal pit. Anchor the album zoom pivot at gesture start (`[-1, 1]`), pair it with soft-clamped (`tanh`) focal translation, and invert the soft-clamp via `atanh` (`_invSoftClamp`) on 3-to-2 finger re-anchor and mid-settle re-grab so zero-delta continuation never bounces backward.
2. **Velocity-aware release & strictly monotonic settle (P0-2)**: Track pinch velocity over a bounded 95 ms sliding window with pause decay (`>= 85 ms` stationary decays to zero) and hesitation damping. Resolve release targets from continuous index, velocity, direction, committed detent, and distance with gentle committed-detent stability for slow gestures. Settle album grids with Flutter's native critically/over-damped `SpringDescription.withDampingRatio`, bounding release velocity by `0.9 * r1 * remainingDistance` (analytical no-overshoot condition) so fast flicks close to a detent never overshoot and bounce back; keep `focalAlignment` anchored during settle.
3. **Focal-tracking safe-envelope relaxation (P0-3)**: Remove within-row tile wraparound (`slots`) that inverted photo reading order in 2-column grids. Keep 100% horizontal focal compensation at the column-switch threshold (`< 1 px` focal and neighbour continuity) and smoothly relax the horizontal residual toward `0` via smoothstep only within the **focal-tracking safe envelope** (keeping the original pinch midpoint at least 18% inside the focal photo's rendered bounds). Trade-off: same-side columns fill with `0 px` gap while held; center columns reduce the held gap by ~61% (`92 px -> ~36 px`) in strict original order with the midpoint still on the focal photo; extreme opposite-edge switches (e.g., 3-col col 2 `p50` -> 2-col col 0) intentionally retain the minimum geometric offset (`~158 px` vs `214.7 px`) during hold so `p50` never escapes onto a neighbour photo, then settle smoothly to full reading order on release.
4. **Continuous gestures, interruption & boundary/haptic/dial polish (P0-4, P1-1..P1-3)**: Guard `_rowSettle` completion with a monotonic token and re-anchor settling focal rows in place (`reanchorInPlace`) without resetting `_rowSettle.value` so re-grabbing at any mid-settle delay (`30/50/105/150 ms`) produces `0 px` jump and preserves focus across subsequent column switches; keep scroll locked until all fingers lift. Apply restrained, viewport-consistent boundary damping (`1.055x` max zoom-in, `0.955x` max zoom-out) on album grids. Disable `preDetentTension` on album grids so haptics/sound fire only on genuine column switches with oscillation cooldown, distinct from `boundaryThud`. Add smooth curves to the optical dial fade, defer fade until settle completes, and place it safely at the bottom when pinching the top row so it never occludes the focal photo. Hardware feel, haptics and real-device frame pacing remain separate physical acceptance items.
5. **Distant takeover, off-center re-anchoring & in-flight tile freezing (Step 4 R2)**:
   - **Full visual transform preservation on distant takeover**: When a new pinch interrupts an active settle at a distant screen position, invert the pre-takeover transform (`contentPx = (localCenter - oldFocalPx * (1 - s0) - prev.focalTranslation) / s0`) to solve the exact unclipped anchor offset (`_pinchAnchorOffset = localCenter - contentPx`) and anchor the new zoom pivot at `contentPx`. Keep `_pinchAnchorOffset` unclipped while applying `_softClamp` / `_invSoftClamp` strictly to the new gesture's active drag component (`_pinchBaseTranslation`). Invert rubber-band compression via `DetentPinchMath.invRubberBand` when taking over during boundary rebound so the first micro-move never double-compresses; when releasing near a detent (`|z - target| < 0.04`) with significant residual translation (`>= 0.5 px`), settle translation smoothly through a normalized critically damped spring instead of snapping in one frame.
   - **Off-center & same-row sibling in-place re-anchoring**: Recompute the focal tile's normalized `fraction` and layout width from the second contact's painted coordinates (`box.globalToLocal`) on every valid pinch start—even when re-grabbing the same photo ID or a same-row sibling (`sameRowAs` evaluated against `activeColumns`)—so subsequent reverse column switches stay `< 1 px` in both X and Y across centers, edges, corners, siblings, and other rows.
   - **In-flight neighbour freezing & safe unmount**: When a new pinch grabs a tile with an active `_RenderTileTravel` reflow animation, freeze its painted fractional offset in place (`freezeAtCurrentPixelOffset`), carry `frozenTravelX` into horizontal shift handover and `initialTravelY` into scroll compensation (`pinchTarget = scroll + y(next) - y(initial) - initialTravelY`) across column switches, or release it smoothly with `_rowSettle` if released without switching. Guard `_RenderTileTravel` mutations with `attached` and guard `SpringPressable._onTapCancel`/`_releaseSpring` with a `_deactivated` lifecycle flag so high-frequency pinch teardown never triggers deactivated-ancestor or disposed-render-object assertions.


## Step 4 follow-up: Preserve outgoing motion

Reproduce the five Codex review failures on 543dfc1. Decouple a released tile's travel from the focal row clock. Releasing a different row must not replay an old horizontal shift. Grabbing a sibling must let the outgoing tile finish from its current painted position. Preserve existing pan, scale, feedback, and column thresholds. Check cancellation, repeated handoffs, final geometry, and ticker cleanup. Require less than one logical pixel of instantaneous movement at a stationary release or contact. Run the original three review files, project gesture/layout regressions, analyzer, and a synthetic Android probe.

## Integration regressions

A preceding removal can change the slot of a card while both fingers are
stationary. Recompute the held ID's local slot using the same chapter counts
as capture. Carry the current horizontal shift and correct the scroll position
before paint. Discard stale released rows. Skip this correction when the ID
vanishes, motion is reduced or the number of preceding headers changes.

The last painted focal card can extend beyond its sliver cell. Hit test that
card in painted coordinates first, retaining the normal grid fallback. Cover
the overlap on release and the next two frames, plus same-row and row-wrap
removals with a one-logical-pixel tolerance.

## Independent audit follow-up (5852648)

When an edit moves a held photo during another row's return, capture the
painted tile origins before transferring the row clock. Releasing the new
row must neither restart the previous return nor discard the new shift.
For an overlapping grab, prefer the card keyed for last paint. A frozen
tile still wins over ordinary slots when there is no painted focal match.

A content edit can change the scroll limits. Reconcile the edit target
against the new layout in applyContentDimensions. Carry the unreachable
part of the scroll as a change to the vertical pivot. The fingers may then
be outside the card. Clamping that fraction to the card would introduce a
second jump on the next detent. This does not add space beyond the album.
