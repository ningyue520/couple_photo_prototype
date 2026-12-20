# 与你同框 V12.5 · 阶段 0 导入恢复安全契约（C-03 / C-03b 修复）

> 范围限定：本轮仅解决阶段 0 实证发现的 `C-03 / C-03b` 导入恢复与清理安全问题（以及关联的未确认即清理风险）。
> 明确排除：不改动 `C-02b` (`journal_write_failed`) 协议、不开发 V12.5 批次历史、不开发 SHA-256 精确跳过、不重构整体待整理逻辑、不改动同步/版本/签名/其他工作树与 `MEMORY.md`。

---

## 1. 根因回顾（为何不能只修 `catch`）

阶段 0 基线在 `b630887` 上复现并定位了三层叠加漏洞：

1. **Dart 自动恢复把异常与空列表混为“可一键清空”**（`lib/pages/home/home_layout.dart`）：
   - `_handleResumePendingImports` 捕获 `PlatformException` / `FormatException` 后将 `pendingBatches` 置空，未提前返回，直接落入 `unclaimedRecords.isEmpty` 分支并调用全局 `clearPendingImportFiles()` + `store.clearPendingImportFiles()`，还弹出“未完成的导入暂存已自动清理”。
   - 即使恢复成功或 `acknowledgeImport` 返回 `false`，旧代码也无条件调用全局 `clearPendingImportFiles()` 并清除首页横幅。
   - 用户显式关闭按钮（`home_pending_imports_dismiss_btn`）未校验图库冻结、活跃导入任务或磁盘未核实日志，直接 fire-and-forget 清空横幅并触发全局清理。
2. **原生 `pending()` 静默跳过不可读/未就绪日志，导致 Dart 无法区分“真干净”与“存在损坏日志”**（`MediaImportController.kt`）：
   - 当磁盘 `media_imports/*.json` 存在暂不可读或损坏日志时，`readPendingImportJournal` 虽将其 `id` 加入 `liveIds` 保护，但随后直接返回 `null` 从列表过滤掉；若磁盘只有这一份不可读日志，原生返回的列表为空 `[]`，Dart 端无法区分“真的无日志”还是“原生跳过了不可读/进行中日志”。
   - 若 `journalDir.listFiles()` 返回 `null`（目录暂不可读），旧代码退化为 `emptyList()`，同样伪装成空列表。
   - `listPendingImports()` 使用 `raw.map(_decodeResult)`，单条畸形会导致整个调用抛 `FormatException`，无法在保留未核实项的前提下安全隔离并恢复其他健康批次。
3. **原生全局清理未保护磁盘日志**（`MediaImportController.kt`）：
   - `clearPendingImportFiles()` 只将内存 `activeId` 与 `running` 放入 `liveIds`，**完全未检查磁盘 `media_imports/` 中尚存的 `.json` / `.tmp` 日志**；一旦被调用，会直接删掉暂不可读日志关联的 `.part`、`.motion.mp4` 乃至未提交的相机拍摄暂存 `capture.part.jpg`。

---

## 2. 最小跨层兼容契约（零新增 MethodChannel 方法）

复用既有通道 `couple_photo_prototype/media` 的 `listPendingImports`、`acknowledgeImport`、`getPendingImportFiles`、`clearPendingImportFiles`，**不修改 `MainActivity.kt` 注册表**，保持与 `scripts/check_method_channels.py` 100% 兼容。

### 2.1 原生 `listPendingImports` 响应信封与旧端兼容

原生 `MediaImportController.pending()` 返回结构化 Map 信封：

```json
{
  "batches": [
    {
      "operationId": "<uuid>",
      "status": "success | partial",
      "items": [ ... ]
    }
  ],
  "unreadableCount": 0,
  "inProgressCount": 0
}
```

- `batches`：所有可恢复的健康批次（单项结构与 5232 完全一致）。
- `unreadableCount`：本次扫描中读失败/损坏的 journal 数量（每个 `id` 均加入 `liveIds` 保护，绝不删文件）。
- `inProgressCount`：当前运行中（`running`）、未过期 `awaiting` 或非 `ready` 态保留的 journal 数量（每个 `id` 均加入 `liveIds` 保护）。
- **目录读失败**：若 `journalDir.exists()` 且 `journalDir.listFiles() == null`，原生直接抛出 `IOException`（经 `submit` 返回错误），严禁退化为空列表。

