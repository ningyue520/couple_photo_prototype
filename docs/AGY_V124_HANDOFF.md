# 与你同框 V12.4｜Antigravity 第二轮严格返修最终交接单（f3490ac 历史记录）
> 后续修复和最终复测见 [V12.4 集成验收](V12_4_INTEGRATION.md)。下文的原始测试结论仅适用于交接当时。第 6 节截图已按集成版本校正。
> **最终交付判定**：**【部分交付，暂不合并】**
>
> 原因摘要：Antigravity 独占范围内的 A0–A8 正式入口与真实服务接入、3 个 P1 缺陷复现与修复、全套 V12.4 前端测试（28/28）、V12.4 Codex 服务测试与 V10/V11.9/V12.3 回归（65/65）、`flutter analyze --no-pub`（0 issues）以及 Android Debug APK 构建（`app-debug.apk`）均已验证通过；但仍存在三类未闭环项，故严格按 `04-V12.4-Antigravity-Strict-Rework.md` 判为 **部分交付，暂不合并**：
> 1. 两份既有旧回归测试（`test/v12_1_stage4_c05_test.dart`、`test/v12_m3_ux_simplification_test.dart`，不在 Antigravity 独占写入边界内）存在 **5 项失败**，源于老测试 `media` mock 未适配 H6 `checkPrivatePhotos`（返回 `Map`/`bool` 触发合法安全禁用）及 `F-04` 未调用 `space.load()` 且仅写入旧版无共享媒体记录的纯比心（被 H5 `FavoritePhotoQuery` 保守排除），需 Codex 联合复核与更新老测试夹具；
> 2. **无在线 Android 真机 / 第二台配对设备 / 模拟器**，真机安装启动、双机真机同步、真机 TalkBack 实操与同机硬件性能基准（T01–T07、T13 真机部分、T14–T17）均未执行；
> 3. **Codex 服务基线 `a50b45a` 存在已知接口边界**（H1 缺语音回执/旧端诊断/补传视频推送；H2 仅支持上传原图/缩略图恢复且无断点续传；H3 四个新分类无清理授权；H4 重试 URI 仅存内存且缺跳过/取消细分；H6 预检无失败原因细码），相关子项已严格安全降级并标注「阻塞」或「部分完成」。

---

## 1. 工作区、分支、基线与提交清单

### 1.1 工作目录与 Git 基线核验

```text
git rev-parse --show-toplevel -> C:/Users/momo/.codex/worktrees/v124-antigravity/yunitongkuang
git status -sb                -> ## feat/v12.4-antigravity (工作树干净，提交本文档前 HEAD = f65f0d6)
共同基线                      -> aef80b2 (feat/v12.3-codex)
集成使用的 Codex 服务 SHA     -> a50b45a (feat/v12.4-codex，合入提交 3a1fbd6)
上一轮受审提交                -> f91f8ba
本轮代码最新提交（文档前）    -> f65f0d6
```

### 1.2 `aef80b2..HEAD` 提交链路

| 提交 SHA | 归属 | 说明 |
|---|---|---|
| `8a55099` | Codex | Define V12.4 service boundaries and acceptance scenarios |
| `f91f8ba` | Antigravity (R1) | A0 基线盘点、契约缺口、4 组纯视图组件与固定样例截图 |
| `5a8b69d` | Codex | Verify durable photo delivery through scoped partner proofs (H1) |
| `e66b565` | Codex | Resolve mutual favorites from current shared photo identities (H5) |
| `c86cb3e` | Codex | Restore scoped photo upload intents and verify source bytes before retry (H2) |
| `999feea` | Codex | Track import triage, report storage categories and preflight private shares (H3/H4/H6) |
| `a50b45a` | Codex | Record V12.4 service integration APIs and verification limits |
| `3a1fbd6` | Antigravity (R2-S1) | 按 `docs/V12_4_HANDOFF.md` 无冲突合入 Codex 服务基线 `a50b45a` |
| `e45fcc3` | Antigravity (R2-S2) | P1-01/P1-02/P1-03 回归复现（修复前 3/3 失败）与彻底修复（修复后 3/3 通过） |
| `f6f0889` | Antigravity (R2-S3) | A1 真实回执、O-12 看图详情、A2 真实恢复上传接入同步中心与传输队列 |
| `18656a3` | Antigravity (R2-S4) | A3 真实 4 分类存储体检接入设置页 + A4 七大页面五轮进出资源释放验证 |
| `94af899` | Antigravity (R2-S5) | A5 导入整理与按天选取、A6 共同收藏、A7 隐私分享预检与明信片提示真实接入 |
| `f65f0d6` | Antigravity (R2-S6) | A8 真实页面多视口/旋转/无障碍语义实触发验证 + 修复全站 `GalleryBackButton` 无障碍点击缺陷 |
| 本次提交 | Antigravity (R2-S7) | 最终交接文档 `docs/AGY_V124_HANDOFF.md` |

### 1.3 相对 `f91f8ba` 的文件变更清单（前端改动与合入服务差异分列）

#### A. Antigravity 前端独占改动（`lib/pages/`、`lib/widgets/`、`test/v124_agy_*`、`docs/AGY_V124_*`）

