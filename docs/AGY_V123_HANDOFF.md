# 与你同框 V12.3｜反重力 UI 线开发交接报告（AGY_V123_HANDOFF）

2026-12-18 · 交接给用户与 Codex 合并验收

---

## 1. 分支、起点、各批提交与工作区状态

- **工作树目录**：`C:/Users/momo/.codex/worktrees/v123-antigravity/yunitongkuang`
- **当前分支**：`feat/v12.3-antigravity`（未执行 merge / rebase / push / 清理工作树 / 改版本号 / 改签名 / 装包）
- **共同起点**：`dd85f75`（父提交 V12.2 基线 `fe4ff10`）
- **各批提交记录（`dd85f75..HEAD`，不含本交接文档提交）**：
  1. `72d4914` — `docs: add V12.3 Antigravity UI plan and O-03 baseline`（规划文档与 O-03 基线复核）
  2. `9298dd1` — `feat(gallery): harden O-32 scrubber date bubble and O-29 stable photo return`（第三阶段批次 A：O-32、O-29）
  3. `22591a3` — `perf(viewer): settle-gated memory-budget precache, album scrub tier, and 5-loop release`（第三阶段批次 B：O-06、O-07、O-12）
  4. `7edda0f` — `fix(viewer): harden O-30 double-tap zoom and O-34 live first-frame gating`（第三阶段批次 C：O-30、O-34）
  5. `614be32` — `feat(sync): improve O-42/O-43 queue ETA, reconnect toast gate, and honest receipt`（第四阶段：O-42、O-43 及同步结果回执）
  6. `4d16194` — `feat(memories): add F-09 on-this-day postcard picker, personal note, and revocation guard`（第五阶段：F-09）
  7. 本提交 — `docs: add V12.3 Antigravity handoff report`（最终交接报告）
- **工作区状态**：提交本文件后工作区干净（`git status --short --branch` 无未跟踪/未暂存改动，`git diff --check` 零空白/行尾异常）。
- **边界自检**：零触碰 `android/`、`scripts/`、`lib/services/`、`lib/models/`、`pubspec.*`、`MEMORY.md` 与 `docs/V12_3*`。

---

## 2. 11 项任务完成情况总览

