# V12.4 storage category handoff

The existing `runStorageHealthAudit` response has four optional category fields.
They can be read from `StorageHealthReport` without another platform call.

| Dart field | Measured private directory | Cleanup authorization |
| --- | --- | --- |
| `categoryProtectedMediaBytes` | user_photos, user_audio, user_voice | None |
| `categoryThumbnailBytes` | thumb_cache and thumb_pyramid_v11 | None |
| `categorySharedMediaBytes` | sync_blobs | None |
| `categorySyncStagingBytes` | sync_staging | None |

All fields are nullable. Missing support, denied access, linked roots, a failed scan, or an invalid native value means unknown. An existing empty or absent directory under a readable parent returns zero. The scanner deduplicates identical canonical paths within one category. It rejects symbolic links and includes temporary entries within the measured directories. It does not distinguish hard links, deleted-but-open files, logical photo references, trash, active staging from expired staging, or recoverable shared originals. The native audit runs on its existing worker, so values are point-in-time measurements and can change during a scan. The existing `thumbCacheBytes` already includes the pyramid and must not be added to `thumbPyramidBytes`.

The protected media category can include temporary files and trash. Vault bytes are not included in these new fields. Privacy-sensitive displays must continue to honor the existing vault authorization rules. Do not treat these fields as a complete app total or present shared media as safely downloadable from the partner.

No category authorizes deletion. The existing thumbnail and orphan cleanup APIs lack a per-item result joined to a proven concurrent-reader and active-transfer guard. Adding a user-facing cleanup button on this evidence would risk invalidating active readers or misreporting reclaimed space. A later cleanup API must revalidate under the same locks that protect readers and active writes, and report actual bytes, skips and errors. Until then the UI must disable cleanup for these category values.

Regression coverage: `test/v124_codex_storage_report_test.dart` checks unavailable and legacy fields. `V124StorageCategoryTest` checks repeated directory roots, missing paths and a simulated linked root. Real symlink creation requires host privileges and Android device behavior remains unverified.