### 2.2 Dart 侧双 API 与旧协议降级规则（`MediaImportService`）

1. **保留既有 `Future<List<MediaImportResult>> listPendingImports()` 语义不变**：
   - 同时兼容新 Map 格式（读取 `batches`）与旧 List 格式；
   - 任何通道异常仍统一抛 `PlatformException(code: 'media_import_unavailable')`（不暴露底层路径消息）；
   - 任何畸形条目仍抛出 `FormatException`（不弱化既有测试 `test/media_import_service_test.dart` 的断言）。
2. **新增 `Future<PendingImportScanResult> listPendingImportsDetailed()`**（供安全恢复与显式清理使用）：
   - 逐条解码 `batches`：健康批次收入 `batches`，单条畸形不吞不崩而是累计 `malformedCount++`；
   - 通道异常或顶层载荷非法 → 返回 `readFailed = true, batches = const []`；
   - 旧版原生返回 `List` 时 → 标记 `legacyResponse = true`（无法证明旧原生未静默跳过不可读日志）；
   - 唯一允许判定“已核实磁盘无待恢复/未核实日志”的条件：
     `isVerifiedClean == !readFailed && !legacyResponse && malformedCount == 0 && unreadableCount == 0 && inProgressCount == 0 && batches.isEmpty`。

---

## 3. 语义矩阵与安全不变式

| 场景 | 自动恢复（`home_pending_imports_resume_btn`） | 用户显式清理（`home_pending_imports_dismiss_btn`） | 原生磁盘与文件行为 |
|---|---|---|---|
| **读取异常（`PlatformException` / 目录不可读 / 顶层格式错）** | 立即中止；**禁止**调用 `clearPendingImportFiles()`；保留首页横幅与磁盘证据；提示可稍后重试 | 拒绝清理；**禁止**调用 `clearPendingImportFiles()`；保留横幅并提示稍后重试 | 保留全部 journal、`.part`、`.motion.mp4`、`.capture.part.jpg` 与已提交原件 |
| **原生存在不可读日志（`unreadableCount > 0`）或单条畸形（`malformedCount > 0`）且无健康批次** | 立即中止；不清理、不收起横幅；提示存在暂不可读或异常记录已保留，可重试 | 拒绝清理；不调用 `clearPendingImportFiles()`；保留横幅并告知仍有未核实记录 | 不可读 journal 的 `id` 留在 `liveIds` 与 `protectedIds` 中，关联暂存严禁删除 |
| **混合批次（健康批次 + 不可读/畸形/进行中日志）** | 仅处理健康批次（入库并按 `opId` 逐个确认）；**禁止**调用全局清理；因存在未核实项，**必须保留**待恢复入口并提示仍有记录待核实/可重试 | 拒绝清理；保留横幅与未核实/待恢复记录 | 仅清理被成功 `acknowledge(opId)` 的该 `opId` 独占暂存；未核实/损坏/活跃项毫发无伤 |
| **确认返回 `false`（`acknowledgeImport(opId) == false`）** | 保留未完成状态与首页待恢复入口；**禁止**调用全局清理，**禁止**假称已清理；提示待确认可重试 | 拒绝清理（磁盘 journal 仍在） | 原生 `acknowledge` 失败时不删 journal，也不删该 `opId` 暂存 |
| **空列表 — 新原生 `isVerifiedClean == true`** | **不再自动调用全局 `clearPendingImportFiles()`**；改为复查 `getPendingImportFiles()`：若无残余则收起横幅，若仍有残余暂存则更新横幅留给用户核对 | 在图库已加载/未冻结/无活跃或排队后台导入前提下，允许调用受保护的 `clearPendingImportFiles()`；仅返回 `true` 后复查残余为空才收起横幅 | `clearPendingImportFiles()` 仍以 `storageGate` + `journalLock` 二次核实，只删无任何日志/活跃引用保护的孤儿暂存，保护活跃导入与活跃音频 `.audio.part`，绝不触碰 `.photo` 与已提交 `.motion.mp4`/音频 |
| **空列表 — 旧原生 `legacyResponse == true`** | 保守处理：无法证明旧原生未静默跳过损坏日志；**禁止**调用全局清理、保留横幅并提示未发现可自动恢复项可稍后重试 | 保守拒绝全局清理，保留横幅 | 无全局删除副作用 |
| **图库冻结 / 未加载 / 加载失败 / 有活跃后台导入** | 自动恢复在冻结或未就绪时中止并保留横幅；不入库、不确认、不清理 | 显式清理直接拒绝，保留横幅 | 保持原状 |