| 文件 | 变更类型 | 关键代码位置与职责 | 提交 SHA |
|---|---|---|---|
| `lib/widgets/v124/v124_sync_receipt_panel.dart` | 修改 | P1-01 任务键+代次作用域取消确认（`_armedCancelTaskKey`、`_armedCancelScopeVersion`、`_cancelSubmitLocked`）；A1/A2 纯视图 | `e45fcc3` |
| `lib/widgets/v124/v124_live_sync_section.dart` | 新增 | A1/A2 真实业务容器，接入 `CoupleLibraryBridge` 消费 `photoDelivery`、`refreshPhotoDelivery`、`isRecoveredUpload`、`cancelRecoveredUpload`、`retryTransferQueueItem` | `f6f0889` |
| `lib/pages/couple_sync_center_page.dart` | 修改 | 手机单列 L3174、平板双栏 L3260 接入 `V124LiveSyncSection`；透传 `coupleLibraryBridge`（L45/58/2186） | `f6f0889` |
| `lib/widgets/sync_transfer_queue_sheet.dart` | 修改 | 透传 `coupleLibraryBridge`，展示真实恢复上传项「继续」与带稳定 `itemKey` 二次确认「取消」，用真实 `photoDelivery` 补充 `peerConfirmedItemKeys` | `f6f0889` |
| `lib/widgets/viewer_exif_darkroom_sheet.dart` | 修改 | O-12 单图详情：`_formatFileSize`（L454）对 `null`/<=0 显「大小未知」；新增 `viewer_exif_sync_delivery_card`（L541）展示本机原图/实况与真实 `photoDelivery` 状态 | `f6f0889` |
| `lib/pages/photo_viewer_page.dart`、`photo_viewer_part_02.dart`、`photo_viewer_part_06.dart`、`home_selection.dart`、`album_page.dart` | 修改 | 将真实 `coupleLibraryBridge` 从首页/相册透传至看图页及 O-12 单图详情 | `f6f0889` |
| `lib/widgets/v124/v124_storage_cleanup_panel.dart` | 修改 | 新增 `V124StorageCleanupViewData.fromStorageHealthReport` 真实映射 `StorageHealthReport` 4 个可空分类，区分 `null`（暂时无法统计）与 `0`（0 B），全部新分类只读禁清理 | `18656a3` |
| `lib/widgets/gallery_settings_sheet.dart` | 修改 | 存储体检弹窗 L1414 接入 `storage_audit_v124_categories_panel` 且保留原有残留清理；设置页 L2464 新增 A5 正式入口 `settings_v124_import_triage_tile` | `18656a3`、`94af899` |
| `lib/widgets/v124/v124_import_triage_panel.dart` | 修改 | P1-02 逐 ID 范围校验 `validateV124AssignPreview` + `V124AlbumAssignCommitRequest`；P1-03 严格分离 `failedCount` / `retryableCount` / `unknownOutcomeCount` | `e45fcc3` |
| `lib/widgets/v124/v124_import_triage_sheet.dart` | 新增 | A5 正式业务弹层，真实消费 `BackgroundImportCoordinator` 与 `ImportTriageStore`，真实执行 `libraryStore.movePhotos` + `flushChanges` + `setCompleted` / 撤销 | `94af899` |
| `lib/pages/home_shell_page.dart`、`lib/pages/home/home_layout.dart`、`lib/pages/album_page.dart` | 修改 | 首页顶部导入胶囊（`home_layout.dart` L370/407）与相册顶部导入胶囊（`album_page.dart` L3780）接入 `showV124ImportTriageSheet` | `94af899` |
| `lib/pages/home/home_timeline_view.dart` | 修改 | 多选态时间流日期头（L2561/2584）新增「全选当天 / 取消当天」按钮，严格受当前日期可见项范围约束 | `94af899` |
| `lib/widgets/memory_search_sheet.dart`、`lib/widgets/search/memory_search_catalog.dart` | 修改 | A6 真实接入 `FavoritePhotoQuery` 与 `V124MutualFavoritesBanner`（`memory_search_sheet.dart` L389–540/874–910/1215–1236），覆盖我喜欢的/我们都喜欢/加载/未配对/读取失败重试/离线历史/空态/直达制卡/撤销暗室解绑即时清空 | `94af899` |
| `lib/widgets/private_photo_share_choice.dart` | 修改 | A7 升级 `choosePrivatePhotoShare` 真实调用 `MediaImportService.instance.checkPrivatePhotos(filePaths, canPublish: ...)`；支持 1/50/51 张边界、`null` 或任一 `false` 禁用隐私分享、不臆测格式原因、不自动改发原图、撤权禁用全部外发 | `94af899` |
| `lib/pages/album_page.dart`（L5299）、`lib/pages/viewer/viewer_more_menu_builder.dart`（L83）、`lib/widgets/search/memory_search_batch_dock.dart`（L265） | 修改 | 三处照片分享正式入口全部透传实时 `filePaths`、`motionCount`、`canPublish` 核权回调 | `94af899` |
| `lib/widgets/postcard_export_sheet.dart` | 修改 | L1164 新增 `postcard_share_visibility_notice` 明确告知画面内可见文字不会被擦除、不自动附加原备注、系统分享后无法撤回 | `94af899` |
| `lib/widgets/gallery_back_button.dart` | 修改 | L84 补齐 `Semantics(onTap: resolvedTap)` 修复全站返回按钮在 `excludeSemantics: true` 下无法由无障碍语义双击触发的真实缺陷 | `f65f0d6` |
| `test/v124_agy_*.dart`（6 个文件） | 新增/修改 | A0 静态样例、P1 回归（3 项）、A1/A2 真实接线、A3/A4 真实存储与七页五轮释放、A5/A6/A7 真实集成、A8 真实页面多视口/无障碍实触发测试 | `e45fcc3`~`f65f0d6` |
| `docs/AGY_V124_live_screenshots/01~05*.png` | 新增 | 5 张真实业务接线截图（与 `docs/AGY_V124_screenshots/` 固定样例截图严格分目录存放） | `94af899`、`f65f0d6` |

