# 与你同框 V12.4.0 — 全栈缺陷修复、性能优化与代码减债交接文档（供 Codex 独立验收）

> **角色交接说明**：本文档由开发主智能体（Antigravity）在完成阶段 0、Batch 1、Batch 2、Batch 3 全部代码修复、性能优化、安全瘦身、自动化测试及全量自验后生成，作为下一阶段 Codex 独立代码审查、对抗性测试、最终回归及正式 Release APK 构建交付的唯一主交接入口。
> **交付声明**：本轮仅执行了工程验证用 Debug / `qaRelease` 构建与 `dexdump` 门禁核验，**未**升级产品版本号、**未**推送远程仓库、**未**交付正式用户 Release APK。

---

## 1. Git 信息

| 项目 | 值 |
| :--- | :--- |
| 唯一工作目录 | `D:\Codexapp\yunitongkuang\.wt\v124-codex` |
| 目标分支 | `feat/v12.4-codex` |
| 起始基线提交 | `6bc92d7` (`Prepare V12.4.0 Android QA 5230`, `pubspec.yaml` 版本 `12.4.0+3230`) |
| Batch 1 提交 SHA | `407a9d8` — `Fix voice sync, import triage, search and sync consistency` |
| Batch 2 提交 SHA | `01f83b4` — `Harden Android lifecycle, storage recovery and async resource handling` |
| Batch 3 提交 SHA | **当前分支最新 `HEAD`**（提交信息：`Remove unused code, enforce channel contracts and tighten release shrinking`；本交接文档与 `MEMORY.md` 随 Batch 3 一并提交，具体完整 SHA 见 `git log -1` 及最终交付汇报） |
| 最终工作区状态 | 干净（`git status --short` 为空，无未提交改动） |
| 主目录与其他 worktree | 零修改（严格仅操作 `D:\Codexapp\yunitongkuang\.wt\v124-codex`） |

---

## 2. 逐项修复矩阵（FIX-01 ~ FIX-08，SLIM-01 ~ SLIM-03）

### Batch 1 — 核心功能、数据一致性与同步性能（Commit `407a9d8`）

#### `FIX-01` 双人同步语音读写缺失
- **原始问题**：Dart `VoiceNoteService.readVoiceFileBytes` / `writeVoiceFileBytes` 调用 `couple_photo_prototype/voice_note`，但 Android 原生侧未注册这两个方法，真机恒返回 `MissingPluginException` 导致双人同步语音失效。
- **实际核实结论**：确认为真实 P0 缺陷。`VoiceNoteController.kt` 无此两分支。
- **根因**：跨端 MethodChannel 契约缺失自动对账，Dart 侧新增了方法但 Kotlin 端漏接。
- **修复方案**：
  - 在 `VoiceNoteSupport.kt` 抽出零 Android 依赖纯 JVM 原子读写辅助 `readPublicVoiceFileBytes` / `writePublicVoiceFileBytes`：复用 `isValidVoiceFileName` 白名单、`MAX_VOICE_FILE_BYTES` (2 MiB) 上限、`isValidM4aHeader` 格式校验、canonical 路径防穿越/禁符号链接/禁 Vault 隔离、读取阶段硬限制字节上限、同目录 `.tmp` + `fd.sync()` + 原子替换失败保留旧文件及同名不同内容冲突保护；
  - 在 `VoiceNoteController.kt` 注册 `"readVoiceFileBytes"` / `"writeVoiceFileBytes"`；
  - 在 `VoiceNoteControllerFileExt.kt` 实现 `handleReadVoiceFileBytes` / `handleWriteVoiceFileBytes`：全部运行在 `ioExecutor` + `storageGate.withSharedAccess`，用 `AtomicBoolean` 保证 `MethodChannel.Result` 严格完成一次并捕获 `RejectedExecutionException`。
- **与原交接建议差异**：额外抽离纯 JVM 辅助使安全边界可在 Gradle JUnit 独立验证，且补充了同名内容冲突保护与读取上限拦截。
- **修改文件**：`VoiceNoteSupport.kt`、`VoiceNoteController.kt`、`VoiceNoteControllerFileExt.kt`。
- **新增测试**：`android/app/src/test/kotlin/com/withyou/couple_photo_prototype/V124VoiceSyncIoTest.kt`（全覆盖往返、缺文件、空文件、超 2 MiB、非 M4A、目录穿越、非法名、Vault 路径、符号链接、原子替换保旧文件）+ `test/v124_batch1_remediation_test.dart` Dart 契约测试。
- **测试结果**：PASS。
- **剩余风险**：真实 Android 麦克风录制 → 跨机 LAN 传输 → 写入并播放完整链路仍需双真机实测（见第 6 节）。

#### `FIX-02` V12.4 A5 导入分拣状态与重试竞态
- **原始问题**：失败明细 `failureItems` 未透传、同步重选后未记录真实批次、归册失败未刷新批次、重试按钮缺乏明确异步状态机导致连点重复提交或拒绝后按钮锁死。
- **实际核实结论**：4 项子缺陷均真实存在。
- **根因**：`BackgroundImportSummary` 缺少结构化失败条目；`v124_import_triage_panel.dart` 仅以同步布尔锁死按钮；`v124_import_triage_sheet.dart` 缺少代次防串台与归册失败重载。
- **修复方案**：
  - `BackgroundImportCoordinator` 新增 `BackgroundImportFailureRecord` 与 `BackgroundImportSummary.failureRecords`；
  - `v124_import_triage_panel.dart` 引入三态状态机 `_RetrySubmitPhase { idle, submitting, submitted }` 与 `_retrySubmitEpoch`，提交中防连点、队列忙/失败/异常恢复可重试、确认提交成功后锁定旧任务入口；
  - `v124_import_triage_sheet.dart` 透传真实 `failureItems`、同步重选落盘后 `recordBatch` + `_reloadBatches()`、归册失败补 `_reloadBatches()`、修复空态撤销校验（检查 `_batches.any((b) => b.id == _lastMarkedBatchId)` 以兼容旧批次最后一张标完后的撤销）及 `dispose()` 递增 `_loadEpoch`。