### 原生单次独占清理规则

- **`acknowledge(id)`**：仅当 `storageGate.withSharedAccess` + `journalLock` 下确认 `id` 合法、未处于活跃 `activeId`/`running`、日志存在且 `state == "ready"` 且 `journalFile(id).delete()` 成功后，才调用 `deleteTempFilesForOperation(id)` 清理**仅归属该 `id`** 的暂存文件（绝不触碰 `photosDir` 中的 `.photo` 与 `.motion.mp4` 正式原件，绝不触碰其他 `opId` 或音频临时文件）。
- **`clearPendingImportFiles()`**：
  1. 在 `storageGate.withSharedAccess` 下先扫描 `journalDir`（持有 `journalLock`）；若目录不可读（`listFiles() == null`）直接返回 `false` 中止清理；
  2. 将 `activeId`、`running` 与 `journalDir` 下**全部**现存 `.json` / `.tmp` 文件的 `nameWithoutExtension`（无论是否可读、无论 `state`）汇总为 `protectedIds`；
  3. 仅删除 `prefixId` 非空且 `prefixId !in protectedIds` 的非正式临时文件；`audioDir` 仅删除非活跃的 `*.audio.part`；**任何情况下绝不删除 `.photo`、已提交 `user_photos/*.motion.mp4` 或已提交音频**。

---

## 4. 失败用例与验证矩阵

### 4.1 Flutter 单元与 Widget 验证用例（`test/v125_import_crash_points_baseline_test.dart` 与 `test/v125_import_recovery_guard_test.dart`）

1. **不可读日志（`PlatformException`）后重试成功**：首次点击“继续”遇 `PlatformException` → `clearPendingImportFiles` 调用为 0、横幅保留；第二次日志恢复可读后再次点击“继续” → 成功入库并按 `opId` 确认、复查无残余后收起横幅。
2. **原生静默跳过保护（`unreadableCount > 0` / `inProgressCount > 0`）**：`batches` 为空但 `unreadableCount == 1` 或 `inProgressCount == 1` → 0 次全局清理、保留横幅。
3. **混合批次（健康 + 畸形，以及健康 + 原生不可读）**：健康批次入库并逐个 `acknowledgeImport`；`clearPendingImportFiles` 调用为 0；首页待恢复入口保留，不连带清掉未核实项。
4. **确认返回 `false`**：已入库场景与未入库恢复场景下 `acknowledgeImport` 返回 `false` → 0 次全局清理、保留首页待恢复入口、不谎称已清理。
5. **空批次（`isVerifiedClean`）**：新原生返回 `{batches: [], unreadableCount: 0, inProgressCount: 0}` → 自动恢复不调全局清理，仅在 `getPendingImportFiles()` 为空时收起横幅；若有残余则保留横幅。
6. **旧版原生兼容（`List` 协议）**：`listPendingImports` 返回旧格式空列表 `[]` 或混合列表 → `listPendingImports()` 保持旧契约（畸形仍抛 `FormatException`）；`listPendingImportsDetailed()` 标记 `legacyResponse == true`，空列表不触发全局清理且保留横幅，混合列表可安全隔离健康批次。
7. **用户显式清理（`home_pending_imports_dismiss_btn`）**：
   - 图库冻结、存在活跃后台导入、存在不可读/未核实/待恢复日志、或旧协议响应时 → 全部拒绝调用 `clearPendingImportFiles()` 并保留横幅；
   - 仅当非冻结、无活跃导入且 `isVerifiedClean == true` 时才调用 `clearPendingImportFiles()`，且仅在返回 `true` 且 `getPendingImportFiles()` 为空时收起横幅。

### 4.2 Android JVM 临时目录故障注入用例（`android/app/src/test/kotlin/com/withyou/couple_photo_prototype/V125ImportRecoveryGuardJvmTest.kt`）