#### B. 联合验证引入的 Codex 服务差异（原样合自 `feat/v12.4-codex @ a50b45a`，Antigravity 零修改）

通过提交 `3a1fbd6` 无冲突合入 Codex 已交接提交 `a50b45a`（含 `5a8b69d`、`e66b565`、`c86cb3e`、`999feea`），涉及 `android/`、`lib/services/`、`lib/models/`、`docs/V12_4_*.md`、`test/v124_codex_*.dart`、`test/v123_codex_*.dart`。此后 Antigravity 未触碰任何服务、模型、原生、构建配置、权限、契约或 `MEMORY.md` 文件。

---

## 2. 唯一交接验收总表（覆盖 A0–A8、审查问题 P0/P1/P2 与 T01–T18）

> 状态取值严格限定为：`已验证` / `已实现未验证` / `部分完成` / `阻塞` / `未开始`。同模块完成度不一致的子项已拆行列出。

| 编号与子项 | 状态 | 正式入口和操作步骤 | 代码位置与提交 SHA | 预期及实际结果 | 测试命令和证据路径 | 剩余问题与责任方 |
|---|---|---|---|---|---|---|
| **A0 · 基线盘点与静态样例**（含 **P0-01**、**P2-01**） | 已验证 | R1 仅交付原型（P0-01）与组件边界；本轮已在 A1–A8 逐项接通正式入口并区分「原有功能 / R1 原型 / R2 真实接线」；P2-01 已在 A4 实测七页五轮与 A8 实测 6 视口/语义动作，不再以源码搜索充当性能验证 | `docs/AGY_V124_PLAN.md`、`docs/AGY_V124_NOTES.md`、`test/v124_agy_a0_static_acceptance_test.dart`（`f91f8ba`、`e45fcc3`） | 预期：静态样例与真实接线彻底隔离；实际：A0 7/7 通过，6 张固定样例截图存于 `docs/AGY_V124_screenshots/`，5 张真实接线截图分存于 `docs/AGY_V124_live_screenshots/` | `flutter test --no-pub test/v124_agy_a0_static_acceptance_test.dart` → 7/7 PASS | 无 |
| **P1-01 · 取消错传输任务回归**（T06 / T18） | 已验证 | 同步中心/恢复卡片打开任务 A 取消确认 → 切 B / A→空→B / 撤权 / 权限代次变更 / 连点 → 验证旧确认失效且绝不取消 B；重新显式确认 B 后仅取消 B 一次 | `lib/widgets/v124/v124_sync_receipt_panel.dart`（`_armedCancelTaskKey` / `_armedCancelScopeVersion` / `_cancelSubmitLocked`），`e45fcc3` | **修复前失败复现**：`test/v124_agy_p1_regressions_test.dart` 命中 `v124_recovery_cancel_confirm_box` 在 A→空→B 后残留（exit 1）；**修复后**：B 被错取消 0 次，重确认 B 后 `cancelledTaskIds == ['task_B']`（仅 1 次） | `flutter test --no-pub test/v124_agy_p1_regressions_test.dart` → P1-01 PASS | 无 |
| **P1-02 · 共享归册范围不一致回归**（T10） | 已验证 | 选中 32 张（6 张隐藏），预览 26 张 → 确认拦截；另测同数量换图、切相册、变更共享对象、撤权 → 提交 0 次；明确切「仅可见 26 张」展示排除的 6 张并仅提交 26 ID；明确切「全部 32 张」重算预览后提交 32 ID | `lib/widgets/v124/v124_import_triage_panel.dart`（`validateV124AssignPreview`、`V124AlbumAssignCommitRequest`）、`lib/widgets/v124/v124_import_triage_sheet.dart`，`e45fcc3`、`94af899` | **修复前失败复现**：32/6/26 不一致仍触发提交 `commits == 1`（期望 `0`，exit 1）；**修复后**：不一致/换图/换相册/换共享对象/撤权提交均 0 次，明确范围后提交精确 `photoIds`、`targetAlbumId` 与 `shareTargetLabel` | `flutter test --no-pub test/v124_agy_p1_regressions_test.dart` + `test/v124_agy_a5_a6_a7_live_integration_test.dart` → PASS | 无 |
| **P1-03 · 导入失败重试数量错误回归**（T09） | 已验证 | 失败 5 张中仅 2 张可定位重试（含失效授权项）→ 另测 0 可重试、任务过期、进程重启、连点 → 仅展示「重试可定位的 2 张」并与「重新选择失效项」并列 | `lib/widgets/v124/v124_import_triage_panel.dart`、`lib/widgets/v124/v124_import_triage_sheet.dart`，`e45fcc3`、`94af899` | **修复前失败复现**：失效授权分支遮挡 `v124_import_retry_failed_btn`（Found 0，exit 1）；**修复后**：真实 `BackgroundImportCoordinator` 仅提交 2 个失败 URI、不重导成功项、不把未知结果计入跳过、0 可重试禁用提交 | `flutter test --no-pub test/v124_agy_p1_regressions_test.dart` + `test/v124_agy_a5_a6_a7_live_integration_test.dart` → PASS | 进程重启后不可重试属 H4 内存限制（见第 4 节） |
| **A1 · 同步回执（模拟接线部分）**（T01–T04 / T07 前端） | 已验证 | 首页 → 双人同步中心 → 查看 `V124LiveSyncSection` 共享相册汇总、点按展开单图、触发「核对保存状态」调 `bridge.refreshPhotoDelivery`；点击传输队列弹层核对已确认标记；看图页 → 更多 → 照片信息（O-12）查看本机原图/实况及 `photoDelivery` | `lib/widgets/v124/v124_live_sync_section.dart`、`lib/pages/couple_sync_center_page.dart`（L3174/3260）、`lib/widgets/sync_transfer_queue_sheet.dart`、`lib/widgets/viewer_exif_darkroom_sheet.dart`（L454/541），`f6f0889` | 预期/实际：按 canonical 去重计数（0/2 不伪造已保存）；缺实况不计入整张完成；`null` 响应不臆测旧版或空间不足；解绑/撤权立即清空旧相册名与详情；O-12 空文件大小显「大小未知」 | `flutter test --no-pub test/v124_agy_a1_a2_live_sync_test.dart`（3/3 PASS）；接线截图 `04_live_a1_a2_sync_center_receipts_and_recovery.png` | 双机真机互传未测（见下行）；H1 缺语音回执/旧端诊断/补传视频推送 |
| **A1 · 语音回执 / 补传视频 / 旧版诊断与双机真机**（T01–T04 / T07 完整） | 阻塞 | 需双机联机与 Codex H1 扩展接口（语音回执、显式旧端版本诊断、单独补传视频推送） | `lib/widgets/v124/v124_live_sync_section.dart`（安全隐藏无依据按钮） | 严格遵循 `docs/V12_4_HANDOFF.md` L11，不展示无后端依据的「补传视频」按钮与语音回执 | 见第 4 节 H1 缺口登记 | 缺 H1 能力（Codex）+ 缺两台真机与 5229 真机（测试环境） |
| **A2 · 恢复上传（模拟接线部分）**（T05 / T06 / T18 上传） | 已验证 | 进程重启后进入同步中心或传输队列弹层 → 消费 `transferQueueListenable` 与 `bridge.isRecoveredUpload` → 点「继续传输」（`retryTransferQueueItem`）或「取消剩余传输」+ 二次确认（`bridge.cancelRecoveredUpload`） | `lib/widgets/v124/v124_live_sync_section.dart`、`lib/widgets/sync_transfer_queue_sheet.dart`、`lib/pages/couple_sync_center_page.dart`，`f6f0889` | 预期/实际：明确提示「不保证从断点续传」；等待期禁用连点；取消二次确认后服务真实移除恢复记录；撤权/解绑立即清除旧缩略图与详情 | `flutter test --no-pub test/v124_agy_a1_a2_live_sync_test.dart` + `test/v124_agy_a8_live_pages_a11y_test.dart` → PASS；截图 `04_live_a1_a2_sync_center_receipts_and_recovery.png` | 实机杀进程双端验证未测（无真机）；下载/语音/实况恢复受限于 H2（见第 4 节） |
| **A3 · 存储分类展示与原有清理保留**（T08 展示部分） | 已验证 | 首页 → 设置中心 → 清理多余缓存与残留文件 → 调 `MediaImportService.runStorageHealthAudit` 读取 `StorageHealthReport` 4 个可空分类并展示 `V124StorageCleanupPanel` | `lib/widgets/v124/v124_storage_cleanup_panel.dart`、`lib/widgets/gallery_settings_sheet.dart`（L1414），`18656a3` | 预期/实际：已知字节格式化展示（512 MB/12 MB）、确认为空显示 `0 B`、未知 `null` 显示「暂时无法统计」；4 个新分类全部禁用清理（无新删除授权）；原有「一键清理残留文件」完整保留 | `flutter test --no-pub test/v124_agy_a3_storage_and_a4_lifecycle_test.dart` + `test/v124_agy_a8_live_pages_a11y_test.dart` → PASS；截图 `05_live_a3_storage_categories_sheet.png` | 无新分类清理与并发跳过执行能力（见第 4 节 H3 缺口，责任方 Codex） |
| **A3 · 分类清理执行与并发占用跳过**（T08 清理执行） | 阻塞 | 需 Codex 提供并发读保护下的分类清理接口与跳过/实释报告 | `lib/widgets/v124/v124_storage_cleanup_panel.dart`（全部新分类 `canClean: false`） | 严格遵守 `docs/V12_4_STORAGE.md`：无新删除授权时不开放分类清理入口、不虚报释放量 | `test/v124_agy_a3_storage_and_a4_lifecycle_test.dart` 断言禁用清理 PASS | 缺 H3 并发安全清理接口（Codex） |
| **A4 · 七大页面五轮进出资源释放检查**（T16 模拟部分） | 已验证 | 对首页、时间流、相册、看图器、拼图、日历/年度、平板相框 7 页面各连续执行 5 轮 push/pop 进出，观测 `_CountingAlbumLibraryStore`、`_CountingInteractionStore` 监听计数与 `SchedulerBinding.transientCallbackCount` | `test/v124_agy_a3_storage_and_a4_lifecycle_test.dart`，`18656a3` | 预期/实际：7 页面 5 轮退出后监听器增量全部归零（见第 3 节逐页读数表）、`transientCallbackCount == 0`、零 Timer/Ticker 残留、零异常；同时核对返回定位与长按多选；本轮未触发 O-01/02/03/04/07 条件性优化（无同机基准入选结论） | `flutter test --no-pub test/v124_agy_a3_storage_and_a4_lifecycle_test.dart` → 8/8 PASS | 同机硬件帧率/内存基准未测（无真机，T16 完整项未测）；条件性优化未入选故不计为已完成优化 |
| **A5 · 导入报告、失败重试、按天选取与整理归册**（T09 / T10） | 已验证 | ① 首页/相册顶部导入胶囊点击；② 设置页「导入报告与最近整理」进入 `showV124ImportTriageSheet`；③ 时间流多选态日期头点击「全选当天 / 取消当天」；消费 `BackgroundImportCoordinator` + `ImportTriageStore` | `lib/widgets/v124/v124_import_triage_sheet.dart`、`lib/pages/home/home_layout.dart`（L370/407）、`lib/pages/album_page.dart`（L3780）、`lib/widgets/gallery_settings_sheet.dart`（L2464）、`lib/pages/home/home_timeline_view.dart`（L2561），`94af899` | 预期/实际：分离总失败数与可重试数、仅提交可定位失败 URI；按天选取与筛选隐藏互斥清晰；归册前预览并核对共享影响，调用 `libraryStore.movePhotos` + `flushChanges` + `triageStore.setCompleted`；退出重进持久保留归册结果与待整理进度，支持撤销标记 | `flutter test --no-pub test/v124_agy_a5_a6_a7_live_integration_test.dart`（A5 PASS）；接线截图 `01_live_a5_import_triage_assign.png` | 进程重启后失败 URI 不可自动重试、无原生跳过/取消分类属 H4 边界（见第 4 节） |
| **A6 · 个人与共同心动筛选、看图与制卡**（T11 模拟部分） | 部分完成 | 首页 → 搜索弹层 → 点击「我喜欢的」或「我们都喜欢」胶囊 → 展示 `V124MutualFavoritesBanner` 与真实 `FavoritePhotoQuery.snapshot` 结果列表 → 看图 / 直达明信片制作 | `lib/widgets/memory_search_sheet.dart`（L389–540/874–910/1215–1236）、`lib/widgets/search/memory_search_catalog.dart`（L108–122），`94af899` | 预期/实际：新建集成测试全覆盖正常、未配对、加载、读取失败重试、空态、离线历史、取消收藏、转入暗室、解绑后旧图/数量/选中即时清空；**但旧测试 `test/v12_1_stage4_c05_test.dart` 的 `F-04 paired 双方比心` 失败**（老测试未 `space.load()` 且仅写入旧版无共享照片记录的纯比心，被 `FavoritePhotoQuery` 按 `docs/V12_4_FAVORITES.md` 保守排除） | `flutter test --no-pub test/v124_agy_a5_a6_a7_live_integration_test.dart`（A6 PASS）；截图 `02_live_a6_mutual_favorites_search.png`；老测试 `v12_1_stage4_c05_test.dart` F-04 FAIL | 需 Codex 复核 `v12_1_stage4_c05_test.dart` F-04 老测试夹具或确认是否保留旧版纯比心兼容；双机真机实时同步未测 |
| **A7 · 隐私分享预检与明信片提示**（T12 模拟部分） | 部分完成 | 相册多选分享（`album_page.dart` L5299）、看图页更多→分享（`viewer_more_menu_builder.dart` L83）、搜索批量分享（`memory_search_batch_dock.dart` L265）调 `choosePrivatePhotoShare`；明信片导出页（`postcard_export_sheet.dart` L1164）展示可见文字与不可撤回提示 | `lib/widgets/private_photo_share_choice.dart`、`lib/pages/album_page.dart`、`lib/pages/viewer/viewer_more_menu_builder.dart`、`lib/widgets/search/memory_search_batch_dock.dart`、`lib/widgets/postcard_export_sheet.dart`，`94af899` | 预期/实际：新建集成测试验证 1 张、50 张、51 张、混合不支持（`[true, false]`）、`null` 不可用、撤权（`canPublish == false`）、返回重选均正确禁用隐私分享且绝不自动改发原图、绝不臆测 ICC/HEIC 原因；**但 4 项既有旧分享测试失败**（`v12_1_stage4_c05_test.dart` 2 项 + `v12_m3_ux_simplification_test.dart` U-05/U-08），因其 mock 对 `checkPrivatePhotos` 返回 `Map`/`bool` 触发合法安全禁用 | `flutter test --no-pub test/v124_agy_a5_a6_a7_live_integration_test.dart`（A7 PASS）+ `test/v124_codex_share_preflight_test.dart` + `test/v123_codex_private_share_test.dart` PASS；截图 `03_live_a7_share_preflight_mixed_unsupported.png`；老测试 4 项 FAIL | 需 Codex 同步更新 4 项老测试的 `media` 通道 mock 以返回 `List<bool>`；真机接收端/HEIC/ICC 实测未测 |
| **A8 · 多视口/大字号/横竖屏/语义自动化**（T13 模拟部分） | 已验证 | 在真实 `CoupleSyncCenterPage`、`V124ImportTriageSheetBody`、`GallerySettingsSheet` 存储体检弹层上实测 `320×640 @ 1.5x/2.0x`、`390×844`、`840×900`、`844×390` 横屏、高对比、减少动画、长文件名、滚到底、旋转保留选中与目标，并用 `SemanticsOwner.performAction(tap)` 实触发继续、取消+二次确认、重试、返回 | `test/v124_agy_a8_live_pages_a11y_test.dart`、`lib/widgets/gallery_back_button.dart`（L84 修复全站返回按钮语义点击），`f65f0d6` | 预期/实际：全部 5 组视口零溢出、旋转不丢失选中与目标相册、语义动作实触发继续/取消/重试/返回全部通过；顺带发现并修复全站 `GalleryBackButton` 缺少 `Semantics(onTap:)` 的真缺陷 | `flutter test --no-pub test/v124_agy_a8_live_pages_a11y_test.dart` → 4/4 PASS | 真机 TalkBack 实操未测（见下行） |
| **A8 · 真机 TalkBack / Android 真机启动与 T14–T17 实机项** | 未开始 | 需在线 Android 真机 / 第二台设备 / 5229 安装包 | 无设备连接（`adb devices -l` 为空） | 已验证 Android Debug APK 可完整构建（`app-debug.apk`，exit 0）；但未在真机/模拟器安装启动，未执行真机 TalkBack、5229 覆盖升级、全量备份恢复隔离实测与同机硬件性能基准 | `flutter build apk --debug --no-pub` → exit 0；`adb devices -l` → 空 | 需真机环境与 Codex 集成阶段执行（环境限制 / Codex 集成复测） |