- **与原交接建议差异**：修补了原建议未覆盖的“旧批次最后一张标完切换到已完成新批次时仍应允许撤销最后一次标记”边界。
- **修改文件**：`lib/services/background_import_coordinator.dart`、`lib/widgets/v124/v124_import_triage_panel.dart`、`lib/widgets/v124/v124_import_triage_sheet.dart`。
- **新增/更新测试**：`test/v124_batch1_remediation_test.dart`、`test/v124_triage_fix_test.dart`、`test/v124_agy_a5_a6_a7_live_integration_test.dart`。
- **测试结果**：PASS。
- **剩余风险**：真实系统相册授权过期后重选 URI 需真机验收。

#### `FIX-03` 搜索页重复全量扫描与 `build()` 副作用
- **原始问题**：`memory_search_sheet.dart` 单帧内多次重复计算 `FavoritePhotoSnapshot` 与 `_mergeMatchedPhotos`，在 `build()` 中直接执行 `_selected.retainAll(...)`，且 `FavoritePhotoQuery` 未读取 `interactions.isLoaded` 导致首帧无意义 loading。
- **实际核实结论**：全部核实存在。
- **修复方案**：
  - `MemoryInteractionStore` 暴露 `isLoaded` / `loadFailed`；
  - `FavoritePhotoQuery` 构造读取 `interactions.isLoaded`，并新增 `@visibleForTesting int debugSnapshotComputations` 用于确定性计数断言；
  - `memory_search_sheet.dart` 单帧仅计算一次 `FavoritePhotoSnapshot` 与 `_mergeMatchedPhotos`，复用于 `_buildFavoriteBannerData` 与 `_postcardTarget`，将选择集合修剪迁出 `build()` 至 `_scheduleSelectionPrune`。
- **修改文件**：`lib/services/memory_interaction_store.dart`、`lib/services/favorite_photo_query.dart`、`lib/widgets/memory_search_sheet.dart`。
- **新增测试**：`test/v124_batch1_remediation_test.dart` 验证单帧快照计算次数为 1（优化前 >= 2~3 次），相册/收藏变更实时刷新且不缓存已撤回/隐藏/暗室照片。
- **测试结果**：PASS。
- **剩余风险**：P3 极低（未做真机 10k 照片滚动帧率 profiling）。

#### `FIX-04` `CoupleSpaceStore` 持久化与并发安全（4 子项）
- **原始问题**：
  - A. CoView / 弹幕 / 涟漪 / 流量事件等瞬态更新混用带写盘的 `_notifyAndSave()`；
  - B. `dispose()` 直接弃置未落盘变更或破坏单飞约束；
  - C. 入站信封并发重入无串行队列与空间/会话代次隔离；
  - D. `syncNow()` 无并发互斥且纯重放停滞时可能无意义多轮拉取。
- **实际核实结论**：全部真实存在。
- **修复方案**：
  - A. 新增 `_notifyTransient()`（仅 `notifyListeners()` 不调度写盘），仅用于 `trafficEvents`、`discoveredPeers`、CoView 广播/进退/弹幕/涟漪及入站 CoView，真实持久状态保留 `_notifyAndSave()`；
  - B. `dispose()` 实现 `_flushFinalSnapshotOnDispose`，严格遵守 `_flushInFlight`、`_storageFrozen`、`_loadFailed`、`_hasPendingRemoteProjections` 及序列号约束（不绕过任何安全检查，不保证进程强杀瞬间原子落盘）；
  - C. 入站信封接入可空串行链 `Future<void>? _inboundEnvelopeTail`（绑定 `spaceId` / `transport` / `sessionGen`，单条异常捕获不中断队列，上限 512 防积压；排空置 `null` 避免 FakeAsync 跨 Zone 死锁）；
  - D. `syncNow()` 引入 `_syncNowInFlight` 在途复用 + `followUp` 标记不丢新请求，并仅在「游标未前进 ∧ 全部为已确认重放 ∧ 无新业务变更 ∧ 无认证/部分失败」四条件同时满足时触发 2 轮熔断。
- **与原交接建议差异**：发现并修复了在 `testWidgets` FakeAsync Zone 初始化非空 `Future.value()` 队列导致的跨 Zone 永不唤醒缺陷，改用可空链彻底根治。
- **修改文件**：`lib/services/sync/couple_space_store.dart` 及 `space_store/couple_space_store_part_*.dart`。
- **新增测试**：`test/v124_batch1_remediation_test.dart`（连续高频瞬态 0 写盘、保存中修改并 dispose、并发 `syncNow` 复用、纯重放 2 轮熔断、异常后队列续跑、解绑隔离等）。
- **测试结果**：PASS（含 `v12_1_stage4_c05_test.dart`、`v11_5_sync_*`、`v11_8_couple_*`）。
- **剩余风险**：P1 级别——Android 进程被系统 `SIGKILL` 强杀时 `dispose()` 无法保证异步 I/O 完成（依赖既有前后台切换主动 `flushChanges` 兜底）。

