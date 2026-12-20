# 与你同框 V12.5 · 导入恢复阶段 0 基线验证与最小技术契约

> 定位：反重力（Antigravity）阶段 0 独立交付文档，覆盖导入恢复基线场景与断言、实际调用链崩溃点核查、V12.5 最小数据契约，以及长期发现与待 Codex 决策交接。
>
> 严守阶段 0 边界：本轮**不修改任何应用源码、现有测试、构建配置、版本、签名或已有文档**，不开发导入新功能，不把模拟测试写成真机通过。

---

## 1. 基线核验信息与执行范围

| 项 | 核验结果 |
|---|---|
| 工作树路径 | `D:/Codexapp/yunitongkuang/.wt/v125-antigravity` |
| 工作分支 | `feat/v12.5-antigravity` |
| 基线提交 | `dc60b47c6b483f5020944e72f44d01cde37c296b` (`Mark V12.4.0 QA 5232 as the fix verification build`) |
| 应用版本 | `12.4.0+3232` / Android QA `5232` |
| 聚焦议题 | `G-03`、`G-06`、`G-08`、`G-10`、`D-01`、`I1–I3`、`G1` |
| Flutter SDK | `D:/Android/Flutter/bin`（离线依赖解析，测试以 `--no-pub` 独立运行） |
| 测试样本约束 | 100% 合成非敏感样本（合成 `content://synthetic.media/item_*`、合成 `/private/user_photos/*.photo` 与固定测试相册夹具），零真实个人数据 |
| 历史记忆核对 | 已读取 `AGENTS.md`、`MEMORY.md`、`WithYou-V12.5-Draft-2.md`、`WithYou-V12.5-Codex-Second-Review.md` |

### 工具与环境受阻记录（如实保留，未修改任何构建或全局配置）

1. **`flutter pub get --offline` 的 Windows 符号链接提示**：执行 `flutter pub get --offline` 已完成离线依赖解析（`Got dependencies!`），但因本机未开启 Windows Developer Mode 而在插件 symlink 步骤返回非零退出码；随后以 `flutter test --no-pub` 运行 Flutter 单元与 Widget 测试均正常通过，未触碰任何全局 SDK 或系统设置。
2. **Android Gradle JVM 单测（`:app:testDebugUnitTest`）受阻**：独立工作树未包含被 `.gitignore` 忽略的 `android/local.properties` 与 `android/gradlew.bat`。尝试以本地缓存 Gradle 9.5.0（`--no-daemon --offline`）执行 `:app:testDebugUnitTest` 时，在 `android/settings.gradle.kts:5` 因缺少 `android/local.properties` 失败。因阶段 0 严禁修改构建配置或生成未授权配置文件，本轮未强行写入 `local.properties`，也未提交未经运行验证的 Kotlin 测试文件；原生侧受阻项在下方第 3 节与第 6 节明确标为**未在 JVM 执行 / 需后续在完整 Android 构建环境或真机补验**。

---

## 2. 场景与断言矩阵（期望行为 vs 5232 基线实测）

> 说明：以下所有 5232 已知缺陷在自动化测试中均明确标注为 **`BASELINE OBSERVATION (5232)` 正向特征测试**，仅用于锁住当前基线行为以防回归或误判，**绝不作为 V12.5 新版验收通过标准**。新版开发完成时应按“V12.5 期望行为”替换断言。