| 编号 | 归属阶段 | 完成状态 | 关键实现与核验说明 |
|---|---|---|---|
| **O-03** | 第一阶段 | **原有功能已验证（最终复测达标）** | 基线 `ThemeTypography` 124/176 (70.45%)、`AppMotion` 98/176 (55.68%)、`Semantics` 121/176 (68.75%)；全部新增 UI 完成后复测：`ThemeTypography` 124/176 (70.45%)、`AppMotion` 99/176 (56.25%)、`Semantics` 121/176 (68.75%)，零 `flutter/material.dart` / 裸 `MaterialPageRoute` / `showSnackBar`。 |
| **O-32** | 第三阶段 A | **已实现（组件回归通过，120Hz 真机手感待真机复核）** | `TimelinePeriodAggregator.resolveStrictYearMonth` 遵循拍摄地时区偏移且未知日期返回 `null` 不伪造；修复 `TimelineFastScrubber` 拖动首帧条件插入导致 `GestureDetector` 重建断触缺陷，保留未知日期组偏移并如实展示「未知日期」，相册网格接入 `TimelineFastScrubber`，覆盖空库/短列表/跨年/快速反向拖动/大字号 1.5x 与 320dp 窄屏。 |
| **O-29** | 第三阶段 A | **已实现（组件回归通过）** | `PhotoViewerPage._reconcileEntriesAfterMutation` 改为优先按稳定 `_lastActivePhotoId` 重锚定，删除/撤回时安全回退相邻幸存项并同步 `zoomHandle`；`AlbumPage._resolveSourceRect` 与 `HomeTimelineView._resolvePhotoRect` 校验目标仍在活跃列表且与视口相交，杜绝飞错照片或离屏黑洞；减弱动态下直回不留白洞。 |
| **O-06** | 第三阶段 B | **已实现（组件回归通过，万张真机迟帧率待真机实测）** | 复用既有 `PhotoWarmupService` 与 `PhotoImageProviders` 离散解码桶（零新增第二套缓存）；`AlbumPage` 网格补充高速甩滑上报与 120px 微缩降级、停稳 120ms 恢复清晰桶、`_AlbumLazyThumbProviderMap` 96 条上限裁剪；验证万张库仅懒挂载可见窗口子组件（<80）。 |
| **O-07** | 第三阶段 B | **已实现（组件回归通过，真机缩放帧率待真机复核）** | `PhotoViewerPage` 邻页预热改为滑动停稳防抖（160ms）+ `computeNeighborPrecacheBudget` 按 `ImageCache` 占用率与 `didHaveMemoryPressure` 阶梯降载（2 → 1 → 0），不扩大原图常驻范围；缩放主体包裹 `RepaintBoundary` 隔离无关重绘。 |
| **O-12** | 第三阶段 B | **已实现组件资源释放校验（真机 Dart/原生/总内存 5 轮增幅 ≤10% 待真机实测）** | 为 `_resolvedAspects` 增加 96 条上限裁剪、覆写 `didHaveMemoryPressure()`、`dispose()` 全面清理定时器/流订阅/控制器/Map；组件测试完成 100 张 × 5 轮（500 次切页）+ 低内存回调 + 销毁零泄漏回归。 |
| **O-30** | 第三阶段 C | **已实现（组件回归通过）** | 追踪确认 `extended_image` 双入口（外层 `GestureDetector` 与内层 `ExtendedImage.onDoubleTap`）均传全局坐标不做二次换算；新增 `clampDoubleTapFocalPoint` 夹紧靠边落点、再次双击 `reset()` 彻底归零偏移、切页/双指/长按立即取消双击弹簧动画并递增代次防串页。 |
| **O-34** | 第三阶段 C | **已实现（组件回归通过，真机音画同步待真机复核）** | 保留静态封面直到匹配 `textureId` 且当前照片一致的真实 `firstFrame` 事件到达，不以超时冒充首帧；切换或迟到 `prepare`/`play`/`firstFrame` 返回先 `pause` 再 `disposeTexture` 防串音防闪黑；静默循环失败最多单次重试防死循环；沿用 350ms 停稳静音预览与长按原声。 |
| **O-42** | 第四阶段 | **已实现 UI（对端回执待 Codex 联调）** | `SyncTransferQueuePresentation` 实现稳定速度窗口（≥3 稳定样本、已知字节总量、非离线才展示 ETA；波动/未知总量/断网隐藏时间）、剩余文件数量、零项/未知总量安全降级、部分失败保留成功项与「仅看失败」筛选并复用单条/全量重试入口。 |
| **O-43** | 第四阶段 | **已实现 UI（双机局域网重连与对端回执待联调/真机）** | 网络中断清晰说明「等待同一局域网恢复」并保留已有进度、绝不承诺锁屏常驻；`SyncReconnectToastGate` 实现断网 → 恢复传输单次边沿轻提示去重；无对端确认时如实标「本机发送完成 · 等待确认」并严格使用「个文件」，实现实况主图+动态组件联合确认判定逻辑待接入对端 ack。 |
| **F-09** | 第五阶段 | **已实现（F-02 外发清理与细粒度照片级实时授权待 Codex 对接）** | `HomeMemoriesCapsule` 与 `HomeMomentsTab` 过滤仅我隐藏照片、无回忆零空卡、单年直达明信片、多年份卡内横向选年；`showPostcardExportSheet` 增加可跳过寄语输入（占位 `那天最想记住的，是……` 绝不写入成品、不预填悄悄话、不自动发送）、双版式预览、键盘/大字号适配、切图/重开重置，编辑期照片移入回收站/隐藏/暗室/撤回立即清除旧预览并拦截导出，完整保留原保存/分享回调。 |

---

## 3. 修改文件清单与共享接口 / Codex 对接契约

### 修改与新增文件（共 24 个）
- **UI 页面与组件（16 个）**：
  - `lib/widgets/timeline_year_month_views.dart`
  - `lib/widgets/timeline_fast_scrubber.dart`
  - `lib/pages/home/home_timeline_view.dart`
  - `lib/pages/album_page.dart`
  - `lib/pages/photo_viewer_page.dart`
  - `lib/pages/photo_viewer/photo_viewer_part_01.dart`
  - `lib/pages/photo_viewer/photo_viewer_part_02.dart`
  - `lib/pages/photo_viewer/photo_viewer_part_06.dart`
  - `lib/widgets/sync_transfer_queue_sheet.dart`
  - `lib/pages/couple_sync_center_page.dart`
  - `lib/pages/home_shell_page.dart`
  - `lib/pages/home/home_creation.dart`
  - `lib/pages/home/home_gallery.dart`
  - `lib/pages/home/home_memories_capsule.dart`
  - `lib/pages/home/home_moments_tab.dart`
  - `lib/widgets/postcard_export_sheet.dart`