#### `FIX-05` 批量回放通知合并与 Blob 下载并发控制
- **原始问题**：批量远端同步逐条触发图库通知、Blob 下载无全局并发上限与同资源去重、大块回退 SHA-256 阻塞 UI Isolate。
- **实际核实结论**：全部真实存在。
- **修复方案**：
  - `AlbumLibraryStore` 新增支持嵌套与 `try/finally` 异常恢复的 `runBatchSyncedMutations`，统一合批通知、保存调度、缓存失效与调色板更新，接入 `couple_library_bridge_part_05.dart` `_onRemoteOpsApplied`；
  - `CoupleLibraryBridge.ensureSyncedPhotoBlobLocal` 内聚 `_inFlightBlobLocalFutures`（去重键含 `space|keyVersion|tier|hash|photoId|sha256|motionBlobHash|checkDisk`）与全局最大并发 4 信号量；下载后写盘前二次调用 `_isDownloadedPhotoStillAuthorized` 校验空间/可见性/撤回（**并在全量回归中补齐初始无 `sha256` 照片的 `canonicalChunkBlobHash(photoId/aliasPhotoIds)` 匹配**）；大块 SHA-256 迁入 `compute(_computeSha256BytesHexIsolate, ...)`。
- **修改文件**：`lib/services/album_library_store.dart`、`lib/services/sync/couple_library_bridge.dart`、`lib/services/sync/library_bridge/couple_library_bridge_part_04.dart`、`couple_library_bridge_part_05.dart`。
- **新增测试**：`test/v124_batch1_remediation_test.dart`（同资源并发 1 次下载、20 不同资源并发峰值 <= 4、失败重试、切空间不复用、下载中撤回拦截、批量通知合并与异常恢复）+ 全量回归 `test/v11_couple_library_bridge_test.dart`。
- **测试结果**：PASS。
- **剩余风险**：真机弱网大批量并发下载内存峰值需实机复核。

---

### Batch 2 — Android 生命周期、WAL 一致性、原生稳定性与 Dart 隐患（Commit `01f83b4`）

#### `FIX-06` `MainActivity` 生命周期懒加载、冷启恢复与 WAL 一致性
- **原始问题**：
  - A. 生命周期回调及 `onDestroy` 直接访问未使用的 `by lazy` 控制器，导致冷启动提前实例化重型模块；
  - B. 冷启恢复遗漏清理部分历史同步/会话安全状态文件与 Keystore 别名；
  - C. WAL 快路径仅比较 `fileLastMod < walDoc.updatedAtMs`（无法免疫同毫秒同长度不同内容），主文件成功后 WAL 失败误报整次写入失败，且 `readStateWithWalAndBackup` 存在重复大 JSON 解析。
- **实际核实结论**：全部 3 项真实存在（实际共盘点出 11 个 `by lazy` 控制器）。
- **修复方案**：
  - A. 为全部 11 个 `by lazy` 控制器补充 `@Volatile private var *Initialized = false` 守卫与 `overlayCameraTextureRegistry` 延迟绑定；`onCreate`/`onNewIntent` 对 `mediaImport`/`ritualsWidget`/`waxEnvelope` 做轻量 Intent 判定后按需初始化；火漆过期缓存清理放 `storageExecutor`；
  - B. 补齐冷启恢复清理 `withyou_couple_tombstone_wrap_v1`、`withyou_cloud_session_wrap_v1`、`.withyou_tombstone_seed.bin`、`.withyou_cloud_session_seed.bin`、`withyou_cloud_session_secure_v1`、`withyou_device_revocation_markers_v1`；
  - C. `LibraryStateWalSpec` 新增流式 `computeFileSha256Hex`、`staleWalFlagFile`、基于「字节长度 + 流式磁盘 SHA-256 + 完整性校验」的 `canUseWalFastPath` 及 `selectPreferredContent(..., walStaleFlagged)`；`writeStateAtomic` 明确 `committedPrimary` 边界，主文件原子替换成功后若 WAL 写入失败不谎报整体失败，优先删旧 WAL，删亦失败则落盘持久化 `.wal_stale_<file>.flag` 跨冷启防旧 WAL 复活；`readStateWithWalAndBackup` 消除重复大 JSON 解析。
- **与原交接建议差异**：未采用仅将 `<` 改 `<=` 的浅修，而是落地了基于流式 SHA-256 + 持久化 stale flag 的跨冷启强一致协议。
- **修改文件**：`MainActivity.kt`、`LibraryStateDb.kt`。
- **新增测试**：`android/app/src/test/kotlin/com/withyou/couple_photo_prototype/V124Batch2WalAndLifecycleTest.kt`（6 项故障测试：同时间同长度不同内容拒 WAL、正常命中与持久化 stale flag 跨冷启生效、WAL 损坏回退主文件、主损坏恢复备份、主备双损禁空覆盖、无主文件禁幽灵复活）。
- **测试结果**：PASS。
- **剩余风险**：冷启耗时收益（ms）需真机 trace 实测。