---

## 3. A4 七大页面五轮进出资源释放实测记录

- **观察方法**：在 `test/v124_agy_a3_storage_and_a4_lifecycle_test.dart` 中使用带精确加减计数的 `_CountingAlbumLibraryStore` 与 `_CountingInteractionStore` 挂载真实页面，对每页执行连续 5 轮 `Navigator.push` → `pumpAndSettle` → `Navigator.pop` → `pumpAndSettle`，逐轮核对退出后的监听器净增数、`SchedulerBinding.instance.transientCallbackCount` 及 `tester.takeException()`。
- **验证提交**：`18656a3`（并已在 `f65f0d6` 复测通过）。

| 页面 | 进入前监听基线（lib / mem） | 5 轮退出后监听增量（每轮逐轮） | 5 轮退出后 `transientCallbackCount` | 异常与额外交互核对 |
|---|---|---|---|---|
| 1. `HomeShellPage`（首页） | 0 / 0 | 0, 0, 0, 0, 0 | 0 | 未观察到监听数净增长 |
| 2. `HomeTimelineView`（时间流） | 0 / 0 | 0, 0, 0, 0, 0 | 0 | 快滑后核对监听基线 |
| 3. `AlbumPage`（相册内页） | 0 / 0 | 0, 0, 0, 0, 0 | 0 | 退出后核对监听基线，未断言返回定位 |
| 4. `PhotoViewerPage`（看图器） | 0 / 0 | 0, 0, 0, 0, 0 | 0 | 零异常、无残余动画回调 |
| 5. `EditorialCollageStudioPage`（拼图） | 0 / 0 | 0, 0, 0, 0, 0 | 0 | 未观察到残留帧回调 |
| 6. `FootprintAndAnnualPage`（日历/年度） | 0 / 0 | 0, 0, 0, 0, 0 | 0 | 未观察到残留帧回调 |
| 7. `TabletClockAlbumPage`（桌面相框） | 0 / 0 | 0, 0, 0, 0, 0 | 0 | 未观察到残留帧回调，未逐个计时器计数 |