| 编号 | 关联议题 | 场景描述 | V12.5 期望行为 | 5232 基线实测行为 | 验证方式与断言要点 |
|---|---|---|---|---|---|
| `B-01` | `G-03`, `I1` | 导入完成等待 2.4 秒（顶部胶囊收起） | 顶部胶囊可在 2.4s 后收起，但持久化的批次报告仍可从入口随时查看与切换，不丢统计与失败分类 | `BackgroundImportCoordinator` 默认 `completedDisplayDuration = 2400ms`；2400ms 到期后 `_emit(BackgroundImportState.idle)`，将 `state.lastSummary` 清为 `null`；`V124ImportTriageSheetBody._buildImportReportView()` 随即返回 `null`，导入报告区域消失 | **可复跑测试已覆盖** (`test/v125_import_coordinator_baseline_test.dart`)：虚拟时钟 2399ms 时 `lastSummary != null` 且报告可见；2400ms 时 `status == idle`、`lastSummary == null`、报告区消失 |
| `B-02` | `G-03`, `G-06`, `I1` | 部分成功、部分失败时的展示文案与跳过分类 | 成功、精确跳过、失败三类严格分离；“失败”严禁文案标称为“跳过” | `BackgroundImportState.displayLabel` 对 `BackgroundImportStatus.partial` 输出 `'已收入 $succeeded 张，跳过 $failed 张'`；`BackgroundImportSummary` 无 `skippedCount` 字段；`V124ImportTriageSheetBody:703` 硬编码 `skippedCount: 0`；**当前尚无精确跳过功能** | **可复跑测试已覆盖** (`test/v125_import_coordinator_baseline_test.dart`)：构造部分失败（不模拟精确跳过），验证 `state.failed > 0` 且 `displayLabel` 含 `'跳过'`、UI 报告中精确跳过恒为 0 |
| `B-03` | `G-03`, `I1`, `I2` | 批次 1 有可重试失败项，在重试前启动批次 2 | 各批次独立持久化报告；批次 1 保留原始结果与失败分类，并清晰区分是否仍可进程内重试或需重选 | `enqueueUriImport` 第 355 行立即 `_retryableImport = null`；批次 2 一旦入队，调用 `retryFailed(batch1Id)` 立即返回 `null`；批次 2 完成后 `state.lastSummary` 被覆写，批次 1 摘要丢失 | **可复跑测试已覆盖** (`test/v125_import_coordinator_baseline_test.dart`)：批次 1 `retryableCount == 2` → 入队批次 2 → `retryFailed(batch1Id) == null` → 批次 2 结束后 `lastSummary.taskId == batch2Id` |
| `B-04a` | `G-03`, `I1` | 用户真实 `3×100` 张批量导入（默认分片 8） | 维持单批最多 100 张；3 批各自独立持久化并可切换，全部执行时原生调用分片共 `13 × 3 = 39` 次 | `MediaImportService.maxImportBatchSize = 100`，协调器默认 `chunkSize = 8`；每批 100 项按 `12×8 + 1×4 = 13` 片调用原生，3 批共 `39` 次独立原生调用与 `39` 个独立 `operationId`（尚无精确跳过，仅记录成功与失败） | **可复跑测试已覆盖** (`test/v125_import_coordinator_baseline_test.dart`)：通过真实 `MediaImportService.importUrisDetailed` + 可控 `MethodChannel` 验证调用次数严格为 `39`（每批 `13`），统计与失败索引一致 |
| `B-04b` | `G-03`, `I1` | 协调器单次注入 `300` 项压测（默认分片 8） | 仅作协调器级压测对照，与用户 3×100 分开记录；全部执行时原生调用分片共 `38` 次 | 单次向 `enqueueUriImport` 传入 300 项，按默认 `chunkSize = 8` 拆分为 `37×8 + 1×4 = 38` 片，触发 `38` 次独立原生调用与 `38` 个独立 `operationId` | **可复跑测试已覆盖** (`test/v125_import_coordinator_baseline_test.dart`)：同上真实通道边界，验证调用次数严格为 `38`，与 `3×100` 的 `39` 次分开记录 |

---

## 3. 沿实际调用链的崩溃点核查

实际调用链：
`MediaImportController.kt (journal/user_photos/tmp)` → `MediaImportService` (`_decodeResult` / `listPendingImports` / `acknowledgeImport`) → `BackgroundImportCoordinator` / `home_layout.dart (_handleResumePendingImports)` / `album_action_sheets.dart (saveImportedPhotos)` → `AlbumLibraryStore` → `ImportTriageStore`。

### 3.1 崩溃点逐项核查表