- **新增测试（5 个）**：
  - `test/v123_agy_phase3_a_test.dart`
  - `test/v123_agy_phase3_b_test.dart`
  - `test/v123_agy_phase3_c_test.dart`
  - `test/v123_agy_phase4_sync_test.dart`
  - `test/v123_agy_phase5_postcard_test.dart`
- **文档（3 个）**：
  - `docs/AGY_V123_PLAN.md`
  - `docs/AGY_V123_NOTES.md`
  - `docs/AGY_V123_HANDOFF.md`

### 涉及的共享接口与待 Codex 对接信号（详见 `docs/AGY_V123_NOTES.md`）
1. **同步对端确认回执（O-42 / O-43）**：
   - 调用点：`showSyncTransferQueueSheet(..., peerConfirmedItemKeys: ...)`、`SyncTransferQueuePresentation.summarizeReceipts(...)`。
   - 缺失信号：`SyncTransferQueueItem` 目前无 `peerAcknowledged` 字段，UI 已安全降级为「本机发送完成 · 等待确认」+「个文件」。
   - 最小复现/验证：`test/v123_agy_phase4_sync_test.dart`（含旧端无确认、有对端确认、实况仅主图确认但动态组件失败、实况双组件均确认 4 分支）。
2. **明信片外发细粒度实时授权 & F-02 元数据清理（F-09）**：
   - 调用点：`lib/widgets/postcard_export_sheet.dart`（完整保留既有 `savePostcardToGalleryDetailed` 与 `sharePostcard` 路径）。
   - 缺失信号：当前仅可针对 `sync://blob/` + `coupleSpaceStore.isOutboundSyncBlocked` 暂停外发；如 Codex 为本地共享副本新增照片级实时授权校验及 F-02 隐私去元数据副本流程，可直接衔接现有 `_isShareBlockedByMissingAuth()` 与导出回调。

---

## 4. 分析、测试结果与未执行硬件项目说明

### 已执行且全部通过的验证
| 检查项 | 命令 | 结果 |
|---|---|---|
| O-03 全站门禁与无障碍 | `flutter.bat test --no-pub test/v10_shell_unification_and_a11y_test.dart` | **12/12 PASS** |
| 全仓静态分析 | `flutter.bat analyze --no-pub` | **No issues found (0 error / 0 warning)** |
| 批次 A 新增测试（O-32/O-29） | `flutter.bat test --no-pub test/v123_agy_phase3_a_test.dart` | **5/5 PASS** |
| 批次 B 新增测试（O-06/O-07/O-12） | `flutter.bat test --no-pub test/v123_agy_phase3_b_test.dart` | **3/3 PASS** |
| 批次 C 新增测试（O-30/O-34） | `flutter.bat test --no-pub test/v123_agy_phase3_c_test.dart` | **3/3 PASS** |
| 第四阶段新增测试（O-42/O-43） | `flutter.bat test --no-pub test/v123_agy_phase4_sync_test.dart` | **4/4 PASS** |
| 第五阶段新增测试（F-09） | `flutter.bat test --no-pub test/v123_agy_phase5_postcard_test.dart` | **4/4 PASS** |
| 既有滚动条/分章回归 | `flutter.bat test --no-pub test/v90_m3_browse_and_chapters_test.dart test/v90_final_audit_regression_test.dart` | **17/17 PASS** |
| 既有 P-07 虚拟化回归 | `flutter.bat test --no-pub test/v12_m2_fluidity_and_memory_test.dart --plain-name "P-07"` | **4/4 PASS** |
| 既有望图/实况回归 | `flutter.bat test --no-pub test/v11_5_viewer_clean_and_favorite_test.dart test/v61_motion_photos_test.dart` | **22/22 PASS** |
| 既有同步中心回归 | `flutter.bat test --no-pub test/v11_9_sync_page_ux_simplification_test.dart` | **14/14 PASS** |
| 既有明信片/回忆胶囊回归 | `flutter.bat test --no-pub test/v5_postcard_export_test.dart test/v12_1_stage4_c08_postcard_print_test.dart test/v62_rituals_bgm_and_polish_test.dart` | **21/21 PASS** |
| 空白与行尾校验 | `git diff --check` | **0 issues** |