> **说明**：此为 Flutter Widget 测试运行期资源释放验证（模拟环境通过），不能替代真机同机内存/帧率硬件读数（T16 真机基准仍记为未测）。O-01/O-02/O-03/O-04/O-07 均为条件性优化，当前无同机基准入选依据，故未改动 `lib/utils/timeline_virtual_index.dart` 等底层文件。

---

## 4. 仍存在的 Codex 服务接口缺口（H1–H6）

按 04 号文档第 4 节逐项登记：

| H 编号 | 触发场景 | 已查符号及实际返回值 | 缺少字段或能力 | 受阻功能 | 当前安全降级 | 负责方 | 解除阻塞后复测步骤 |
|---|---|---|---|---|---|---|---|
| **H1** | 同步中心核对回执与查看单图组件状态 | `CoupleLibraryBridge.refreshPhotoDelivery(photoIds)` 返回 `Map<String, PhotoDelivery>?`；`photoDelivery(id, peerId:)` 返回 `PhotoDelivery?`（仅 `originalAtMs`/`motionAtMs`/`requiresMotion`） | 缺语音回执时间戳、缺旧版对端显式能力诊断字段、缺单独补传实况视频推送接口、缺持久化批次清单 | 语音回执展示、精确区分旧版设备与超时、一键补传视频 | `null` 统一展示暂无法确认（不猜旧版或空间不足）；隐藏「补传视频」按钮与语音回执项 | Codex | 接口补充后接入 `V124LiveSyncSection` 并补齐单图缺视频补传与旧端诊断回归测试 |
| **H2** | 进程重启后恢复中断传输 | `CoupleLibraryBridge.isRecoveredUpload(key)`、`cancelRecoveredUpload(key)`、`transferQueueListenable` | 仅覆盖有有效摘要的缩略图/原图上传；不覆盖下载、语音、实况；无断点续传偏移恢复 | 下载/语音/实况中断恢复、从已传偏移续传 | 仅对 `isRecoveredUpload == true` 项显示恢复操作，文案明确「不保证从断点续传」 | Codex | 补充下载/语音/实况恢复模型后扩展队列恢复映射与取消二次确认回归 |
| **H3** | 设置页存储体检清理分类缓存 | `MediaImportService.runStorageHealthAudit()` 返回 `StorageHealthReport` 含 4 个可空分类字节字段，无分类清理方法 | 缺并发读保护下的分类清理接口、实际释放字节与占用跳过明细 | T08 分类清理执行与跳过重试 | 4 个新分类全部只读禁用清理，保留原有孤儿残留文件清理入口 | Codex | 提供分类清理与跳过报告接口后按需开启可清类别按钮并验收估算 vs 实释差异 |
| **H4** | 批量导入后重启重试失败项或查看跳过原因 | `BackgroundImportCoordinator.retryFailed` 仅内存保留本进程失败 URI；`MediaImportResult` 无跳过重复/取消/待处理区分 | 进程重启后可重试来源丢失；缺跳过/取消/待处理细分字段 | 跨进程重试失败项、精确展示跳过重复数量 | 进程重启或任务过期时 `canRetryTask=false` 禁用自动重试并引导重选；未知结果不计入跳过 | Codex | 若后续提供持久化待重试引用与跳过明细，接入 `V124ImportTriageSheetBody` 补齐测试 |
| **H6** | 混合照片隐私分享预检失败 | `MediaImportService.checkPrivatePhotos(paths, canPublish:)` 返回 `List<bool>?` | `false` 项不返回具体不支持原因（如 HEIC / 特殊 ICC / 损坏头） | 向用户指出具体某张图片不支持的确切原因 | 任一 `false` 或 `null` 一律禁用隐私分享、仅说明「包含暂不支持去除隐私信息的照片」且不猜测原因、不自动改发原图 | Codex | 如后续返回每项原因枚举，在 `private_photo_share_choice.dart` 中映射安全提示并保留禁用底线 |