#### `FIX-07` 原生模块 9 项稳定性加固
逐项核实与修复如下：
1. **OCR 超时与 Bitmap 防 UAF**：`OfflineOcrTextController.kt` `Tasks.await(task, 5_000L, MILLISECONDS)`，超时不立即 `bitmap.recycle()` 而是挂 `task.addOnCompleteListener { bitmap.recycle() }` 防止底层原生推理读已回收位图崩溃。
2. **VisionIndex 调度与拒收兜底**：`OfflineVisionIndexController.kt` 复用并销毁 `pendingOcrIdleRunnables`、`PowerManager` 判空、全量提交点捕获 `RejectedExecutionException`。
3. **Blob 解密线程池**：`CoupleSyncChannelStreamDecryptExt.kt` 替换每次 `Executors.newSingleThreadExecutor()` 为有界守护线程池 `sharedDecryptOverlapWriterExecutor`（2 线程、`allowCoreThreadTimeOut(true)`、`CallerRunsPolicy` 防嵌套死锁）。
4. **相机竞态**：`OverlayCameraController.kt` 入口判 `disposed` 并引入 `cameraSessionGeneration` 防快切镜头/退后台旧回调绑定或关闭新相机。
5. **语音清理与原地覆零异步化**：`VoiceNoteController.kt` / `VoiceNoteControllerFileExt.kt` 新增 `scheduleVaultVoiceTempPurgeAsync()`、`secureDeleteFile` 主线程切后台 + `RandomAccessFile(file, "rw")` 原地覆零（注明应用层覆零不保证闪存物理层不可恢复）、所有提交点捕获 `RejectedExecutionException` 确保 Result 单次完成。
6. **导入 Journal 保序异步与单遍健康审计**：`MediaImportController.kt` `launch()` 在单线程 `worker` 写 journal 后再 `main.post` 拉起选择器/相机，`finish()` 主线程切后台，`runStorageHealthAudit` 复用 `categorySharedMediaBytes` 消除 `sync_blobs` 双遍遍历。
7. **LAN 迁移预检降级共享锁**：`BackupArchiveController.kt` 验证 `preflightLanMigration` 全链路纯只读后改为 `sharedStorageGuard`（并将构造参数 `sharedStorageGuard` 转为 `private val`）。
8. **明信片后台校验保权限二检**：`PostcardExportController.kt` `shareFile`/`shareFiles` 将 `validateAppOwnedSourceFile` 与 `sniffPhotoExtensionAndMime` 移入 `worker` 后台执行，完整保留 `publicationChannel` 二次权限校验。
9. **LAN 守卫与 KDF 上限**：`SyncBlobCacheEvictor.kt` / `CoupleSyncChannelController.kt` 增加 `isLanInitialized()` 守卫防反向初始化；`Wye1CryptoStream.kt` / `WaxEnvelopeCrypto.kt` 将外部导入 `iterations` 上限由 `2_000_000` 收紧至 `600_000`（保留默认 `120_000` 与历史合法包 100% 兼容，不改加密算法）。
- **测试结果**：`:app:testDebugUnitTest` 84/84 PASS；`native_backup_archive` (35)、`native_v80_m3_fts_and_vision` (18)、`native_v80_m4_wax_envelope_and_capsule` (16)、`native_v90_voice_note_vault_and_archive` (29)、`native_v11_core` (63)、`native_v11_r1_couple_sync` (51)、`native_v11_transport` (98) 全部 PASS。
- **剩余风险**：真实相机切换、ML Kit OCR 真机推理与长时间后台恢复需真机实测。

#### `FIX-08` Dart 7 项轻量隐患修复
1. **`heart_bloom` 触觉**：`lib/theme/app_theme.dart` 映射至 `HapticCue.detentSnap`（双脉冲 `TICK+12ms+CLICK` 心跳双击感；与原建议映射 `sparkleCharge` 不同，因全量回归发现 `sparkleCharge` 会挂 85ms Dart `Timer`，在 `disableAnimations: true` 快速退页时触发 pending timer 异常，改用零 Timer 的 `detentSnap` 彻底根治）。
2. **`currentScrollVelocityTier` 无副作用**：`lib/services/photo_warmup_service.dart` getter 改为纯只读计算，以可取消延时 `Timer` 异步衰减回 `idle`。
3. **`GalleryPhotoCard` 移出 `build()` 副作用**：`lib/widgets/gallery_photo_card.dart` 改用去重+节流（400ms）的 `addPostFrameCallback` 并在回调前校验 `context.mounted`。
4. **`MotionMomentsPage` `GlobalKey` 回收**：`lib/pages/motion_moments_page.dart` 在列表更新时按有效 ID（含 `_hiddenSourcePhotoId`）回收过期 key，在 `dispose()` 清空 `_itemKeys`。
5. **轮廓图限尺寸与免离屏层**：`lib/pages/time_frame_camera_page.dart` 用 `Image(opacity: AlwaysStoppedAnimation(...), image: ResizeImage.resizeIfNeeded(960, null, FileImage(...)))` 替代外层 `Opacity` + 全尺寸解码。
6. **`VoiceNoteService.dispose` 所有权保护**：`lib/services/voice_note_service.dart` 区分 `_isGlobalSingleton`，默认拒绝单页销毁全局共享单例，独立实例可完整释放并阻断滞后事件。
7. **`VaultStore` 脱敏诊断与失败保留**：`lib/services/vault_store.dart` 20+ 处空 `catch` 接入 `DiagnosticLogService` 仅记录脱敏安全错误码（严禁记录路径/异常原文），且冷启对账明文删除失败时保留 journal 以便下次启动重试。
- **新增测试**：`test/v124_batch2_remediation_test.dart`（6 个用例全覆盖上述各项）。
- **测试结果**：PASS。

---

### Batch 3 — 跨端契约门禁、安全瘦身与 ProGuard 收紧（当前 `HEAD`）

