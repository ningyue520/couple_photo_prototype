# V12.1 Stage 2 implementation contract

Keep 12.1.0+3210 and the M5 G1–G5 gates. No APK. Only new Kotlin and CoupleSyncChannel*.kt have a 1300-line cap. Existing BackupArchiveEngine (3559) and BackupArchiveController (2035) are integration points only.

## C-02

Use authenticated LAN frames only. Add optional chunkBytes, blobHash, tier, totalParts and totalBytes geometry to resume probes. Require the same peer, space, tier, ciphertext digest and geometry. Old peers or an unanswered probe start at zero. Store only ciphertext in private cacheDir/sync_staging. Platform calls appendSyncStagingChunk, querySyncStagingContiguousBytes and pruneExpiredSyncStaging use computed identifiers, never client paths. Verify fixed-size digest records, truncate uncommitted tails, cap at 128 MiB and expire after 24 hours. Discard failed final verification and retry once. Keep existing memory path for legacy frames. Test a 24 MiB transfer interrupted at 9 of 16 parts, rebuild receiver, verify 7 remaining parts and matching SHA-256. Test invalid paths, limits and tampering.

## C-04

Reuse the settings gallery dialog. Flush and inspect the same state as export. preflightLanMigration returns local counts, bytes and missing original hashes. Recheck after authorized, sequential LAN pulls and before issuing a code. Keep wym1 invitation, authentication, streaming archive, rollback and receipt compatible. Use optional ZIP extra metadata for payload totals. Report bytes, entries, rate and ETA every 200 ms with a terminal update. Older senders without totals show actual received size. Scope the existing keep-screen-on flag to transfer work and release on termination or disposal. Verify missing originals, retry, success, failure and cancellation, plus cross-version archive behavior.