---

## 5. 测试执行记录与 Android 构建证据（基于最终代码提交 `f65f0d6`）

工作目录：`C:\Users\momo\.codex\worktrees\v124-antigravity\yunitongkuang`
前端代码 SHA：`f65f0d6` ｜ 集成服务 SHA：`a50b45a`

| 检查项 | 完整命令 | 退出码 | 结果摘要 |
|---|---|---|---|
| Git 空白与状态检查 | `git diff --check` | `0` | 无空白/冲突标记错误 |
| Flutter 静态分析 | `D:\Android\Flutter\bin\flutter.bat analyze --no-pub` | `0` | `No issues found!` |
| 全部 V12.4 Antigravity 测试 | `D:\Android\Flutter\bin\flutter.bat test --no-pub test/v124_agy_a0_static_acceptance_test.dart test/v124_agy_p1_regressions_test.dart test/v124_agy_a1_a2_live_sync_test.dart test/v124_agy_a3_storage_and_a4_lifecycle_test.dart test/v124_agy_a5_a6_a7_live_integration_test.dart test/v124_agy_a8_live_pages_a11y_test.dart` | `0` | **28 passed, 0 failed, 0 skipped** |
| 全部 V12.4 Codex 服务测试 + V10/V11.9/V12.3 回归 | `D:\Android\Flutter\bin\flutter.bat test --no-pub test/v124_codex_favorites_test.dart test/v124_codex_import_test.dart test/v124_codex_share_preflight_test.dart test/v124_codex_storage_report_test.dart test/v123_codex_private_share_test.dart test/v123_agy_phase4_sync_test.dart test/v123_agy_phase5_postcard_test.dart test/v11_9_sync_page_ux_simplification_test.dart test/v10_viewer_theater_and_craft_test.dart test/v10_shell_unification_and_a11y_test.dart` | `0` | **65 passed, 0 failed, 0 skipped** |
| 既有 V12.0/V12.1 搜索与分享老测试 | `D:\Android\Flutter\bin\flutter.bat test --no-pub test/v12_1_stage4_c05_test.dart test/v12_m3_ux_simplification_test.dart` | **`1`** | **16 passed, 5 failed, 0 skipped**（详见下方失败归因） |
| Android 设备检测 | `adb devices -l` / `D:\Android\Flutter\bin\flutter.bat devices` | 0（无设备） | `adb devices` 为空；仅检测到 Windows 与 Chrome，无真机/模拟器 |
| Android Debug APK 构建 | `D:\Android\Flutter\bin\flutter.bat build apk --debug --no-pub` | `0` | 73.3s 构建成功：`build\app\outputs\flutter-apk\app-debug.apk`（因无设备未安装启动） |

