# Android change review 5226

Baseline 42ac74e, reviewed through bd98714. This review covers the 28 changed files and the supplied diff hunks. It is not a line-by-line review of the unchanged repository, a substitute for a second independent reviewer, or device acceptance. No build or device tests were run by this reviewer.

Read all supplied changed hunks and inspected complete new streaming decrypt and cache eviction modules. Checked channel dispatch, staged authentication and publication, lifecycle, search schema and token replacement, OCR scheduling, guest lock, export queue, widgets and reminder paths. No additional verified defect was found beyond the BMP and motion/original issues already assigned to the integration owner. The Android 9 legacy export window and publish-time race remain as recorded in QA 5225.

Changed file coverage (added / deleted lines)

| Added | Deleted | File |
| ---: | ---: | --- |
| 2 | 0 | android/app/src/main/AndroidManifest.xml |
| 34 | 10 | android/app/src/main/kotlin/com/withyou/couple_photo_prototype/CoupleSyncChannelController.kt |
| 0 | 39 | android/app/src/main/kotlin/com/withyou/couple_photo_prototype/CoupleSyncChannelDbAndMediaExt.kt |
| 82 | 18 | android/app/src/main/kotlin/com/withyou/couple_photo_prototype/CoupleSyncChannelLanExt.kt |
| 1 | 2 | android/app/src/main/kotlin/com/withyou/couple_photo_prototype/CoupleSyncChannelMotionExt.kt |
| 383 | 0 | android/app/src/main/kotlin/com/withyou/couple_photo_prototype/CoupleSyncChannelStreamDecryptExt.kt |
| 6 | 0 | android/app/src/main/kotlin/com/withyou/couple_photo_prototype/LanSyncServerController.kt |
| 1 | 0 | android/app/src/main/kotlin/com/withyou/couple_photo_prototype/LanSyncServerInboundExt.kt |
| 1 | 0 | android/app/src/main/kotlin/com/withyou/couple_photo_prototype/LanSyncServerSessionExt.kt |
| 105 | 26 | android/app/src/main/kotlin/com/withyou/couple_photo_prototype/LibrarySearchIndexDb.kt |
| 31 | 7 | android/app/src/main/kotlin/com/withyou/couple_photo_prototype/LunarCalendarEngine.kt |
| 40 | 2 | android/app/src/main/kotlin/com/withyou/couple_photo_prototype/MainActivity.kt |
| 53 | 17 | android/app/src/main/kotlin/com/withyou/couple_photo_prototype/MediaImportController.kt |
| 175 | 0 | android/app/src/main/kotlin/com/withyou/couple_photo_prototype/OfflineOcrTextController.kt |
| 50 | 0 | android/app/src/main/kotlin/com/withyou/couple_photo_prototype/OfflineVisionIndexController.kt |
| 64 | 6 | android/app/src/main/kotlin/com/withyou/couple_photo_prototype/PostcardExportController.kt |
| 5 | 3 | android/app/src/main/kotlin/com/withyou/couple_photo_prototype/RitualReminderWorker.kt |
| 69 | 0 | android/app/src/main/kotlin/com/withyou/couple_photo_prototype/RitualsWidgetController.kt |
| 35 | 0 | android/app/src/main/kotlin/com/withyou/couple_photo_prototype/SearchIndexSchemaSupport.kt |
| 46 | 3 | android/app/src/main/kotlin/com/withyou/couple_photo_prototype/SearchIndexTokenizer.kt |
| 144 | 0 | android/app/src/main/kotlin/com/withyou/couple_photo_prototype/SyncBlobCacheEvictor.kt |
| 9 | 2 | android/app/src/main/kotlin/com/withyou/couple_photo_prototype/SyncStagingPool.kt |
| 2 | 1 | android/app/src/main/kotlin/com/withyou/couple_photo_prototype/VaultCryptoEngine.kt |
| 190 | 0 | android/app/src/main/kotlin/com/withyou/couple_photo_prototype/VaultSecurityController.kt |
| 65 | 0 | android/app/src/main/kotlin/com/withyou/couple_photo_prototype/VisionLabelMapper.kt |
| 82 | 2 | android/app/src/main/kotlin/com/withyou/couple_photo_prototype/WidgetSnapshotSupport.kt |
| 32 | 9 | android/app/src/main/kotlin/com/withyou/couple_photo_prototype/WithYouAppWidgetProvider.kt |
| 7 | 13 | android/app/src/main/kotlin/com/withyou/couple_photo_prototype/WithYouWidgetRenderer.kt |