| 编号 | 崩溃点 | 实际源码路径与机制 | 5232 实测结果 | 是否已用可复跑测试证明 | 不能注入的部分与具体原因 |
|---|---|---|---|---|---|
| `C-01` | **已入库却未写待整理**（两条链路） | **链路 1（正常导入）**：`BackgroundImportCoordinator:706-719` 先 `library.flushChanges()` 落盘 `library_state.json`，再调用 `_triageStore.recordBatch(...)` 写 `import_triage_state.json`。<br>**链路 2（恢复入口）**：`home_layout.dart:546-570` 过滤已在 `activePaths` 中的照片后直接 `acknowledgeImport` + `clearPendingImportFiles`；`home_layout.dart:591-611` 恢复未入库照片后只调 `saveImportedPhotos`，全程不写 `ImportTriageStore` | 1) 若 `flushChanges()` 成功但 `import_triage_state.json` 写失败：照片已入库、无待整理记录、原生日志未确认（`persistenceFailed == true`）。<br>2) 若随后通过 `home_layout` 触发恢复：因照片已在 `activePaths`，`unclaimedRecords` 为空，**提前确认并删除了原生日志且零补写待整理**，待整理永久丢失！<br>3) 若照片尚未入库，通过 `home_layout` 恢复入库后，`saveImportedPhotos` 直接确认日志，依然**零写入待整理** | **已证明（3 个可复跑测试）** (`test/v125_import_crash_points_baseline_test.dart`)：分别驱动真实 `BackgroundImportCoordinator` 与真实 `HomeShellPage` 点击 `home_pending_imports_resume_btn` | 进程在 `library.flushChanges()` 返回后与 `recordBatch()` 调用前的真实 OS `SIGKILL` 需真机强杀验证；此处通过确定性写入故障注入与跨实例重启模拟等效持久态 |
| `C-02` | **零成功中断** | **Dart 侧**：`BackgroundImportCoordinator:675` 仅在 `allImported.isNotEmpty` 时执行落库/写待整理/确认；全部失败时跳过一切持久化，2.4s 后清空 `lastSummary`。<br>**原生侧**：`MediaImportController.kt:1504-1508`（`finish` 遇 `failure` 直接删 journal）、`1651-1666`（`pending()` 遇 `working` 且无 `"record"` 直接删 journal）、`1770-1771 & 1675-1680`（`recoverableEnvelope` 0 成功返回 `null` 后直接删 journal） | 1) Dart 侧零成功任务无任何持久化记录，2.4s 后或重启后完全消失。<br>2) **额外发现协议失配（`C-02b`）**：原生 `MediaImportController.kt:1526-1532` 在部分/全部照片已落盘但 `finish()` 写 journal 失败时返回 `status: "failure"` + 非空 `items(含 record)`；Dart `MediaImportService._decodeResult:1255` 因 `failure && photos.isNotEmpty` 抛 `FormatException`，被 `_importDetailed:468` 吞成空 `_failedResult`（丢失 `operationId`、已落盘记录和 `journal_write_failed` 错误码） | **Dart 侧与 `C-02b` 协议失配已由可复跑测试证明** (`test/v125_import_crash_points_baseline_test.dart`) | 原生 `MediaImportController.pending()` 中真实删除 0 成功 `working` journal 文件的行为，受限于工作树缺 `android/local.properties` 无法跑 `:app:testDebugUnitTest`，且 `MediaImportController` 依赖 Android `Activity`/`Os.rename`/`BitmapFactory`，需在完整 Android 环境或真机补验 |
| `C-03` | **日志暂不可读** | **原生侧**：`MediaImportController.kt:2242-2246` (`readPendingImportJournal`) 读失败时把 `id` 加入 `liveIds`，`pending()` 保留该 journal 及临时文件（已由现有 `ImportJournalRecoveryGuardTest.kt` 覆盖纯辅助函数）。<br>**Dart 恢复链路（高危缺陷！）**：`MediaImportService.listPendingImports():477` 用 `raw.map(_decodeResult)`，任意 1 条畸形导致整次抛 `FormatException`；`home_layout.dart:521-570` `_handleResumePendingImports` 捕获 `PlatformException` / `FormatException` 后把 `pendingBatches` 置空，**未提前 return**，直接落入 `unclaimedRecords.isEmpty` 分支调用 `clearPendingImportFiles()` 和 `store.clearPendingImportFiles()`；而原生 `clearPendingImportFiles()` (`MediaImportController.kt:1911-1940`) 仅检查内存 `activeId`/`running`，**不检查磁盘 `journalDir`** | 1) 当 `listPendingImports()` 抛 `PlatformException`（如 `storage_frozen`/`io_error`）或因单条畸形抛 `FormatException` 时，点击首页“继续”恢复按钮会**误调 `clearPendingImportFiles()` 清空所有非运行态临时暂存文件（含未提交的相机 `capture.part.jpg` 与导入 `.part`）并隐藏恢复横幅**，且弹窗提示“未完成的导入暂存已自动清理”！<br>2) 单条畸形 journal 会阻断 `listPendingImports()` 返回其余全部健康批次 | **两条 Dart 行为链已由可复跑测试证明** (`test/v125_import_crash_points_baseline_test.dart`)：真实 `HomeShellPage` 点击 `home_pending_imports_resume_btn` 实证 `clearPendingImportFiles` 被误调；`MediaImportService.listPendingImports()` 实证单条畸形阻断全量列出 | 原生 `MediaImportController.clearPendingImportFiles()` 与磁盘 `journalDir` 交互未能在当前无 `android/local.properties` 工作树下以 Gradle JVM 运行，需在 Android 环境/真机复核 |
| `C-04` | **确认失败** | **协调器**：`BackgroundImportCoordinator:588, 722` 使用 `unawaited(_acknowledgeImporter(opId))`，不检查返回值，也不记录重试队列。<br>**公共保存助手**：`saveImportedPhotos` (`album_action_sheets.dart:522`) `await MediaImportService.instance.acknowledgeImport(id)`，**忽略布尔返回值**仍返回 `true`。<br>**恢复入口**：`home_layout.dart:558, 607` 同样忽略 `false` 返回值并继续清横幅。<br>**后续副作用**：未确认 journal 滞留在 `media_imports/`；`showImportPhotosSheet:76` 与 `local_media_picker_page.dart:311` 不做 `activePaths` 过滤，会把已入库照片再次提示为“继续上次导入” | 即使 `acknowledgeImport` 返回 `false`（如存储冻结、磁盘异常或日志状态非 `ready`），`BackgroundImportCoordinator` 仍报 `completed` 且 `persistenceFailed == false`，`saveImportedPhotos` 仍返回 `true`，无任何待重确认持久化状态 | **已由可复跑测试证明** (`test/v125_import_crash_points_baseline_test.dart`)：分别测试 `saveImportedPhotos` 与 `BackgroundImportCoordinator` 在 `acknowledgeImport` 返回 `false` 时的静默成功行为 | 原生 `MediaImportController.acknowledge()` 在真实只读文件系统/权限异常下的底层失败需 Android 集成测试或真机验证 |
| `C-05` | **同 ID 不同集合** | `ImportTriageStore.recordBatch` (`lib/services/import_triage_store.dart:139-146`)：已存在同 `id` 时，校验 `existing.photos.length == ids.length && existing.photos.toSet().containsAll(ids)`，不相等则抛出 `StateError('Import batch identity already exists')` | 1) 同 `id` + 相同集合（即使顺序不同）幂等返回，且完整保留既有 `completed` 进度。<br>2) 同 `id` + 不同集合（追加/删减/替换）立即抛出 `StateError`，且磁盘既有 `import_triage_state.json` 保持原样不被破坏。<br>3) **直接约束 V12.5**：禁止对一个多片批次或重试复用同一 `batchId` 反复追加写入 `ImportTriageStore` | **已由可复跑测试证明** (`test/v125_import_crash_points_baseline_test.dart`)：覆盖同 ID 同集（乱序）保留 `completed` 进度、同 ID 追加 1 张抛 `StateError`、同 ID 替换集合抛 `StateError` 且原数据完好 | 无阻塞（`ImportTriageStore` 完整通道行为已在 Dart 层完全验证） |