1. **不可读/损坏 journal 保护**：临时目录中混放可读 `ready` journal、损坏/截断 JSON journal、以及无日志孤儿 `.part` 文件；验证 `collectProtectedOperationIdsFromJournalDir` 与 `clearUnprotectedPendingImportFiles`：
   - 保护损坏 journal 的 `.part`、`.capture.part.jpg`、`importTmpDir/*.motion.mp4`；
   - 保护可读未确认 journal 与活跃 `running` 操作的暂存；
   - 保护活跃音频 `*.audio.part` 与已提交 `.photo` / `user_photos/*.motion.mp4` / 已提交音频；
   - 仅删除无日志、非活跃的孤儿临时文件与非活跃孤儿 `.audio.part`。
2. **目录不可读故障注入**：模拟 `journalDir` 不可读（列表提供器返回 `null`）→ 清理逻辑立即失败返回 `false` 且 **0 文件被删除**。
3. **混合日志扫描计数**：验证纯扫描聚合 helper 准确区分 `batches`、`unreadableCount`、`inProgressCount`，并确保每个不可读与未就绪 `id` 均进入 `liveIds`。

---

## 5. R3 补充安全契约（基于 4955aaa 复核修订）

### 5.1 正常扫描零猜测性删除（`MediaImportController.pending` / `evaluateReadyImportJournal`）

1. **禁止在 `pending()` 正常扫描中执行不可逆的猜测性清理**：
   - 扫描阶段不再删除残留的 `media_imports/*.tmp`；若某个 `prefix` 仅有 `.tmp` 而无 `.json`，将其 `prefix` 纳入 `liveIds` 并按运行态计入 `inProgressCount` 或 `unreadableCount`，保留 `.tmp` 与同操作暂存文件。
   - `working` 状态恢复扫描：`photosDir.listFiles() == null`、任一候选 `.photo` 的 `recordForFile` 失败/返回 `null`、相机 `capture` 恢复失败、或缺乏明确 `"record"` 证据时，一律视为不确定态，**严禁删除 journal 或临时文件**，将其纳入 `liveIds` 并计入 `unreadableCount`。
   - 正常扫描末尾不再执行无排他保护的 `cleanupTempFilesInDir` / `cleanupOrphanAudioParts`；暂存回收仅发生在：(a) `acknowledge(id)` 明确删除已验证 `ready` 日志后仅清理该 `id` 独占暂存；(b) 受排他边界保护的 `clearPendingImportFiles()`。
2. **区分“已存在失败项”与“新发现的不可读/不可见原件或伴生视频”**：
   - `ready` 日志中原本就以 `errorCode`（`record == null`）落盘的失败项视为明确历史失败，正常透出；
   - 日志记录了 `"record"` 但此刻主图文件不可见，或 `mediaType == "motion_photo"` 且伴生视频路径缺失/不可见时：
     - **严禁把原件不可见改写为可整批确认的 `partial`（`missing_file`）**；
     - **严禁把缺伴生视频的实况照片静默永久降级为 `still`**；
     - **严禁在 `count == 0` 或不可见时删除日志与临时文件**；
     - 最小安全处理：**保留整个问题 `operationId` 批次**（不返回为可认领批次、纳入 `liveIds`、计入 `unreadableCount++`），同时继续正常返回并处理其他已确认安全的独立 `operationId` 批次。原件/伴生视频恢复可见后，再次扫描即可无损恢复。

### 5.2 冷启动扫描、暂存枚举失败与无伪造入口（`lib/main.dart`、`AlbumLibraryStore`、`MediaImportService`）

1. **冷启动扫描改用详细接口**：`lib/main.dart`（抽离可测试辅助 `scanPendingImportsForStartup`）改用 `listPendingImportsDetailed()` 与 `getPendingImportFilesDetailed()`，并通过 `AlbumLibraryStore.pendingImportBannerNotifier`（`PendingImportBannerState`，与现有 `pendingImportFilesNotifier` 双向兼容）驱动首页横幅。
2. **仅有损坏/不可读日志且无 `.part` 时保留真实重试入口**：当 `stagingFiles` 为空但 `unverifiedIssueCount > 0`、`scanFailed == true`、`recoverablePhotoCount > 0` 或 `inProgressCount > 0` 时，首页仍显示待恢复/重试横幅，**严禁伪造照片路径或数量**，如实展示未核实/暂不可读提示。
3. **`getPendingImportFilesDetailed()` 读取错误绝不当空列表**：
   - 原生 `getPendingImportFiles()` 在任意已存在目标目录 `listFiles() == null` 时抛 `IOException`；
   - Dart 侧返回 `PendingStagingFilesResult(files: const [], readFailed: true)`；
   - 无论自动恢复还是显式清理，只要 `readFailed == true` 就**严禁移除待恢复入口**。