### 5.1 既有老测试 5 项失败的精准归因（未篡改老测试，亦未放宽 H5/H6 安全底线）

1. **`test/v12_1_stage4_c05_test.dart:263`（1 项）** — `F-04 paired 双方比心 without typing selects only mutual photos and drops a withdrawn heart`：
   - 失败现象：`Found 0 widgets with key [<'search_result_a00'>]`。
   - 根因：老测试未调用 `await me.load()`（`me.isLoaded == false`）且仅通过旧版 `toggleDualHeart` 写入纯比心记录、未在 `mergeEngine.mediaRecords` 创建同相册共享照片记录。A6 按 `docs/V12_4_FAVORITES.md` 接入真实 `FavoritePhotoQuery` 后，保守排除了未加载及无共享记录的旧纯比心项。
2. **`test/v12_1_stage4_c05_test.dart:498`（2 项，390px/920px）** & **`test/v12_m3_ux_simplification_test.dart:754,1229`（2 项，U-05 看图页 / U-08 相册内页）**：
   - 失败现象：点击「隐私分享」未触发 `shareFile`/`shareFiles`（U-05 因分享弹层未关闭导致后续点「更多操作」被遮挡）。
   - 根因：两份老测试的 `couple_photo_prototype/media` mock 对未识别方法分别返回 `{'ok': true}`（Map）和 `true`（bool），未适配 V12.4 新增方法 `checkPrivatePhotos` 要求的 `List<bool>`。`MediaImportService.checkPrivatePhotos` 按规范返回 `null`，A7 按 H6 红线禁用「隐私分享」阻止外发。
   - 需 Codex 协同：在集成审查阶段统一更新两份老测试的测试夹具（不在 Antigravity 独占目录内），绝不放宽生产代码 H5/H6 安全校验。