---

## 4. V12.5 导入恢复最小数据契约（只做契约，不写生产实现）

### 4.1 私有存储文件与隐私最小集

- **新增文件**：`filesDir/import_report_history.json`（独立 schema `version: 1`），仅通过 `couple_photo_prototype/storage` 的 `readDetailed` / `writeDetailed` 读写。
- **通道放行最小化**：`MainActivity.VALID_STORAGE_FILE_NAME_REGEX` 仅精确追加 `import_report_history` 一项，复用现有 `writeStateAtomic`（同目录 `.tmp` + `fsync` + `Os.rename` + `.bak` 回滚，严格兼容 Android API 24/25，不使用 `java.nio.file`）。
- **敏感信息零落盘红线**：`import_report_history.json` 严禁包含 `content://` URI、绝对/相对文件路径、原始文件名、缩略图字节、相册标题、原始异常文本、个人/设备名称或原图 SHA-256。错误仅存脱敏枚举码，相册标题在展示时按当前图库与授权实时解析。
- **保留现有 `import_triage_state.json` schema `version: 1` 不变**，确保 5232 覆盖升级零迁移风险。

#### 最小 JSON 结构（`import_report_history.json` v1）

```json
{
  "version": 1,
  "libraryEpoch": "lib_opaque_id",
  "batches": [
    {
      "batchId": "imp_0194b...",
      "parentBatchId": null,
      "handled": false,
      "targetAlbumId": "album_internal_id",
      "createdAtMs": 1797750000000,
      "updatedAtMs": 1797750012000,
      "totalRequested": 100,
      "status": "partial",
      "chunks": [
        {
          "chunkIndex": 0,
          "attemptId": 0,
          "operationId": "550e8400-e29b-41d4-a716-446655440000",
          "sourceIndices": [0, 1, 2, 3, 4, 5, 6, 7],
          "triageChunkId": "imp_0194b...:c0:a0",
          "state": "acknowledged",
          "ackPending": false
        }
      ],
      "items": [
        {
          "sourceIndex": 0,
          "attemptId": 0,
          "outcome": "imported",
          "photoId": "import:550e8400-e29b-41d4-a716-446655440000:0"
        },
        {
          "sourceIndex": 1,
          "attemptId": 0,
          "outcome": "exact_skipped",
          "matchedPhotoId": "existing_photo_id",
          "skipCleanupState": "staged_cleaned"
        },
        {
          "sourceIndex": 2,
          "attemptId": 0,
          "outcome": "failed",
          "errorCategory": "permission_denied"
        }
      ]
    }
  ]
}
```

#### 互斥五态守恒等式