4. **并发新导入保护**：启动扫描与首页恢复前后检查 `BackgroundImportCoordinator.instance.hasActiveOrQueuedWork` 并监听扫描期间是否启动新导入；后台导入进行中或扫描中途出现新导入时，严禁移除入口、确认或触发清理。

### 5.3 已入库确认门禁、操作 ID 一致性与 `acknowledge` 日志缺失语义

1. **已入库路径必须核实真实落盘与无冲突归属**（`home_layout.dart`）：
   - 进入确认前必须确认：`store.isLoaded && !store.loadFailed && !store.isStorageFrozen && !BackgroundImportCoordinator.instance.hasActiveOrQueuedWork`；
   - 若 `store.hasUnpersistedChanges` 或 `store.lastPersistenceErrorNotifier.value != null`（图库脏或上次写失败），先尝试落盘核验；若落盘后仍存在未落盘更改、冻结、加载失败或持久错误，**严禁确认任何日志**。
   - 若已入库路径在图库中绑定的稳定 ID 属于**不同的 `operationId`**（`import:<otherOpId>:*`），视为归属不明/冲突，不得确认。
2. **严格批次及照片操作 ID 一致性**：
   - 每个批次必须有非空 `batch.operationId`，且批次内每张照片的 `photo.operationId` 必须非空且与 `batch.operationId` 完全一致；
   - **禁止收集未经验证的嵌套 `photo.operationId` 去删除其他日志**；归属不一致的批次整体保留为未核实状态，仅允许对通过一致性校验且全部落盘的独立批次逐个调用 `acknowledgeImport(batchOpId)`。
3. **`acknowledge(id)` 对日志缺失/异常状态的精确行为**（`MediaImportController.kt`）：
   - `id` 无效或处于活跃 `activeId`/`running`：返回 `false`，不删任何文件；
   - `journalFile(id)` 存在且 `state == "ready"` 且 `delete()` 成功：返回 `true`，并在 `stagingBoundaryLock` 保护下仅清理该 `id` 独占的临时暂存文件（及该 `id` 的 `.tmp`）；
   - `journalFile(id)` 存在但不可读或 `state != "ready"` 或 `delete()` 失败：返回 `false`，不删任何文件；
   - `journalFile(id)` 不存在但 `$id.tmp` 存在：返回 `false`（状态不确定），不删任何文件；
   - `journalFile(id)` 与 `$id.tmp` 均不存在（日志早已缺失，无归属证明）：保持旧端幂等兼容返回 `true`，但**严禁调用 `deleteTempFilesForOperation(id)` 删除任何临时文件**。

### 5.4 原生清理排他边界与全局锁顺序证明（防 TOCTOU 竞态与死锁）

1. **竞态根因**：`storageGate.withSharedAccess` 允许多个共享访问者并发执行，如果 `clearPendingImportFiles()` 仅依赖早期快照 `protectedIds`，新导入在快照后注册并创建 `<opNew>.0.part` 会被误删。
2. **双重排他与代次复核方案**：
   - 在 `stateLock`（微秒级纯内存锁，永不做 IO）内维护单调递增的 `stagingActivityEpoch`：每当新导入在 `importUris` / `launch` / `enqueueImportWorker` 注册 `callbacks`/`activeId`/`running` 或状态变更时立即自增；
   - 引入轻量排他边界锁 `stagingBoundaryLock`：
     - `clearPendingImportFiles()` 全程持有 `stagingBoundaryLock`，若当前存在任何 `activeId != null || running.isNotEmpty() || callbacks.isNotEmpty()` 立即保守停清返回 `false`；
     - 在**删除每一个候选文件前**均实时复核 `stagingActivityEpoch` 未变更、无活跃导入且该 `prefixId` 无 `.json`/`.tmp` 日志；一旦检测到并发新导入活动立即中止停清返回 `false`；
     - `enqueueImportWorker` 在工作线程开始创建任何 `.part` 暂存文件前经过 `stagingBoundaryLock` 屏障，确保清理与新建暂存共享实际排他边界。