---

## 6. 截图分类索引（严格区分固定样例 vs 真实业务接线）

### 6.1 真实业务接线验证截图（模拟环境 Widget 测试，真实 Store/Bridge/Coordinator 驱动）

目录：`docs/AGY_V124_live_screenshots/`（生成方式：`--dart-define=V124_CAPTURE_LIVE_SCREENSHOTS=1`）

| 文件名 | 对应模块与正式入口 | 视口 / 数据条件 | 展示内容与操作变化 |
|---|---|---|---|
| `01_live_a5_import_triage_assign.png` | A5 · `V124ImportTriageSheetBody`（设置页/导入胶囊入口） | `390×844`；真实 `BackgroundImportCoordinator`（2 成功、2 失败、1 可定位重试）+ 真实 `ImportTriageStore` | 展示「重试可定位的 1 张」与失败 2 张分离、按天全选后切「仅看实况」隐藏 1 张、选中目标相册生成排除 1 张隐藏项的归册影响预览 |
| `02_live_a6_mutual_favorites_search.png` | A6 · `MemorySearchSheet`（搜索入口） | `390×844`；真实 `FavoritePhotoQuery`（已配对、离线历史、含共享共同心动照片） | 展示「我喜欢的 / 我们都喜欢」切换横幅、离线历史状态与真实共同心动结果及制卡入口 |
| `03_live_a7_share_preflight_mixed_unsupported.png` | A7 · `choosePrivatePhotoShare`（分享确认弹层） | `390×844`；真实 `MediaImportService.checkPrivatePhotos` 返回 `[true, false]` | 展示 2 张含实况且混合不支持场景下「隐私分享」自动禁用、保留「原图显式选择」与「返回重选」，无臆测原因 |
| `04_live_a1_a2_sync_center_receipts_and_recovery.png` | A1/A2 · `CoupleSyncCenterPage`（同步中心） | `390×844`；真实 `CoupleLibraryBridge` 恢复持久化待上传原图任务 + 共享相册 | 展示同步中心内真实恢复上传提示条（明确不保证断点续传、继续/取消分开）与共享相册去重回执卡片（0/1 不伪造已保存） |
| `05_live_a3_storage_categories_sheet.png` | A3 · `GallerySettingsSheet` → 存储体检弹窗 | `390×844`；真实 `runStorageHealthAudit` 返回 640 MB / 0 B / `null` / 18 MB | 展示 4 个真实分类容量（区分 `0 B` 与「暂时无法统计」）、全部只读禁清理声明及保留的原有残留清理入口 |

### 6.2 固定测试样例截图（R1 静态原型，严禁充当正式业务证据）

目录：`docs/AGY_V124_screenshots/`（`f91f8ba`，由 `test/v124_agy_a0_static_acceptance_test.dart` 生成）：
- 01_a1_a2_sync_receipt_recovery_light.png、02_a3_storage_safe_cleanup_dark.png、03_a5_import_report_triage_light.png、04_a6_a7_mutual_and_share_preview_light.png、05_a8_narrow_320_2x_font_sync.png、06_a8_landscape_844_390_triage.png

---

## 7. 未验证项与交接后需 Codex 协同事项

1. **老测试夹具适配（阻塞全量回归全绿）**：请 Codex 复核并更新 `test/v12_1_stage4_c05_test.dart`（`F-04` 与 2 项分享 `media` mock）及 `test/v12_m3_ux_simplification_test.dart`（U-05/U-08 `media` mock），使老测试兼容 V12.4 H5/H6 契约。
2. **真机与双机联测（未测）**：在真机安装 `app-debug.apk`（及后续集成 Release 包），执行双机互传（T01–T04、T07）、杀进程恢复（T05/T06/T18）、真机接收端隐私副本核验（T12）、真机 TalkBack 实操（T13）、5229 覆盖升级（T14）、全量备份恢复（T15）、同机性能基准（T16）及单人未配对抓包/权限审计（T17）。
3. **H1–H4 / H6 底层能力评估**：如 V12.4 需开放 H3 分类清理执行、H1 语音回执/旧端诊断/补传视频推送或 H4 跨进程重试，由 Codex 先补充服务契约与实现后，再行二次接线与复测。
4. **长期经验候选（未写入 `MEMORY.md`）**：
   - 全站自定义按钮使用 `Semantics(excludeSemantics: true)` 时必须显式透传 `onTap:`，否则 TalkBack 与语义自动化无法双击触发（本轮已修复 `GalleryBackButton` 与全部 V12.4 按钮）；
   - Flutter 3.50 在 `reduceMotion == true` 时不可向 `AnimatedSize` 传 `Duration.zero`，需直接返回子组件避免 `performLayout` 断言失败。