对任意批次的每个原选择索引 `sourceIndex ∈ [0, totalRequested)`，同一时刻有且仅有一个归类：
- `imported`：已确认写入目标相册并持久化（必须有稳定 `photoId`）；
- `exact_skipped`：仅同相册原样静图经 SHA-256 与实时复核证明等价后精确跳过；
- `failed`：明确失败（附脱敏 `errorCategory`）；
- `cancelled`：用户取消且明确未执行；
- `needs_verification`：中断、未知、落盘/复核未完成或跨层竞争未决（**未在 `items` 中落终态的索引默认归此态**）。

恒等式：`totalRequested == imported + exact_skipped + failed + cancelled + needs_verification`。
“待整理（triage）”是 `imported` 照片的独立状态维度，**不参与加总**。

### 4.2 批次、分片、索引与原生 `operationId` 的回调前绑定契约

解决 5232 中“原生回调返回前崩溃无法将随机 UUID 日志关联回批次”的根因：

1. **开工前预写批次头**：在调用任何原生分片之前，Dart 生成 `batchId` 并原子写入 `import_report_history.json`（含 `batchId`、`parentBatchId`、`targetAlbumId`、`totalRequested`、`createdAtMs`、`status: "planned"`）。首写失败立即中止，不启动该批。
2. **分片调用前预分配 `operationId` 并落盘**：每个分片（或重试子集）在调用 `importUrisDetailed` **之前**：
   - Dart 生成标准 UUID v4 作为 `operationId`；
   - 计算固定不可变待整理分片键 `triageChunkId = "$batchId:c$chunkIndex:a$attemptId"`；
   - 将 `{chunkIndex, attemptId, operationId, sourceIndices, triageChunkId, state: "scheduled", ackPending: false}` 原子写入 `import_report_history.json`。
3. **原生入口接收并首写关联头**：
   - `importUrisDetailed` 新增可选字段：`operationId`（原生按 `validId` 校验且拒绝与现存 journal 冲突；未传时兼容旧调用随机生成）、`batchId`、`chunkIndex`、`attemptId`、`sourceIndices`（与 `uris` 一一对应的原选择索引数组，用于区分用户重复选择同一来源时的不同索引）。
   - 原生写入 `initialJournal`（`state: "awaiting"`）与首次 `checkpoint`（`state: "working"`）即包含上述元数据，确保**首字节复制前双向绑定已落盘**。
   - 任何时候崩溃重启，恢复流程通过 `journal.operationId` / `journal.batchId` / `journal.sourceIndices` 1:1 匹配报告记录，**绝不按相近时间猜批次**。

### 4.3 统一提交顺序（报告与待整理提交后才确认原生日志）

普通导入、进程内重试与启动恢复**必须共用同一 5 阶段幂等状态机**，彻底移除恢复路径提前确认日志的旁路：

```mermaid
flowchart LR
    S1["1. 预写批次头与分片计划\n(import_report_history.json)"] --> S2["2. 原生复制与日志落盘\n(awaiting -> working -> ready)"]
    S2 --> S3["3. 目标图库落盘与附着核验\n(addPhotosToAlbum + flushChanges)"]
    S3 --> S4["4. 写待整理分片 & 更新报告终态\n(ImportTriageStore -> import_report_history)"]
    S4 --> S5["5. 核验跳过清理 & 确认原生日志\n(acknowledgeImport == true -> ackPending=false)"]
```

关键不变式：
- **Stage 3 核验**：必须满足 `library.isLoaded && !library.loadFailed && !library.isStorageFrozen && albumById(targetAlbumId) != null` 且 `!library.hasUnpersistedChanges`；按稳定身份 `import:<opId>:<localIndex>` 幂等核对已入库项，禁止重复创建，禁止目标相册失效时自动改投其他相册。
- **Stage 4 顺序与不可变性**：
  - 仅在分片结果已确定且存在已附着照片 ID 时，以不可变 `triageChunkId` 调用 `ImportTriageStore.recordBatch(...)`；同一 `triageChunkId` 重复恢复时因照片集合完全一致而幂等跳过且保留已完成/撤销进度，绝不触发 `C-05` 的 `StateError`。
  - 再原子写入 `import_report_history.json`，落盘每个 `sourceIndex` 的最终归类、分片 `state: "triage_committed"` 与 `ackPending: true`。
  - **已入库但未写待整理的恢复修复**：即使启动恢复发现 journal 中的照片已存在于 `libraryStore`（`activePaths.contains(path)`），仍必须执行 Stage 4 补齐缺失的 `triageChunkId` 与报告记录，禁止直接跳到确认！
- **Stage 5 强校验确认**：
  - 仅当图库、待整理、报告三者一致，且所有 `exact_skipped` 项均已具备安全处置记录后，才调用 `acknowledgeImport(operationId)`；
  - 必须检查返回值 `== true` 才将 `ackPending` 置为 `false`；返回 `false` 或异常时保留 `ackPending: true` 与原生日志，下次启动/重试幂等补确认。
