# V12.2 S-FLIP rendering acceptance

- Keep the existing card geometry, perspective, lighting and face orientation. The back face must be corrected by 180 degrees and switch once when the angle crosses the midpoint.
- Keep both authorized face subtrees mounted across a flip so reading position and text input state survive. Hidden faces must not paint, accept taps, appear in semantics, or run decorative tickers.
- Update only the card transform and changing lighting during each animation frame. Reuse the photo and postcard subtrees and do not read files or wait for the network on each frame.
- On reduced motion, switch faces directly while preserving their state. On wide layouts the front remains visible.
- Verify midpoint switching, orientation, hit testing, semantics, paused tickers, subtree identity and scroll position with widget tests. Run existing viewer regressions and static analysis. Physical-device frame timing and subjective comparison remain pending.
