# Album grid pinch continuity

Scope: grid tile size at density changes only. Keep the home timeline, editorial layout, single-photo viewer, feedback settings and reduced-motion behavior intact. Share actual grid spacing and available width with the pinch calculation, including the capped tablet layout. Keep the adaptive phone landscape default until the user changes density.

Measure the first rendered grid cell across a threshold at nearly identical finger distances. Require less than one logical pixel of width discontinuity, correct final column count, settling at native tile size and reversible gestures. Check plain and chapter grids and the existing gesture tests. No frame-rate or anchor-position claim follows from a geometry test.