- **零成功中断保留证据**：带 `batchId` 的原生 journal 若 0 成功中断/失败，原生不得静默删除，需在 `pending()` 中以中断摘要返回给 Dart，待 Dart 将对应 `sourceIndices` 落盘为 `needs_verification` / `failed` 后再由 Dart 确认删除。
- **修复 `C-02b` 协议失配**：原生 `finish()` 若已提交部分/全部照片但写 `ready` journal 失败，不得以 `status: "failure"` 携带非空 `record` 导致 Dart `_decodeResult` 丢弃数据；应保留已有 checkpoint journal，返回明确 `partial` + `journalWriteFailed: true`（或独立错误字段），由 Dart 按待核实/重保存处理且不提前确认。

### 4.4 横切安全与边界契约

| 维度 | 契约要求 |
|---|---|
| **旧日志与旧数据兼容** | 无 `batchId`/`sourceIndices` 的旧 `media_imports/<uuid>.json` 单独按 `legacy_<opId>` 恢复，不并入相近时间批次；仅有 `import_triage_state.json` 旧批次而无报告时 UI 展示“仅有待整理记录”；单条 journal 暂不可读或畸形时按条隔离保护文件并继续恢复其余健康日志，**严禁触发 `clearPendingImportFiles()`** |
| **访客锁与实时授权** | `GuestShowcaseLockController.locked == true` 时即时遮蔽入口、胶囊、已打开报告/待整理弹层、相册名、计数与缩略图，拦截迟到异步回调；解锁后按当前身份重载。每条 `photoId`/`matchedPhotoId`/`targetAlbumId` 展示前实时走可见性核验，撤权、隐藏、暗室、解绑、换绑后旧数据不可见 |
| **备份、换机排除与跨库隔离** | 维持 `allowBackup="false"` 与 `data_extraction_rules.xml` 全量排除；`BackupArchivePolicy.isSafeArchiveEntryPath` 严禁放行 `import_report_history.json`（及 `.bak`/`.tmp`）、`import_triage_state.json` 与 `media_imports/`（`LanDeviceMigration` 自动同步排除）。恢复其他图库时在事务提交清理阶段（同 `clearV11SyncArtifactsForRestore`）清除/隔离旧报告与旧待整理，并用 `libraryEpoch` 兜底防跨库串历史；同库覆盖升级保留有效记录 |
| **孤儿清理与暂存保护** | 报告及其 `.tmp`/`.bak` 位于 `filesDir/`，不在 `user_photos/`、`user_audio/`、`user_voice/` 媒体扫描目录内；所有清理器增加显式保留规则。原生 `clearPendingImportFiles()` 必须将 `journalDir` 中全部现存 `.json` 的 `opId`（含暂不可读 journal）加入 `liveIds` 保护。读取失败、权限未明、存储冻结或扫描不完整时停止一切清理 |
| **重试幂等与重启边界** | 进程内重试仅在原失败项 `sourceIndex`、URI 权限、目标相册授权一一对应且未失效时启用；生成新 `attemptId`/`operationId`/`triageChunkId`，按 `sourceIndex` 原子更新结果防重复计数。重启后不保留可直重试的原始 URI；先恢复原生 journal，再由用户重选生成 `parentBatchId` 关联新批次，原批次计数只读不改写 |
| **同相册原样静图 SHA-256 精确跳过 (`G-08` / `D-01`)** | 仅限**原样静图**（非实况/无伴生视频/非动图/未触发 `spaceSaver` 重编码），复用 `copyStreamSyncedAndHash` 已算 SHA-256，仅比对**同一目标相册内**已提交、实时可见、非回收站、非暗室、摘要非空且可信的已有原件（同批前项须已提交，禁止两未提交项互跳）；任一证据缺失（空摘要、原件损坏、伴生不明、重编码、跨相册、仅视觉相似）一律保留导入、不弹相似确认窗 |
| **跳过副本清理与并发保护 (`D-01`)** | **优先在操作私有暂存阶段判定**：在 `cacheDir/media_import_tmp/$opId.$index.part` 尚未提交到 `user_photos/` 前，在 `storageGate` 与图库/读者保护下复核目标原件仍存在且可用、版本未变，先持久记录跳过结论，再仅删本次独占暂存文件；若跨层锁无法证明无竞争则转 `needs_verification`。<br>**已发布副本兜底**：严禁 Dart 直接删盘；仅当原生在 `storageGate` + `mediaDeletionLock` + `MediaReferenceGuard` 下证明归属本次 `$opId.$index.photo`、图库/回收站/百事志/同步/其他 journal 零引用且 `activeReaders == 0` 且无活跃传输/导出/迁移/恢复时才可按精确文件身份删除；**严禁按 SHA-256 驱逐共享缩略图（避免误伤已有合法原件缩略图，参考 `MediaImportController.kt:972` 现存隐患）**，也不得删除伴生文件或已有原件；清理失败保留 `published_cleanup_pending` 可幂等重试，不得提前确认日志 |