3. **全局锁顺序（严格偏序，零死锁）**：
   `storageGate (1)` → `mediaDeletionLock (2)` → `stagingBoundaryLock (3)` → `journalLock (4)` → `stateLock (5)`。
   主线程入口（`importUris` / `launch`）仅短暂获取最低层 `stateLock (5)`，永不反向获取高层 IO 锁，兼顾零死锁与零主线程 ANR。

### 5.5 R3 新增验证覆盖与边界说明

- **Android JVM 真实临时目录/故障注入**（`V125ImportRecoveryGuardJvmTest.kt`）：
  1. 不可见原件保留日志与暂存、原件恢复可见后重新扫描可无损恢复；
  2. 同批混合可用与暂不可见原件保留整批不降级、同时另一独立健康批次照常恢复；
  3. 实况照片缺伴生视频保留整批不静默降级为 `still`，伴生恢复可见后完整恢复实况；
  4. 已存在明确 `errorCode` 的 `partial` 日志仍可正常恢复（与新发现不可见原件严格区分）；
  5. 仅残留 `journalDir/<opId>.tmp` 时扫描不删除 `.tmp` 与同操作 `.part` 并计入 `unreadableCount`；
  6. `working` 扫描遇目录/候选不可读时不删日志与暂存；
  7. `acknowledge` 日志已缺失时不删任何临时文件、存在 `.tmp` 时返回 `false`、仅在删除已验证 `ready` 日志后才清理独占暂存；
  8. 并发竞态测试：快照后模拟新导入启动并新建 `.part`，验证共享排他边界/代次复核立即保守停清并保护新 `.part`（对比静态快照旧逻辑的误删行为）。
- **Flutter 行为与 Widget 验证**（`v125_import_recovery_guard_test.dart`）：
  1. 启动扫描（`scanPendingImportsForStartup`）：仅损坏日志无 `.part` 时暴露重试入口且不伪造路径/数量；扫描期间启动新导入不误清或误报；
  2. `getPendingImportFilesDetailed()` 读取错误时绝不将读失败当空列表移除待恢复入口；
  3. 脏图库（`hasUnpersistedChanges` 写盘失败）或持久化错误状态不得确认已入库日志；
  4. 批次与嵌套 `photo.operationId` 不一致时绝不用未验证嵌套 ID 删除其他日志，独立合法批次仍可处理；
  5. 后台导入进行中阻止恢复确认与显式清理，完成后可安全重试。

## 6. Codex 集成复核（以本节修正前文旧行为描述）

同一操作的 JSON 与 TMP 可能分别是先前版本和未完成替换的新版本。扫描将有 TMP 的操作整体保留，拒绝确认，其他独立操作仍可恢复。媒体孤儿巡检也保护 TMP 前缀，日志目录无法列举时中止。日志文件名与内部操作 ID 需要匹配。

已入库但待确认的日志即使没有暂存文件也应显示确认入口，不虚增照片数量。检测到本轮后台导入活动时不展示瞬时的在途数量。合入前 JVM 复现同名 TMP 被删除，Flutter 复现待确认入口缺失，两项修正后回归通过。

MuMu 2 API 32 带两张测试图片覆盖安装同版本 Debug。保留原有 ready 日志并注入同名空 TMP，重启后显示未核实，点继续仍保留两份日志。仅移除注入的测试文件，再次启动后出现待确认提示，点继续后日志与提示消失。两张原图的 SHA-256 与安装前一致，未见重复入库。该实验没有验证真实断电、并发的全部线程时序、正式签名升级或待整理信息重建。

集成工作树静态分析无问题，Flutter 1,486 项、JVM 98 项通过，Debug 构建成功。部分基线用例仅记录尚未修复的历史行为。C-01 待整理补建、旧选图入口的确认顺序和 C-02b 协议仍需专门处理。

---

## 7. 阶段 A 补充契约（C-01 统一提交、C-02b 协议修复、空闲重扫与并发交错）

### 7.1 C-01：统一提交顺序与防重复待整理重建

