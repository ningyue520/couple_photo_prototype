# Album grid pinch continuity

Scope: grid tile size at density changes only. Keep the home timeline, editorial layout, single-photo viewer, feedback settings and reduced-motion behavior intact. Share actual grid spacing and available width with the pinch calculation, including the capped tablet layout. Keep the adaptive phone landscape default until the user changes density.

Measure the first rendered grid cell across a threshold at nearly identical finger distances. Require less than one logical pixel of width discontinuity, correct final column count, settling at native tile size and reversible gestures. Check plain and chapter grids and the existing gesture tests. No frame-rate or anchor-position claim follows from a geometry test.

## Step 2: Keep the focal photo

Capture the nearest visible grid tile at second contact. Preserve its fractional point through column changes, including preceding partial chapter rows. Correct scroll before paint within real extents. Temporarily displace only the affected row horizontally and return it to reading order on release. Skip stale data or unsupported layouts. Test the same photo immediately across forward and reverse thresholds (under one logical pixel for a stationary focus), release, cancel, chapter boundaries and ordinary scrolling. Keep header geometry and stored order unchanged. Verify with synthetic Android data separately from hardware and timing.

Flicker checks: disable the 170 ms canvas pulse for album grids only. Keep the pinned toolbar outside the zoom transform. Check the focal Image state, the absence of a full-stage translucent veil, and single-finger scroll after release. Inspect synthetic Android frames separately. This does not certify all thumbnails, full-grid reflow or production frame time.