---

## 5. 长期发现、风险与待 Codex 决策事项（交接清单）

### 5.1 发现与严重度评估

| 级别 | 发现 | 最小复现与源码证据 | 影响评估 |
|---|---|---|---|
| **高危 / 疑似 P0 候选** | **`home_layout` 吞掉日志读异常后误删未提交暂存文件** | `home_layout.dart:521-570` + `MediaImportController.kt:1911-1940`：当 `listPendingImports()` 抛 `PlatformException` 或因单条畸形抛 `FormatException` 时，`_handleResumePendingImports` 将 `pendingBatches` 置空并执行 `clearPendingImportFiles()`，后者仅检查内存 `activeId`/`running` 而无视磁盘 `journalDir`。已在 `test/v125_import_crash_points_baseline_test.dart` 实证 | 破坏 5232 `readPendingImportJournal` 的暂不可读保护；可能提前删除未提交的相机拍摄 `capture.part.jpg` 或 `.part` 暂存并清空首页恢复横幅，触及“错误清理”红线 |
| **高危（P1）** | **原生 `journal_write_failed` 载荷与 Dart `_decodeResult` 协议失配** | `MediaImportController.kt:1526-1532` 在部分/全部照片已提交到 `user_photos/` 但结束写 journal 失败时返回 `status: "failure"` + 非空 `record` 列表；Dart `MediaImportService._decodeResult:1255` 抛 `FormatException` 并被 `_importDetailed:468` 吞为 `_failedResult`。已在 `test/v125_import_crash_points_baseline_test.dart` 实证 | 丢失 `operationId`、已落盘记录和 `journal_write_failed` 错误码，用户误以为全部失败且无法立即入库 |
| **中危（P1）** | **单条畸形 journal 阻断全量 `listPendingImports()`** | `MediaImportService.listPendingImports():477` 直接 `raw.map(_decodeResult)`，单条损坏导致所有其他健康 pending 批次均无法列出。已在测试实证 | 叠加上述 `home_layout` 缺陷会同时丢弃其余健康批次的恢复机会 |
| **既有已裁定缺陷（V12.5 范围内）** | 2.4s 报告消失、部分失败标“跳过”、启动下一批清空失败来源、恢复路径漏写待整理与提前确认、确认失败返回 `false` 被忽略、`ImportTriageStore` 同 ID 不可追加 | 均已由本轮两个测试文件完整复现并锁定基线观察断言 | 按 V12.5 阶段 2 最小契约统一修复 |

### 5.2 待 Codex 决策事项

1. **是否因 `home_layout` 误调 `clearPendingImportFiles()` 触发 V12.4.1 热修**：
   - 该缺陷在 Dart 侧已确定性复现，且原生 `clearPendingImportFiles()` 确实不检查 `journalDir`；但是否满足“真机关键路径原件丢失”热修门禁，需结合阶段 0 真机核查由 Codex 统一裁定（在裁定前本线严守暂停功能开发纪律）。
2. **`libraryEpoch`（跨库隔离指纹）的生成归属**：
   - 建议复用或由 `AlbumLibraryStore` / `BackupArchiveController` 暴露一个本地不随覆盖升级变化、仅在“离线恢复/换机导入他库”时轮换的非敏感 UUID 标识，确认是否由同步/存储主线统一提供。
3. **原生 `importUrisDetailed` 新增可选参数签名冻结**：
   - 建议在 `couple_photo_prototype/media` 通道的 `importUrisDetailed` 保持方法名与既有参数完全向后兼容，仅新增可选键 `operationId`、`batchId`、`chunkIndex`、`attemptId`、`sourceIndices`、`exactSkipAlbumSha256s`（或原生受锁查询回调），并同步更新 `scripts/check_method_channels.py` 通道契约检查。
4. **精确跳过判定放原生单次受锁查询还是双向受控协商**：
   - 推荐阶段 2 实现时由原生在暂存阶段计算完 SHA-256 后，通过同步受控校验（或由 Dart 传入候选摘要 + 原生在 `storageGate` 下复核已有原件文件存在且未变更 + Dart 在 `libraryStore` 无变更前提下确认）落实，避免跨层 TOCTOU 竞争，同时禁止按 SHA-256 误删已有原件的共享缩略图。

### 5.3 长期项目记忆交接要点（供 Codex 汇总入 `MEMORY.md`）