### 受限与未执行的硬件/环境项目（严禁以单测替代实机数据）
1. **Windows 符号链接限制**：`flutter.bat pub get --offline --enforce-lockfile` 完成了依赖解析并写入 `.dart_tool/package_config.json`，但在创建 Windows 插件 symlink 阶段因系统未启用 Developer Mode 返回退出码 1；按任务书未改动系统设置，`flutter test --no-pub` 与 `flutter analyze --no-pub` 均不受影响。
2. **真机 120 Hz 万张库性能采样（待真机实测）**：本工作环境未执行实机 Profile/Release 帧率采样与真机截图，以下指标须合并后在固定 120 Hz 实机（录屏与采样分开）补齐：
   - O-06 / O-07：120 Hz 万张库同滑动路径三轮采样，确认每轮迟帧率 ≤ 1%；
   - O-12：实机重复浏览 100 张照片五轮，采集第 1 轮稳定后至第 5 轮的 Dart Heap、Native Heap 与 Total PSS 内存，验证增幅 ≤ 10%；
   - O-30 / O-34：真机实测边缘双击缩放手势、350ms 停稳静音预览、长按原声与快速滑切零闪黑零串音；
   - 视觉截图与 TalkBack 读屏：真机核对亮/暗主题、普通与 1.5x 大字号、窄屏/横屏下的明信片编辑器与同步队列面板，以及 TalkBack 焦点顺序。

---

## 5. 合并注意事项、已知风险与双设备复验流程

### 合并注意事项与已知风险
1. **合并边界**：本分支只改了 UI 页面/组件与 `test/v123_agy_*`、`docs/AGY_V123_*`；合并时如 Codex 侧更新了 `SyncTransferQueueItem`（新增对端确认字段）或 `CoupleSpaceStore` 实时授权接口，请直接接入 `lib/widgets/sync_transfer_queue_sheet.dart` 的 `peerConfirmedItemKeys` 与 `lib/widgets/postcard_export_sheet.dart` 的 `_isShareBlockedByMissingAuth()`。
2. **O-03 阈值余量**：`ThemeTypography` 当前 124/176 (70.45%) 距离 70% 阈值余量较窄，合并后若 Codex 侧在 `lib/pages/` 或 `lib/widgets/` 新增文件，需复跑 `test/v10_shell_unification_and_a11y_test.dart`。
3. **明信片失效校验与合成单测**：`PostcardExportSheet` 仅当照片打开时已在 `libraryStore` 中追踪过、随后从公开相册消失，或明确进入回收站/隐藏/暗室路径时判定失效，从而兼容旧单测使用空 `AlbumLibraryStore` 构造独立 `LibraryPhotoEntry` 的写法；合并后真机全流程中照片均归属 `libraryStore`，可即时拦截撤回/删图/进暗室/隐藏。

### 两台真机复验流程清单
1. **双机局域网同步与断网恢复（O-42 / O-43）**：
   - 两台真机连同一 Wi-Fi 配对，发送混合批次（静态原图 + 实况照片 + 留声语音），核对队列面板显示「个文件」、剩余数量及速度稳定后的估算时间；
   - 传输中途断开 Wi-Fi，确认界面提示「等待同一局域网恢复」、保留已有进度、隐藏估算时间且不承诺锁屏常驻；
   - 恢复同一 Wi-Fi，确认恢复传输轻提示**仅弹出 1 次**而非随进度条连弹；
   - 制造部分失败（含实况动态组件失败），确认成功项保留、可切「仅看失败」并单条/全部重试成功；
   - 接入 Codex 对端确认后，复验旧端仅显示「本机发送完成 · 等待确认」、新端实况主图+动态组件双确认后计 1 张「已送达」。
2. **伴侣撤回/隐藏与 F-09 明信片（F-09 + F-02）**：
   - 设备 A 打开往年今日（多年份）切换年份进入明信片编辑器并输入一句话寄语，此时设备 B 撤回该共享照片或设备 A 设为仅我隐藏 -> 确认设备 A 明信片旧预览立即清除无闪现，保存与分享被禁用；
   - 正常导出并经 Codex F-02 链路外发，确认占位提示未写入成品、未预填悄悄话、收到的副本已清理元数据。