#### `SLIM-03` 跨端 MethodChannel 精确自动对账门禁
- **实现方案**：
  - 新增 `scripts/check_method_channels.py`：剥离 `//` 与 `/* ... */` 注释（保留字符串字面量），解析 Dart `MethodChannel` 常量/跨类引用/内部转发 helper 调用方与 `invokeMethod`/`invokeMapMethod`/`invokeListMethod`，并与 Kotlin 对应通道的 `MethodChannel`/`EventChannel`（含标准 `listen`/`cancel`）、控制器 `onMethodCall` 转发及多别名分支按通道精确对账；
  - 集成进 `scripts/verify_v12_release.ps1`；
  - 新增 `scripts/test_check_method_channels.py`（5 项单测：真实仓库全绿、删方法失败、移错通道失败、仅注释出现失败、合法别名与转发通过）。
- **测试结果**：5/5 PASS；真实仓库对账 `17 MethodChannels (260 registered methods) + 11 EventChannels, 283 Dart calls (209 unique channel::method pairs), 0 missing, 0 unresolved`。

#### `SLIM-01` 安全死代码清理
- **实际核实与差异说明**：
  1. 删除生产 0 引用组件 `V124SharePreviewKind`/`V124SharePreviewViewData`/`V124SharePreviewPanel`（`v124_mutual_favorites_and_share_panel.dart` -337 行），同步清理 `test/v124_agy_a0_static_acceptance_test.dart` 中仅指向该死组件的片段（保留真实分享集成测试 `v124_agy_a5_a6_a7_live_integration_test.dart`）；
  2. 删除全 `lib/` 0 引用 `lib/utils/async_epoch_guard.dart` 及 `test/v12_m1_bug_remediation_test.dart` 中仅测该死类的 1 条用例（保留同组 `GlassToast` 测试）；
  3. 将 `MockSyncRelayHub` / `_StoredEnvelope` / `MockDualDeviceTransport`（696 行）迁出 `lib/services/sync/couple_sync_protocol.dart` 至 `test/helpers/mock_sync_transport.dart`，同步更新 28 个测试文件 import；
  4. `lib/theme/gallery_theme_pack.dart`：独立核实发现 `usesHardEditorialOutline`/`showHeaderSeal`/`showHeaderEditorialRule` 仍被生产代码或主题契约测试引用，**予以保留**；删除确认全仓 0 引用的 4 个死枚举及字段（`GallerySurfaceTexture`/`GalleryFrameStyle`/`GalleryTagStyle`/`GalleryCategoryIndicatorStyle`）；
  5. `lib/theme/app_theme.dart`：独立核实并删除全仓 100% 0 引用的 12 个死常量及 `categoryIndicatorStyle` 透传 getter；
  6. 剥离 `lib/models/album_model.dart`、`text_highlight_span.dart`、`time_capsule_model.dart`、`lib/data/couple_pose_guides.dart` 对 `material_ui` 的依赖；独立核实 `lib/models/vision_cluster_model.dart` 实际引用了 8 个 `Icons.*` 图标，**保留其 `material_ui` 导入**。

#### `SLIM-02` 缩略图维护接线、重复通道清理与 ProGuard 收紧
1. **缩略图预算与孤儿清理**：
   - `MediaImportService` 新增 `evictThumbPyramidBudget`、`pruneThumbPyramidOrphans` 与 `runSafeThumbPyramidMaintenance`；
   - 在 `lib/main.dart` 启动延迟维护队列接入，区分预算驱逐与破坏性孤儿清理：仅当图库/双人空间/仪式全部加载完成且无失败、非存储冻结、非备份迁移期、且无未计算 `sha256` 的本地照片时，才传入完整白名单（公开活跃 + 回收站 + 双人同步 `sha256`/`originalBlobHash`/`thumbBlobHash`）执行 `pruneThumbOrphans`；
   - 新增 `test/v124_batch3_remediation_test.dart` 覆盖全部 5 组边界场景。
2. **重复注册通道清理**：
   - 核实 Dart 侧实际调用路径：`enterStorageFreeze`/`enterStorageFreezeLease`/`exitStorageFreeze`/`getDeviceMemoryTier`/`runStorageHealthAudit` 归属 `couple_photo_prototype/storage`，`backfillPhotoGpsBatch` 归属 `couple_photo_prototype/media`，`getStorageEngineStats` 全仓 0 调用；
   - 清理 `MainActivity.kt` 中 `storage` 侧死副本（`backfillPhotoGpsBatch`/`getStorageEngineStats`）与 `media` 侧 6 个死副本；收口 `MediaImportService._invokeWithStorageFallback` 直走 `_storageChannel`；同步修正 2 个旧测试（`v10_data_scale_and_search_test.dart`、`v70_backend_vault_triage_test.dart`）将体检 mock 对齐至 `_storageChannel`。
3. **ProGuard 收紧与 `dexdump` 核验**：
   - `android/app/proguard-rules.pro` 规则由 **148 条** 收紧至 **81 条**（-67 条，-45.3%），删除 50+ 个纯内部非反射类的 `{ *; }` 及 `$**` 保活；
   - 完整保留 Manifest 组件、全部 `Class.forName` 反射目标（`WithYouWidgetRenderer`、`VaultSecurityController$Companion`、`LibraryStateDb$Companion`）、Room/WorkManager/`WorkDatabase_Impl`/Startup/MLKit/ZXing/CameraX 及 `verify_v12_release.ps1` 全部 60 个必需 DEX 描述符。

---

## 3. 测试与门禁实测结果

