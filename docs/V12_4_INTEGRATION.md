# V12.4 integration acceptance

Base f3490ac. Preserve the original handoff as historical evidence. No release or migration.

1. H6 must reject a revoked or changed authority at preflight and publication, without breaking solo sharing. H4 moves must use the destination layer, never broadcast a private destination, and revalidate preview identity before moving. Verify with paired stores, actual queue drain and negative tests.
2. H1 invalidates busy state on a scope change and rechecks evidence against current content. No proof of sending means no sent label. H5 intersects active filters, binds card selection and avoids inferred sync times.
3. H4 must offer real reselection, preserve older pending batches and undo, and avoid false completion. Keep retry limited to identified failed sources.
4. Keep legacy assertions while loading both stores, creating shared records and supplying valid, distinct preflight paths. Verify all reviewed suites plus independent failures, analyzer, screenshots and Android debug build. Report unsupported hardware tests separately.
