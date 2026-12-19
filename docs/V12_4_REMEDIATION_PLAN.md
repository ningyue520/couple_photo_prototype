# 与你同框 V12.4.0 — 缺陷修复、性能优化与代码减债实施方案

> 创建时间：2026-12-19  
> 工作树：`D:\Codexapp\yunitongkuang\.wt\v124-codex`  
> 分支：`feat/v12.4-codex`  
> 基线提交：`6bc92d7`（`Prepare V12.4.0 Android QA 5230`，`pubspec.yaml` 版本 `12.4.0+3230`）

---

## 一、环境与修改前基线

| 项目 | 实测基线 |
| :--- | :--- |
| Flutter / Dart / JDK | Flutter `3.50.1` / Dart `3.14.0` / OpenJDK `21.0.12.1` |
| `flutter analyze --no-pub` | `No issues found!`（6.8s） |
| 核心 Dart 回归基线（7 个核心套件） | 57 tests passed（`v124_triage_fix`, `v124_agy_a5_a6_a7`, `v124_agy_a1_a2`, `v124_integration_authority`, `v11_5_sync_coview_favorite_core`, `album_library_reliability`, `backend_services`） |
| Android Gradle JVM 单测 (`:app:testDebugUnitTest`) | `BUILD SUCCESSFUL`（72 JVM tests） |
| 已有 QA 5230 基线（`docs/V12_4_INTEGRATION.md`） | 1,418 Flutter tests、72 Android JVM tests、arm64 `qaRelease` APK `35,536,051` bytes、`proguard-rules.pro` 193 行（148 条 `-keep`） |
| 门禁硬约束（`scripts/verify_v12_release.ps1`） | 1) A-02 文件行数上限：`part of` & 同步核心 Dart `<=1500` 行、`viewer_postcard_back.dart <=1400` 行、`CoupleSyncChannel*.kt <=1300` 行；2) DEX `required` 60 个必需类与 `WorkDatabase_Impl.<init>()V` 不可裁删；3) 17 项权限清单与安全标志完全匹配。 |

### 关键性能与行为基线（待每批以确定性单测前后对照）
1. **语音同步跨端契约（FIX-01）**：`VoiceNoteController.kt` 缺失 `readVoiceFileBytes` / `writeVoiceFileBytes`（8 处 Dart 调用命中 `notImplemented`）。
2. **搜索页单帧扫描（FIX-03）**：`MemorySearchSheet.build()` 单帧调用 3 次 `FavoritePhotoQuery.snapshot` + 2 次 `_mergeMatchedPhotos`，且在 `build()` 内修改 `_selected`。
3. **瞬态同步落盘（FIX-04）**：高频 CoView/弹幕/涟漪/流量/mDNS 均调用 `_notify()` 触发 `_schedulePersist()`；`dispose()` 直接取消定时器丢失未落盘变更；入站无串行队列；`syncNow()` 无拉取互斥锁。
4. **批量回放与 Blob 并发（FIX-05）**：`_onRemoteOpsApplied` N 条 photo upsert 触发 N 次 `AlbumLibraryStore.notifyListeners()`；5 处直接调用 `ensureSyncedPhotoBlobLocal` 绕过去重且无并发上限；回退路径在主 Isolate 算纯 Dart SHA-256。
5. **冷启/退出懒加载穿透（FIX-06）**：`MainActivity` 10 个 `by lazy` 控制器在 `onResume`/`onPause`/`onStop`/`onDestroy` 被无守卫反向构造；`onCreate` 无条件拉起 `waxEnvelope`。

---

## 二、分批次实施矩阵与风险控制

### Batch 1：核心功能、数据一致性与同步性能（FIX-01 ~ FIX-05）
| 编号 | 模块与文件 | 根因与方案 | 验收与测试 |
| :--- | :--- | :--- | :--- |
| `FIX-01` | `VoiceNoteController.kt`, `VoiceNoteControllerFileExt.kt`, `VoiceNoteSupport.kt`, `voice_note_service.dart` | 补齐 `readVoiceFileBytes`/`writeVoiceFileBytes`：复用 `VoiceNoteSupport` 白名单与 `MAX_VOICE_FILE_BYTES`(2MiB)、M4A 文件头校验、canonical 防穿越/禁 Vault、读限字节数、写同目录 `.tmp`+`fsync`+原子替换（失败保原文件）、`ioExecutor` + `storageGate.withSharedAccess` + 捕获 `RejectedExecutionException` + Result 单次完成。 | 新增 Kotlin JVM 测试 + Dart 契约测试覆盖正常读写、空/缺失/超限/非 M4A/穿越/非法名/Vault/原子替换失败保留旧文件。 |
| `FIX-02` | `v124_import_triage_sheet.dart`, `v124_import_triage_panel.dart` | 1) `_buildImportReportView` 传入真实 `failureItems`；2) 重试按钮改三态（idle/submitting/submitted），回调返回是否真正受理，防重复点击与旧回调污染，失败/队列忙可恢复重试；3) 同步重选路径补 `triageStore.recordBatch` + `_reloadBatches()`；4) 归册失败补 `_reloadBatches()`，撤销仅作用于当前活跃批次且销毁/切换安全。 | 更新并跑通 `v124_triage_fix_test.dart`、`v124_agy_a5_a6_a7_live_integration_test.dart` 及新增状态机单测。 |
| `FIX-03` | `memory_search_sheet.dart`, `favorite_photo_query.dart` | 1) 单次计算 `FavoritePhotoSnapshot` 与 `matchedPhotos` 传入 banner/postcard 构造，单帧扫描从 3 次降为 1 次、搜索合并从 2 次降为 1 次；2) 移出 `build()` 内 `_selected.retainAll`；3) `FavoritePhotoQuery` 读取 `interactions.isLoaded` 避免首帧无意义 loading。 | 新增确定性计数测试验证扫描/合并次数下降，以及相册变更/收藏更新/隐藏暗室/多选一致性。 |
| `FIX-04` | `couple_space_store.dart`, `space_store/couple_space_store_part_02/06/07/08/10/11.dart` | 1) 瞬态事件（traffic/discoveredPeers/CoView/danmaku/ripple）改走 `_notifyStoreChanged()` 不落盘；2) `dispose()` 严格遵循 `_flushInFlight`/`_storageFrozen`/`_loadFailed`/`_hasPendingRemoteProjections` 顺序执行兜底落盘；3) 入站信封全入口入串行队列，绑定 space/transport/session/generation，单条异常不中断队列；4) `syncNow()` 拉取单飞复用 + 四条件同时满足的两轮游标熔断。 | 新增确定性回归测试覆盖瞬态 0 落盘、写入中修改+dispose、同步中解绑/吊销交错、并发 syncNow、纯重放熔断、同游标有新数据不误熔断、异常恢复。 |
| `FIX-05` | `album_library_store.dart`, `couple_library_bridge_part_02/03/04/05.dart` | 1) `AlbumLibraryStore.runBatchSyncedMutations` 支持嵌套与异常恢复，批末统一失效缓存/递增 revision/notifyListeners/scheduleWrite/hydratePalettes；2) `ensureSyncedPhotoBlobLocal` 内聚并发上限（4）与含 space/version/tier/hash 的去重键，失败/取消/解绑必释放名额并二次校验可见性；3) 回退 SHA-256 迁入 Isolate。 | 新增测试覆盖同资源并发 1 次下载、20 请求峰值 `<=4`、失败重试、切空间隔离、下载中撤回/解绑、批量合并通知与异常恢复。 |

