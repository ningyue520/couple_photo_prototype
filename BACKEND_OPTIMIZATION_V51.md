# V5.1 backend optimization

Base: `c768bf6` on `feat/v5-backend-reliability`. Preserve existing album, interaction, and rendering APIs. Keep the image cache capacity and Android refresh and sensor configuration.

## Changes and acceptance

1. Invalidate query snapshots when background palette hydration replaces an album. Keep a single listener notification after the batch. A test must observe the same album across ID, category, and photo-entry queries while a later palette is still pending.
2. Cap decoded portrait height relative to each existing width tier and keep aspect ratio and provider reuse. Keep photo warmup cancelable across frame scheduling and avoid idle tasks that can be indefinitely deferred by active animation. Test with a tall image and a pending or cancelled warmup.
3. Flush pending library and interaction snapshots when the app becomes hidden or paused. Keep failed writes safe and retryable. Test that an immediate background transition submits pending state before the debounce expires.

Run targeted tests, the full Flutter suite, static analysis, and an Android release build. Report Android playback and refresh observations separately from test results.