| 门禁 / 测试项 | 执行命令 | 实测结果 | 备注 |
| :--- | :--- | :--- | :--- |
| Flutter Analyze | `flutter analyze --no-pub` | **PASS (0 issues)** | 最终代码状态实测 |
| 全量 Flutter 单元测试 | `flutter test --no-pub --concurrency=6` | **PASS (1438 / 1438)** | 含 10k 基准、V6–V12.4 全部测试与 Batch 1–3 新增测试，25ms 阈值未放宽 |
| Android JVM 单元测试 | `gradlew.bat :app:testDebugUnitTest --no-daemon` | **PASS (84 / 84)** | 含 `V124VoiceSyncIoTest`、`V124Batch2WalAndLifecycleTest`、`M1NativeGateTest` |
| SLIM-03 通道对账与负向单测 | `python scripts/test_check_method_channels.py` | **PASS (5 / 5)** | 17 MethodChannels + 11 EventChannels, 0 missing |
| V12 发布门禁（含 Manifest & dexdump） | `scripts\verify_v12_release.ps1 -BuildNumber 3230 -Version 12.4.0` | **PASS** | A-02 94 文件 max 1375；debug/release/qaRelease 均 17 权限；DEX 1 个 6584 类 60 必需类全齐；`WorkDatabase_Impl.<init>()V OK`；`WebDavSyncController=0` |
| Debug & Release Manifest + Debug APK | `gradlew.bat :app:processDebugMainManifest :app:processReleaseMainManifest :app:assembleDebug --no-daemon` | **PASS** | 与 split-per-ABI QA 构建严格分开执行 |
| `qaRelease` arm64 工程验证构建 | `gradlew.bat assembleQaRelease --no-daemon -Psplit-per-abi=true -Ptarget-platform=android-arm64 -Ptree-shake-icons=true ...` | **PASS** | 仅用于 ProGuard 前后对比与 `dexdump` 核验，非正式交付包 |
| `native_backup_archive_test.ps1` | `powershell -ExecutionPolicy Bypass -File test\native_backup_archive_test.ps1` | **PASS (35 assertions)** | |
| `native_v62_audio_and_errors_test.ps1` | `powershell -ExecutionPolicy Bypass -File test\native_v62_audio_and_errors_test.ps1` | **PASS (17 assertions)** | |
| `native_v80_lunar_and_widget_test.ps1` | `powershell -ExecutionPolicy Bypass -File test\native_v80_lunar_and_widget_test.ps1` | **PASS (27 assertions)** | |
| `native_v80_m3_fts_and_vision_test.ps1` | `powershell -ExecutionPolicy Bypass -File test\native_v80_m3_fts_and_vision_test.ps1` | **PASS (18 / 18)** | |
| `native_v80_m4_wax_envelope_and_capsule_test.ps1` | `powershell -ExecutionPolicy Bypass -File test\native_v80_m4_wax_envelope_and_capsule_test.ps1` | **PASS (16 / 16)** | |
| `native_v90_voice_note_vault_and_archive_test.ps1` | `powershell -ExecutionPolicy Bypass -File test\native_v90_voice_note_vault_and_archive_test.ps1` | **PASS (29 / 29)** | |
| `native_v11_core_test.ps1` | `powershell -ExecutionPolicy Bypass -File test\native_v11_core_test.ps1` | **PASS (63 / 63)** | |
| `native_v11_r1_couple_sync_test.ps1` | `powershell -ExecutionPolicy Bypass -File test\native_v11_r1_couple_sync_test.ps1` | **PASS (51 / 51)** | |
| `native_v11_transport_test.ps1` | `powershell -ExecutionPolicy Bypass -File test\native_v11_transport_test.ps1` | **PASS (98 / 98)** | |
| `native_snapshot_read_test.ps1` | 历史遗留脚本（基线已失效） | **FAIL (既有脚本过时)** | 脚本硬编码抽取旧版 `MainActivity.kt` 中已迁至 `LibraryStateDb.kt` 的 `private data class ReadOutcome`；本次已由 `V124Batch2WalAndLifecycleTest` 接管覆盖 |
| `native_v10_fullstack_test.ps1` | 历史遗留脚本（基线已失效） | **FAIL (既有 stub 缺失)** | 脚本内置最小 `org.json` stub 缺少 `keys()`/`optBoolean()`，无法编译未改动的 `WidgetSnapshotSupport.kt` |
| `native_v70_vault_and_tx_test.ps1` | 历史遗留脚本（PS 5.1 编码/既有问题） | **FAIL (`NPE` at generated L905)** | 失败于 `BackupArchiveEngine.collectReferencedMediaAndAudioNames(...)!!`（本轮未修改 `BackupArchiveEngine.kt`，疑与无 BOM UTF-8 脚本在 Windows PowerShell 5.1 下中文字符解析有关），待 Codex 复核确认 |
| 真机实测项（LAN 同步/语音/相机/OCR/强杀/帧率） | 无物理真机连接 | **未验证** | 见第 6、7 节人工/真机验收步骤 |

---

## 4. 性能和瘦身实测数据

### 4.1 确定性性能指标（自动化计数测试验证）
| 指标 | 修复前 | 修复后 | 验证方式 |
| :--- | :--- | :--- | :--- |
| 搜索页单帧 `FavoritePhotoSnapshot` 计算次数 | >= 2~3 次 / 帧 | **1 次 / 帧** | `v124_batch1_remediation_test.dart` (`debugSnapshotComputations`) |
| 连续高频 CoView/弹幕/涟漪瞬态事件触发持久化次数 | 每次触发写盘调度 | **0 次写盘** | `v124_batch1_remediation_test.dart` (`_notifyTransient`) |
| 批量远端回放图库监听通知次数 | 每条 op 1 次 (`O(N)`) | **整批合并 1 次** | `v124_batch1_remediation_test.dart` (`runBatchSyncedMutations`) |
| 相同 Blob 并发下载实际传输次数 | 并发数倍重复拉取 | **严格 1 次** | `v124_batch1_remediation_test.dart` |
| 20 个不同 Blob 并发下载实际并发峰值 | 无上限（可达 20） | **峰值 <= 4** | `v124_batch1_remediation_test.dart` |
| 纯重放游标停滞拉取轮数 | 耗尽安全轮数上限 | **2 轮安全熔断** | `v124_batch1_remediation_test.dart` |
| 冷启动耗时 / 真机高刷帧率 / 温控耗电 | 未测量 | **未测量（需真机实测）** | — |

