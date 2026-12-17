# Final privacy regression

Sealed capsule attachments must never enter the global widget photo pool, any
per-widget pool, or delivery overrides. Opening the capsule makes eligible
public photos available again. Verify that the existing per-widget binding,
trash, vault and delivery tests continue to pass.

On Android 9 and earlier, request gallery permission without queuing a book
page. After permission returns, revalidate access and cancellation before
saving. If permission disappears again, fail without opening another prompt.
Other gallery exports retain their existing permission flow.
