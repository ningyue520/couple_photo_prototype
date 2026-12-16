# Stage 3 S-FLIP interaction contract

Keep the existing photo viewer and wide spread. No new controls. Preserve zoom, horizontal paging, pull-to-dismiss, input, recording and back scroll priority.

- Drive the angle from pointer samples. Keep the 38% travel reference and 42/58% distance gates. Dampen the last 8% on approach only. Regrab from live progress and allow either direction.
- Use recent motion (60 ms), stop using it at 80 ms idle. Honor deliberate reversals. Use a bounded critically damped simulation and honor reduced motion. Cancellation stays silent and preserves input.
- Keep the LAN wire format. While locally dragging buffer one valid cue, expire it using the remaining lifetime and recheck session and photo before use. Local commits supersede buffered cues.
- Verify gesture math, spring endpoints, cancellation, visible face, co-view and existing viewer regressions. Hardware frame pacing and the 8/10 preference gate require real devices. Treat tuning as a candidate until then.

## Candidate verification

- 1,279 Flutter tests passed before the final perspective adjustment. After that adjustment 80 focused tests passed and static analysis reported no issues.
- The paired fixture reproduced a projected corner at x = -97.79 on a 390 x 844 viewport. The screen-relative perspective keeps all four projected x coordinates within the viewport in that scenario. Inspected the rendered back and partial turn with a Chinese test font.
- The paired viewer test checks remote cue deferral, no cancellation broadcast, a fixed matrix through a 300 ms hold, regrabbing the return spring, and sensor teardown. Physics tests sample both endpoints and both velocity directions at 120 Hz. These tests do not measure device frame pacing or subjective feel.