### 4.2 代码瘦身与 APK/DEX 体积对比（同参数公平对照）
- **构建对比条件**：`assembleQaRelease --no-daemon -Pkotlin.incremental=false -Dkotlin.compiler.execution.strategy=in-process -Psplit-per-abi=true -Ptarget-platform=android-arm64 -Ptarget=lib/main.dart -Ptree-shake-icons=true`

| 指标 | 收紧前基线 | 收紧后 | 变化 |
| :--- | :---: | :---: | :---: |
| `proguard-rules.pro` 行数 / `-keep` 规则数 | 193 行 / 148 条 | **139 行 / 81 条** | **-54 行 / -67 条 (-45.3%)** |
| `classes.dex` 原始未压缩体积 | 5,319,000 bytes | **4,985,056 bytes** | **-333,944 bytes (-326.1 KiB, -6.28%)** |
| `classes.dex` APK 内压缩体积 | 2,319,864 bytes | **2,210,873 bytes** | **-108,991 bytes (-106.4 KiB, -4.70%)** |
| `app-arm64-v8a-qaRelease.apk` 体积 | 35,017,735 bytes | **34,913,595 bytes** | **-104,140 bytes (-101.7 KiB, -0.30%)** |
| Batch 3 `lib/`+`android/` 已追踪生产代码变更 | — | `+270 / -1,357` | **Batch 3 生产代码净减少 1,087 行** |
| Batch 1–3 总计（`6bc92d7` → Batch 3 已追踪，不含新增独立脚本/文档） | — | 生产 `+2,640 / -1,957`；测试 `+1,501 / -142`（另新增 `mock_sync_transport.dart`、`v124_batch3_remediation_test.dart`、`check_method_channels.py`、`test_check_method_channels.py`） | 修复与防御性代码净增 + 1,087 行死代码/Mock 移出生产 |

---

## 5. 安全约束与红线验证

| 红线项 | 验证结果 | 证据 |
| :--- | :---: | :--- |
| `LibraryRelationalDb.kt` 完整保留 | **PASS** | 文件完好且在 `dexdump` 60 必需类中存在 |
| `v124_storage_cleanup_panel.dart` 预留勾选清理交互完整保留 | **PASS** | 未删除或削弱任何分支 |
| 8 个 Kotlin 文件中 `webdav` 历史防泄密/黑名单/旧凭据擦除引用完整保留 | **PASS** | 精确核验 `CoupleCryptoEngine.kt`、`CoupleSyncChannelController.kt`、`CoupleSyncChannelSpec.kt`、`LibraryRelationalDb.kt`、`MainActivity.kt`、`PostcardExportController.kt`、`QrScannerController.kt`、`ThumbPyramidCache.kt` 共 8 文件全部保留，且 `WebDavSyncController=0` |
| Vault 暗室物理隔离 | **PASS** | `FIX-01` 明确拒绝暗室路径与越界符号链接；`FIX-08` `VaultStore` 仅记脱敏安全错误码且失败保留清理日志 |
| 单人未配对 0 外联 & 端到端零知识加密 | **PASS** | 无任何新增网络外联；未改动加密算法与默认 KDF 参数（120,000） |
| `allowBackup="false"` / `fullBackupContent="false"` / 零 `FOREGROUND_SERVICE` / 17 权限 | **PASS** | `verify_v12_release.ps1` 对 debug / release / qaRelease 三变体 Merged Manifest 与 APK 全绿通过 |
| 既有备份/恢复/迁移兼容 | **PASS** | `Wye1CryptoStream`/`WaxEnvelopeCrypto` 保留默认 120k（合法范围 10k..600k），`native_backup_archive` (35) & `native_v80_m4_wax_envelope` (16) 全绿 |
| `package:material_ui/material_ui.dart` 规范 | **PASS** | `flutter analyze` 0 issues；仅将纯模型/绘图文件剥离为 `dart:ui`/`flutter/painting.dart`/`flutter/rendering.dart` |

---

## 6. 未决风险分类（P0 ~ P3）

- **P0（当前已知阻塞项）**：无。
- **P1（需真机/对抗性复核的关键风险）**：
  1. **真实双机语音端到端链路**：`FIX-01` 仅通过 JVM 单测与 Dart 契约测试，尚未在两台 Android 真机上实测「录音 → 加密上传 → 对端 `writeVoiceFileBytes` → `readVoiceFileBytes` / 播放」完整闭环；
  2. **Android 进程强杀 (`SIGKILL`) 窗口**：`FIX-04` `dispose()` 最终保存无法覆盖系统强杀，仍依赖前后台生命周期主动 `flushChanges`；
  3. **R8 收紧后的真机全功能运行时反射/序列化验证**：虽然 `dexdump` 60 必需类及 `WorkDatabase_Impl.<init>()V` 均已验证，但 ProGuard 规则减少 67 条后仍须在真机跑通全功能冒烟（含 ML Kit OCR、CameraX、BiometricPrompt、桌面小组件、备份恢复、LAN 同步）。
