# V12.5 Stage C integration contract
Baseline 40633db. See V125_IMPORT_BASELINE §4 and external WithYou-V12.5-Handoff-40633db §3.
I1: persist one batch across chunks before invoking Android. Five disjoint counts, test 3x100 and 300, restart and failure.
I2: exact original stills only, private album-scoped candidates. Never clean shared originals or thumbnails. Retry original indices or link a new selection.
I3: save library and triage before report, report before native ack. Preserve unknown outcomes on failure and restore from journals.
F2/G1: hide reports on lock, exclude from transfer, clear on restore. Run focused Flutter, native, build and isolated emulator checks before handoff.

## Stage C implementation
- Import reports are local only. Native method importUrisDetailed accepts operationId, batchId, sourceIndices, chunkIndex, attemptId and album-scoped exactSkipCandidates. Preserve the batch identity on both immediate and recovered responses. Do not apply results to another selection.
- A journal can report zero successful photos. Keep a pending acknowledgement until album membership, triage and report persistence have been checked. Interrupted items stay unverified. Legacy journals remain independent.
- Exact skips require a committed still in the selected album and a verified private original. Within one native chunk, two new files are both retained unless an already committed equivalent exists. This avoids circular skip evidence. No similarity inference.
- Reports map original indices to a single state. Re-selection links a child batch. Source URI grants stay in a bounded in-process retry map. Recovery never persists the grants. Hidden or missing references suppress report display. Clearing settled visible reports does not clear triage or originals.
- Group triage by the selected report's imported IDs across immutable native chunks. Exclude matched references of skipped photos. Apply marks and undo in one triage snapshot.
- Focused validation on MuMu 2 covered production picker, duplicate-only and mixed runs, pending journal recovery, and 3x100 via a temporary Debug entry using the production coordinator and Android MediaStore. Do not mistake this for manually selecting 300 items or for a signed QA upgrade.
