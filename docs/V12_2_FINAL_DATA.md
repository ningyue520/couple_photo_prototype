# Final data reconciliation review

The search index must immediately revoke photos hidden by a filtered checkpoint, including after a same-member device restores from an older snapshot. The bridge must update the in-memory visibility guard before awaiting storage and request native index removal. Existing visible photos and ordinary hide/unhide behavior must remain intact. Regression uses a real merge-engine photo record, the bridge checkpoint callback and a mock native search index.
