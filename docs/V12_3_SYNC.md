# V12.3 LAN compatibility and foreground scheduling

Existing protocol and authenticated envelopes remain unchanged. Exercise current endpoints against legacy geometry-free chunk frames and old payloads with absent optional fields. Verify retries preserve peer, transfer and content identity, and reject corrupted frames. Do not represent simulated legacy frames as real 12.1/12.2 device tests.

Inspect the hot transfer loop and avoid long synchronous runs on the UI isolate using bounded cooperative yields only where evidence warrants it. Preserve ordering, resume boundaries, integrity checks and cancellation. Validate with deterministic tests of the actual scheduling path and ensure unrelated frame handling can proceed. Two-device throughput and frame pacing remain physical-device acceptance items.

## Verification (2026-12-18)

- The focused pacing test reproduced four consecutive parts during a busy interaction before the change. It now observes a pause after each busy chunk and the original four-part cadence after release.
- Focused Flutter tests passed: pacing, 24 MiB legacy/resume for original and motion, control-frame encryption and tampering, and date/city legacy payload compatibility (15 tests).
- The busy-state test also checks one delay after successful single-frame uploads. Idle and zero-byte hits skip the extra delay. Whole-payload hashing is still synchronous. No hard frame-rate or throughput claim is made.
- Legacy simulations are not binaries running 12.1 or 12.2. Physical mixed-version, interruption, foreground smoothness, temperature and throughput checks are pending.