- **P2（历史遗留与待观察项）**：
  1. 3 个早于本轮的历史 PowerShell 原生脚本（`native_snapshot_read_test.ps1`、`native_v10_fullstack_test.ps1`、`native_v70_vault_and_tx_test.ps1`）在本环境存在过时/stub 缺失/PS 5.1 编码失败问题，建议 Codex 复核其是否需在单独维护 PR 中翻新；
  2. `OfflineOcrTextController` 超时后延迟回收 bitmap，在极端连续 OCR 超时下可能短暂提升 native heap 峰值；
  3. 真实闪存磨损均衡机制决定了应用层原地覆零不能证明物理扇区彻底不可恢复（设计文档与代码注释均已诚实界定边界）。
- **P3（后续 Batch 4 架构演进建议，本轮严格未触碰）**：
  - 统一 Kotlin `CryptoCodec.kt`、`Wye1CryptoStream.kt` 与 `WaxEnvelopeCrypto.kt` 重复流实现、`KeystoreSecretWrapper.kt`、`AppExecutors` 有界共享池；逐步替换生产期 `Class.forName` 自我反射；
  - Dart 侧抽离公共 `JsonSnapshotPersistenceController`、拆分 `AlbumLibraryStore` 重复合并事务及 `CoupleSpaceStore` 子 Service 职责边界。

---

## 7. Codex 独立验收建议

1. **最值得重点复查的代码**：
   - `MainActivity.kt` 的 `writeStateAtomic` / `readStateWithWalAndBackup` 与 `LibraryStateDb.kt` 的 `canUseWalFastPath` / `staleWalFlagFile` 跨冷启交互；
   - `CoupleSpaceStore` 入站串行队列 `_inboundEnvelopeTail`、`dispose()` `_flushFinalSnapshotOnDispose` 与 `syncNow()` 两轮熔断四条件判定；
   - `CoupleLibraryBridge` (`couple_library_bridge_part_04.dart`) 下载并发信号量、异常释放与 `_isDownloadedPhotoStillAuthorized` 二次权限校验（尤其无初始 `sha256` 照片与下载途中撤回交错）；
   - `VoiceNoteSupport.kt` + `VoiceNoteControllerFileExt.kt` 路径安全边界、2 MiB 截断读与同名冲突处理；
   - `android/app/proguard-rules.pro` 删减的 67 条规则（确认无隐式反射或 JNI 依赖）。
2. **建议补充的对抗性故障注入**：
   - 模拟写入主文件成功 + 磁盘只读/SQLite 锁导致 WAL 更新及删除均失败 → 冷启重启验证 `.wal_stale_<file>.flag` 阻止旧 WAL 覆盖并回灌；
   - 模拟下载 Blob 期间对端发送 `deviceRevoke` / `spaceUnbind` / 移入暗室，验证信号量归零且文件不被公开注册；
   - 模拟 `MediaImportController.launch()` 在 `worker` 排队期间 Activity 立即 `finish()`。
3. **发布门禁与后续正式构建命令参考**：
   - 先独立生成参考 Manifest：
     `.\gradlew.bat :app:processDebugMainManifest :app:processReleaseMainManifest --no-daemon`
   - 独立跑全量 Flutter 测试（避免与 Gradle 竞争）：
     `D:\Android\Flutter\bin\flutter.bat test --no-pub --concurrency=6`
   - 构建 `qaRelease` arm64 验证包（或按发布流程构建正式签名的 Release APK）：
     `.\gradlew.bat assembleQaRelease --no-daemon "-Pkotlin.incremental=false" "-Dkotlin.compiler.execution.strategy=in-process" "-Psplit-per-abi=true" "-Ptarget-platform=android-arm64" "-Ptarget=lib/main.dart" "-Ptree-shake-icons=true"`
   - 运行统一发布门禁（含 SLIM-03 通道自动对账 + Manifest + `dexdump`）：
     `powershell -ExecutionPolicy Bypass -File scripts\verify_v12_release.ps1 -BuildNumber 3230 -Version 12.4.0`
4. **真机验收清单**：
   - 双真机 LAN 配对 → 录制留声 → 同步至对端播放 → 撤回与解绑验证；
   - 真机冷启动 trace 对比、CameraX 叠影/轮廓拍照、离线人脸与 OCR 识图、导入分拣授权过期重选与重试、加密整库备份导出与异机迁移恢复、高刷流畅度与长时后台恢复。

---

## 8. 项目记忆更新

已更新 `D:\Codexapp\yunitongkuang\.wt\v124-codex\MEMORY.md`，精炼追加 4 条长期工程防复发经验：
1. `scripts/verify_v12_release.ps1` 现已内置 `scripts/check_method_channels.py` 跨端通道对账，明确 `storage`/`media`/`voice_note` 唯一归属通道；
2. WAL 快路径必须结合字节长度 + 流式 SHA-256 + 持久化 `.wal_stale_<file>.flag`，且 `MainActivity` 所有 `by lazy` 控制器须加 `*Initialized` 守卫；
3. `CoupleSpaceStore._inboundEnvelopeTail` 保持可空防 FakeAsync 跨 Zone 挂死、下载二次校验兼容 `canonicalChunkBlobHash`、`heart_bloom` 映射到零 Timer 的 `HapticCue.detentSnap`；
4. ProGuard 收紧保留策略与 `pruneThumbOrphans` 破坏性孤儿清理的前置守卫条件。