1. **所有导入与恢复入口遵循同一提交顺序**：
   - `目标图库真实附着并落盘 (addPhotosToAlbum + flushChanges + 核验 !hasUnpersistedChanges / 无持久化错误 / 归属无冲突)`
   - → `待整理幂等落盘 (ImportTriageStore.recordOperationChunk)`
   - → `严格校验 acknowledgeImport(opId) == true`
2. **不可变分片与防重复待整理**（`ImportTriageStore.recordOperationChunk`）：
   - 先读取既有 `import_triage_state.json`（读失败直接抛错并阻断确认）；
   - 过滤掉已在任意既有批次中登记（含已完成 `completed`）的照片 ID，避免恢复后把已完成照片重新复活为待整理；
   - 仅对尚未追踪的照片写入不可变操作分片 ID（`op_triage:<operationId>`；若该前缀已存在不同集合则分配不可变尝试 ID `op_triage:<operationId>:a<n>`），永不对同 ID 追加不同集合。
3. **旧日志缺目标归属保守策略**：
   - 首页恢复在图库仅有唯一相册且该相册属于共享层（`SpaceIsolationLayer.shared`）时，禁止静默自动转入，必须改由用户明确选择或新建本机相册；若用户选中的共享相册无有效共享写授权（未配对/撤权/未核验/冻结/加载失败），拒绝写入并保留日志与入口。
   - `home_creation.dart` 目标相册已移除时，禁止自动回退到首个相册（避免误转入共享相册）。
4. **收口绕过确认保护的入口**：
   - `saveImportedPhotos`（`album_action_sheets.dart`）：落盘核验后按每个合法 `opId` 写入待整理（生产详细存储模式或显式传入 `triageStore` 时强制执行），并严格检查每次 `acknowledgeImport(id) == true`；任一失败返回 `false`；
   - `BackgroundImportCoordinator`：等待并核验全部 `deferredAckOpIds` 的确认返回值，任一返回 `false` 标记 `persistenceFailed = true`（`ack_failed`）；
   - `showImportPhotosSheet` 与 `local_media_picker_page.dart`：改用 `listPendingImportsDetailed()` 并校验批次归属一致性与未入库记录，不再因单条畸形阻断或误领归属不明记录。

### 7.2 C-02b：`journal_write_failed` 保留已提交事实与恢复依据

1. **原生 `MediaImportController.finish`**：
   - `writeJournal` 写盘失败未完成 `Os.rename` 时清理本次写坏的半截临时文件，保护先前完好的 `working` 日志不被同名损坏 `.tmp` 阻塞；
   - 当 `persistFinishJournal()` 失败但 `items` 已包含成功提交的 `"record"` 时，保持真实 `"status"`（`"success"` 或 `"partial"`），附带 `"journalPersisted": false` 与 `"errorCode": "journal_write_failed"` 返回给 Dart，绝不将已提交照片伪装为空失败。
2. **Dart `MediaImportService._decodeResult` 与协调器**：
   - `MediaImportResult` 新增 `journalPersisted`（默认 `true`）与 `errorCode`（默认 `null`）；
   - `_decodeResult` 正常解码新格式，并向后兼容旧原生发出的 `{status: "failure", errorCode: "journal_write_failed", items: [含 record...]}`（仍拒绝其他非法 `failure + photos.isNotEmpty`）；
   - `BackgroundImportCoordinator` 遇到 `result.journalPersisted == false` 时，仍将 `result.photos` 落盘到目标相册，但标记 `persistenceFailed = true`（`journal_write_failed`）且**绝不确认该 `operationId`**，保留磁盘恢复依据。

### 7.3 启动扫描空闲重扫与真实多线程清理校验

1. **空闲后自动重扫**：`scanPendingImportsForStartup` 若在扫描前或扫描中途检测到后台导入活动（从而暂时抑制瞬时 `.part` 与 `inProgressCount`），自动注册一次性监听，在后台导入回到完全空闲态后重扫一次，确保被暂时抑制的旧待办及时恢复可见。
2. **真实多线程交错测试**：Android JVM 使用真实双线程 + `CountDownLatch` + `stagingBoundaryLock` / `journalLock` / `stateLock` 进行多轮并发交错压测，验证新导入启动与清理线程交错时零死锁、零误删新建 `.part` 且所有已提交原件完好。

