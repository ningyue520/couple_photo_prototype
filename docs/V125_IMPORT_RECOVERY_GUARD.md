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

1. **不可读/损坏 journal 保护**：临时目录中混放可读 `ready` journal、损坏/截断 JSON journal、以及无日志孤儿 `.part` 文件；验证 `collectProtectedOperationIds` 与 `purgeUnprotectedPendingTempFiles`：
   - 保护损坏 journal 的 `.part`、`.capture.part.jpg`、`importTmpDir/*.motion.mp4`；
   - 保护可读未确认 journal 与活跃 `running` 操作的暂存；
   - 保护活跃音频 `*.audio.part` 与已提交 `.photo` / `user_photos/*.motion.mp4` / 已提交音频；
   - 仅删除无日志、非活跃的孤儿临时文件与非活跃孤儿 `.audio.part`。
2. **目录不可读故障注入**：模拟 `journalDir` 不可读（列表提供器返回 `null`）→ 清理逻辑立即失败返回 `false` 且 **0 文件被删除**。
3. **混合日志扫描计数**：验证纯扫描聚合 helper 准确区分 `batches`、`unreadableCount`、`inProgressCount`，并确保每个不可读与未就绪 `id` 均进入 `liveIds`。