- `MediaImportController.clearPendingImportFiles()` 目前只检查内存 `activeId` / `running`，不检查磁盘 `media_imports/*.json`；任何恢复异常处理分支若落入 `clearPendingImportFiles()`，都会绕过 `readPendingImportJournal` 的暂不可读保护。
- `MediaImportController.finish()` 在 `persistFinishJournal()` 失败时返回的 `{status: "failure", errorCode: "journal_write_failed", items: [含 record]}` 与 `MediaImportService._decodeResult` 第 1255 行（`status == failure && photos.isNotEmpty` 抛 `FormatException`）直接冲突，修改任一侧必须双向同步并补充通道契约测试。
- `MediaImportController.cleanupCommittedImportOnRecordFailure` 会按 `sha256` 驱逐缩略图缓存；未来实现同相册精确跳过副本回收时**绝不可复用该函数**，否则会误删同相册既有合法原件的共享缩略图。
- `ImportTriageStore.recordBatch` 对同 `id` 不同照片集合直接抛 `StateError`；任何按分片提交或失败重试新增照片都必须使用不可变分片/尝试 ID，再由报告层按 `batchId` 聚合。

---

## 6. 可复跑测试索引、实测记录与未验证项

### 6.1 本轮新增测试文件

1. `test/v125_import_coordinator_baseline_test.dart`：覆盖 `B-01`、`B-02`、`B-03`、`B-04a` (`3×100 → 39` 分片)、`B-04b` (`1×300 → 38` 分片)，包含 `BackgroundImportCoordinator` 真实状态机、`MediaImportService` 真实通道编解码与 `V124ImportTriageSheetBody` 报告可见性联动。
2. `test/v125_import_crash_points_baseline_test.dart`：覆盖 `C-01`（`BackgroundImportCoordinator` 与真实 `HomeShellPage` 恢复按钮两条路径）、`C-02`（零成功中断与 `C-02b` `journal_write_failed` 协议失配）、`C-03`（真实 `HomeShellPage` 日志暂不可读误清暂存与 `listPendingImports` 单条畸形阻断）、`C-04`（`saveImportedPhotos` 与协调器忽略确认失败）、`C-05`（`ImportTriageStore` 同 ID 幂等 vs 不同集合抛错）。

### 6.2 执行命令与实测结果（2026-12-20，合成样本离线模拟边界）

| 检查项 | 执行命令 | 结果 |
|---|---|---|
| 离线依赖解析 | `D:\Android\Flutter\bin\flutter.bat pub get --offline` | 依赖解析完成（`Got dependencies!`）；Windows 未开启 Developer Mode 导致插件 symlink 步骤返回 exit 1（未改动全局设置） |
| 新增 V12.5 导入基线测试 | `D:\Android\Flutter\bin\flutter.bat test --no-pub test/v125_import_coordinator_baseline_test.dart test/v125_import_crash_points_baseline_test.dart` | **13 通过 / 0 失败**（`coordinator`: 4，`crash_points`: 9） |
| 既有导入回归对照 | `D:\Android\Flutter\bin\flutter.bat test --no-pub test/v124_codex_import_test.dart test/v124_triage_acceptance_test.dart test/media_import_service_test.dart` | **21 通过 / 0 失败** |
| 新增测试静态分析 | `D:\Android\Flutter\bin\flutter.bat analyze --no-pub test/v125_import_coordinator_baseline_test.dart test/v125_import_crash_points_baseline_test.dart` | **0 问题**（`No issues found!`） |
| Android Gradle JVM 单测（受阻） | `gradle.bat :app:testDebugUnitTest --tests com.withyou.couple_photo_prototype.ImportJournalRecoveryGuardTest --no-daemon --offline "-Pkotlin.incremental=false" "-Dkotlin.compiler.execution.strategy=in-process"` | **未执行 / 受阻**：独立工作树缺少 gitignored `android/local.properties`（`android/settings.gradle.kts:5`），严守阶段 0 纪律未生成或修改构建配置 |

### 6.3 未验证项（严禁以模拟测试替代真机结论）

1. **Android 原生 JVM 单测**：因独立工作树无 `android/local.properties`（受规则约束未新增构建配置），`:app:testDebugUnitTest` 未在本工作树执行；原生 `MediaImportController.kt` 中 `pending()` 零成功删日志、`clearPendingImportFiles()` 磁盘删除与 `Os.rename` API 24/25 原子替换行为待在具备完整 Android 配置的环境与真机补验。
2. **真实双机与有数据升级证据**：5231 → 5232 有数据覆盖升级、3×100 真机选图与重启两次、进程 OS `SIGKILL` 真实崩溃点、磁盘写满（ENOSPC）、访客锁真实原生校验器、离线备份恢复/换机排除与 API 24–28 权限均为阶段 0 真机硬门禁待验证项，本轮仅完成导入侧自动化基线与技术契约。