### Batch 2：Android 原生稳定性、ANR、安全与 Dart 隐患（FIX-06 ~ FIX-08）
- `FIX-06`：`MainActivity.kt` 全部 lazy 控制器初始化守卫 + 轻量 Intent 判断延迟初始化 `waxEnvelope` + 冷启恢复补齐 tombstone/cloud_session/revocation 清理 + `writeStateAtomic`/`readStateWithWalAndBackup` 提交边界、防旧 WAL 覆盖新主文件（持久化单调/内容校验，消除双重 `JSONObject` 解析）。
- `FIX-07`：`OfflineOcrTextController`（5s 超时 + 复用/释放 Idle Runnable + PowerManager 判空 + 线程池拒收处理）、`VoiceNoteController`（后台删文件 + `RandomAccessFile("rw")` 原地覆零 + `RejectedExecutionException`）、`OverlayCameraController`（`disposed` + generation）、`MediaImportController`（journal 异步保序 + 消除目录双遍历）、`BackupArchiveController`（只读迁移预检改共享锁）、`PostcardExportController`（多图嗅探移入后台保权限二次确认）、`CoupleSyncChannelStreamDecryptExt`（复用受控池防嵌套死锁）、`SyncBlobCacheEvictor`/`CoupleSyncChannelController`（防 lazy 穿透）、`Wye1CryptoStream`（兼容历史备份的合理迭代上限）。
- `FIX-08`：`V3HapticsBridge('heart_bloom')`、`PhotoWarmupService.currentScrollVelocityTier` 纯读无副作用、`GalleryPhotoCard` 移出 `build()` 副作用并防销毁后回调、`MotionMomentsPage` `_itemKeys` 安全清理、`TimeFrameCameraPage` `ResizeImage`+`Image(opacity:)`、`VoiceNoteService` 共享所有权安全销毁语义、`VaultStore` 脱敏错误码诊断日志。

### Batch 3：安全代码减债与自动化防复发（SLIM-01 ~ SLIM-03）
- 执行顺序：`SLIM-03`（通道级精确自动对账门禁 + 负向测试，集成入 `scripts/verify_v12_release.ps1`）→ `SLIM-01`（死代码清理与 Mock 迁入 `test/helpers/`，保留 `LibraryRelationalDb.kt` 与 `v124_storage_cleanup_panel.dart` 预留交互）→ `SLIM-02`（接入 `evictThumbBudget`/`pruneThumbOrphans` 带完整安全前置条件 + 清理重复通道注册 + 严格对照 `verify_v12_release.ps1` `required` 列表收紧 ProGuard 并运行 Release `dexdump` 实检）。

---

## 三、原生测试与验收清单

- **Dart/Flutter**：`flutter analyze --no-pub`、定向套件及 Batch 3 全量 `flutter test --no-pub`（先生成 Debug/Release Merged Manifest；10k 基准独立运行）。
- **Android JVM**：`.\gradlew.bat :app:testDebugUnitTest --no-daemon`。
- **Native PS1**：`test/native_v90_voice_note_vault_and_archive_test.ps1`、`test/native_v11_r1_couple_sync_test.ps1`、`test/native_v11_transport_test.ps1`、`test/native_snapshot_read_test.ps1`、`test/native_v80_m3_fts_and_vision_test.ps1`、`test/native_backup_archive_test.ps1`、`test/native_v70_vault_and_tx_test.ps1`、`test/native_v10_fullstack_test.ps1`、`test/native_v11_core_test.ps1`。
- **构建与门禁**：Batch 1/2 执行 Debug 组装；Batch 3 执行 Debug + Release + `qaRelease` 工程验证构建、`scripts/verify_v12_release.ps1` 与 `dexdump` 核验。
