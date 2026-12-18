# 与你同框 V12.4 · Antigravity（反重力）前端开发计划（A0–A8）

2026-12-18 · 阶段 M0 / A0 启动基线 · 分支 `feat/v12.4-antigravity`

---

## 1. 基线核对与协作边界

- **合并基线**：`feat/v12.3-codex` @ `aef80b2`（QA 5229 源码 `f27d4fe`，合入后验证记录 `aef80b2`）。
- **独立工作区**：`C:/Users/momo/.codex/worktrees/v124-antigravity/yunitongkuang`，分支 `feat/v12.4-antigravity`（未修改主工作树、未改 `v123-*`、未变更版本号或依赖）。
- **工具链核对**：Flutter `3.50.1` / Dart `3.14.0`（`D:/Android/Flutter/bin/flutter.bat`），基线 `flutter analyze --no-pub` 通过（0 error / 0 warning）。
- **严格写入边界**：
  - 独占写入：`lib/pages/`、`lib/widgets/`、`test/v124_agy_*`、`docs/AGY_V124_*`。
  - 条件写入：仅当 O-02 经 Codex/真机实测正式入选且偏移契约确认后，才编辑 `lib/utils/timeline_virtual_index.dart`。
  - 严禁修改：`android/`、`lib/services/`、`lib/models/`、`lib/utils/`（O-02 外）、`scripts/`、`pubspec.*`、`MEMORY.md`、`docs/V12_4_CONTRACT.md`。
- **关键项目红线（核对自 `AGENTS.md` 与 `MEMORY.md`）**：
  1. 全站严禁引入 `package:flutter/material.dart`（统一 `package:material_ui/material_ui.dart`）、裸 `MaterialPageRoute` 或 `showSnackBar`；新增 UI 文件须使用 `ThemeTypography`、`AppMotion` 与 `Semantics`，守住 `test/v10_shell_unification_and_a11y_test.dart` 全站门禁。
  2. 隐私与授权红线：暗室与回收站物理隔离；解绑/撤权/转暗室/隐藏后立即清除旧缩略图、详情、过渡子视图与语义暴露；外发分享保留生成副本前与原生发布前**两次权限检查**，不支持格式失败关闭且绝不降级原图，明信片不自动附带原备注。
  3. 诚实展示红线：文件发送完成不等同于对端已保存；无对端回执时不伪造“对方已保存”；统计未知时不显示 `0 B`；接口未提供时不虚构正式运行数据。
  4. 零依赖/零后台常驻：不新增第三方依赖，不为续传引入常驻前台服务；测试中按 `MEMORY.md` 规范使用静态 PNG 夹具与 `tester.view.physicalSize` / `devicePixelRatio`。

---

## 2. 视觉规范与现有组件盘点

### 2.1 主题与设计令牌（以 V12.3 合并基线为唯一视觉依据）

| 维度 | 基准文件 | 关键令牌与约束 |
|---|---|---|
| 色彩与主题包 | `lib/theme/app_theme.dart`、`lib/theme/gallery_theme_pack.dart` | `AdaptivePhotoTheme`（`canvasBase`、`cardSurfaceBg`、`cardBorderColor`、`textPrimary`、`textSecondary`、`accent`、`onAccent`、`successColor`/`onSuccess`、`amberInk`、`roseInk`、`dangerColor`/`onDanger`、`dividerColor`），支持浅色晨光（`warmPaper`）与深色暗房（`eveningCinema`）及系统高对比度（`GalleryThemePack.highContrastEnabled`）。 |
| 排印标尺 | `lib/theme/theme_typography.dart` | 6 级标尺：`displayNumeralStyle`、`titleStyle`、`sectionHeadingStyle`、`bodyStyle`、`editorialCaptionStyle`、`numeralStyle` / `monoMetaStyle` / `metaStyle`；数字/日期/计数走 `WithYouMono` + `tabularFigures`，汉字自动回落无衬线。 |
| 动效与减弱动画 | `lib/theme/app_motion.dart` | `AppMotion.reduceMotionOf(context)`；`quickSwitch` (260ms)、`switchCurve` (`easeOutCubic`)、`reducedMotionFade` (120ms)；减少动态下关闭冗余过渡。 |
| 间距与触控 | `lib/theme/app_theme.dart`、`lib/theme/app_window_spec.dart` | `pageHorizontalPadding = 20.0`、`minTapTarget = 48.0`（紧凑图标 >= 44×44dp）、圆角读取 `theme.cardRadius` / `theme.controlPillRadius`。 |
| 统一壳层组件 | `lib/widgets/gallery_modal_sheet.dart`、`optical_surface_card.dart`、`spring_pressable.dart`、`glass_toast.dart` | 弹层复用 `showGalleryModalSheet` / `GalleryActionDialog` / `GalleryModalActionRow`（自动适配手机底栏、平板居中弹窗、平板右侧抽屉）；卡片复用 `OpticalSurfaceCard`；触控复用 `SpringPressable`。 |

### 2.2 现有入口、页面与交互状态盘点

| 任务 | 现有入口与核心文件 | 当前已具备能力 | V12.4 需补齐的前端页面与状态 |
|---|---|---|---|
| **A0 · M0** | `home_shell_page.dart`、`home_header_bar.dart`、`couple_sync_center_page.dart`、`viewer_exif_darkroom_sheet.dart`、`private_photo_share_choice.dart` | 顶部双人状态胶囊、同步中心页、队列弹层、看图 EXIF 面板、基础分享弹窗 | 盘点入口与全态映射；提供固定数据静态界面组件与正常/空/加载/失败/撤权验收样例及多视口截图。 |
| **A1 · M1** | `lib/pages/couple_sync_center_page.dart`、`lib/widgets/sync_transfer_queue_sheet.dart`、`lib/widgets/viewer_exif_darkroom_sheet.dart` | 文件级传输进度、稳定速度 ETA、断网重连单次轻提示、`SyncPhotoDeliveryReceiptSummary` 预留 `peerConfirmedItemKeys` | 同步中心首屏直显连接状态、批次照片汇总与下一步操作；按「相册 → 单张照片 → 原图/实况/留声组件」逐级展开；字节进度下沉到文件详情；单图详情补本机原图/实况/发送确认状态（未知大小不显示为零）；区分 7 种同步事实状态（含等待对方下载、旧端不支持确认、对方空间不足、撤权清除）。 |
| **A2 · M1** | `lib/pages/couple_sync_center_page.dart`、`lib/widgets/sync_transfer_queue_sheet.dart` | `LanPersistentResumeStore` 底层偏移记录、单条/全量重试 | 中断恢复提示条与详情（「上次还有 N 张未完成」）；清晰区分「继续传输」与「重新发送（从头开始）」；取消确认说明「停止后续传输，已发送的内容不会被收回」；等待结果时禁用连点；撤权/解绑后彻底移除旧缩略图、旧标题与详情。 |
| **A3 · M2** | `lib/widgets/gallery_settings_sheet.dart`（存储体检弹窗）、`lib/widgets/settings/settings_storage_slim_sheet.dart` | 5 舱占用条、残留文件一键清理、重复原图合并与排行 | 将空间项明确分为「可安全清理（可重建缩略图 / 无任务引用失效临时片段）」与「受保护范围（本地原件与留声、已下载共享原图、固定保留、活动传输、回收站、暗室、未知归属）」；未知字节显示「暂时无法统计」且禁用清理；清理后展示实际释放量、跳过数（附占用原因）与失败数及重试。 |
| **A4 · M2** | `home_shell_page.dart`、`home_timeline_view.dart`、`album_page.dart`、`photo_viewer_page.dart`、`editorial_collage_studio_page.dart`、`footprint_and_annual_page.dart`、`tablet_clock_album_page.dart` | 隐藏 Tab 已用 `KeepAliveTabStage` + `TickerMode`；看图页已有 V12.3 5 轮释放校验 | 盘点 7 大高频页面 `Timer` / `StreamSubscription` / `AnimationController` / `addListener` 释出路径（O-08）；仅在 Codex 基准报告选定 O-01/O-02/O-03/O-04/O-07 时实现对应视图侧改动并回归返回定位、快滑与长按。 |
| **A5 · M3** | `lib/pages/local_media_picker_page.dart`、`lib/pages/quick_triage_page.dart`、`lib/widgets/grid_drag_select_controller.dart`、`lib/pages/home/home_timeline_view.dart`、`lib/pages/album_page.dart`、`lib/widgets/floating_import_progress_pill.dart` | 选图上限提示、后台导入胶囊、快速挑图滑卡、网格拖选、相册内「全选当天」 | 导入结果报告卡（已导入/已跳过/失败/重复候选待确认数量守恒）；失败项原因清单与单批只重试失败项/授权过期重选；「整理这次导入 / 继续整理这次导入」入口（按拍摄日期分组、标记完成/撤销、断点续整、仅收录上线后新导入）；日期组全选/取消全选与切换筛选时保留选中数并提示不可见项；归入共享相册前影响预览与批改日期首尾样例预览。 |
| **A6 · M3** | `lib/widgets/memory_search_sheet.dart`、`lib/widgets/search/memory_search_catalog.dart`、`lib/widgets/postcard_export_sheet.dart` | 搜索页已有「双方比心」胶囊（`onlyMutualHeart`）和「精选」（`onlyFeatured`） | 在现有筛选内明确区分「我喜欢的 / 我们都喜欢」；复用现有结果网格、看图器与明信片制作入口（不新增一级导航）；完整覆盖未配对、零共同心动、离线历史（标明最近同步时间）、共同数据读取失败、撤销/暗室/解绑实时重算。 |
| **A7 · M3** | `lib/widgets/private_photo_share_choice.dart`、`lib/pages/album_page.dart`、`lib/pages/viewer/viewer_more_menu_builder.dart`、`lib/widgets/search/memory_search_batch_dock.dart`、`lib/widgets/postcard_export_sheet.dart` | 基础 `AlertDialog` 二选一、双次 `PhotoShareSnapshot.stillAllowed` 检查、明信片不自动带原备注 | 升级分享确认预览：展示选中张数、支持隐私副本数、不支持数（HEIC/ICC/损坏等）；支持项明示清除的元数据类型、「隐私副本只分享静图（移除动态片段）」及「画面中车牌与人脸仍可见」；不支持或混合含不支持时禁用对应保护外发并允许「返回重选」；原图需显式单独选择且不记忆为默认；明信片预览强化最终画面文字可见提示。 |
| **A8 · 全程** | 全部 V12.4 改动页面与组件 | `v10_shell_unification_and_a11y_test.dart` 基础门禁 | 全程覆盖 `320×640`（1.5x / 2.0x 字号）、`390×844` 手机、`840×900` 宽屏、`844×390` 横屏、高对比度、减少动画、语义动作实触发（继续/取消/重试/返回/分享）及撤权防泄露测试。 |

---

## 3. 分阶段开发计划与独立提交节奏

1. **阶段 M0 / A0（当前阶段）**：
   - 建立 `feat/v12.4-antigravity` 工作区与 `docs/AGY_V124_PLAN.md`、`docs/AGY_V124_NOTES.md`。
   - 构建**零假数据、纯展示视图层**的 V12.4 静态验收组件（`lib/widgets/v124/`）：覆盖 H1 同步与回执卡、H2 中断恢复与取消确认卡、H3 空间分类清理视图、H4 导入报告与待整理批次视图、H5 我们都喜欢筛选与状态卡、H6 分享结果预览确认视图。
   - 在 `test/v124_agy_a0_static_acceptance_test.dart` 中使用任务书固定样例数据（99/100 缺实况视频、旧端 100% 无法确认、280/15/5 导入报告、320 MB 清理估算、未配对/空库/加载/读取失败/撤权等）进行组件交互测试、A8 多视口大字号横屏无障碍测试，并渲染真实 PNG 静态界面验收截图到 `docs/AGY_V124_screenshots/`。
   - **独立提交 1**：`docs(v12.4): add A0 plan, contract gaps, static UI components, and acceptance screenshots`。
2. **阶段 M1 / A1 + A2（待 Codex 提交 `docs/V12_4_CONTRACT.md` 与 H1/H2 契约后接入；未就绪前不阻塞 A4/A8 准备）**：
   - 将 A1 同步分层卡片、单图详情状态、A2 恢复条与防连点取消确认正式接入 `CoupleSyncCenterPage`、`SyncTransferQueueSheet`、`ViewerExifDarkroomSheet`。
   - 补齐 `test/v124_agy_a1_a2_sync_recovery_test.dart`（覆盖 T01–T07、T18）。
   - **独立提交 2**：`feat(sync): wire V12.4 A1 receipt hierarchy and A2 interrupted queue recovery UI`。
3. **阶段 M2 / A3 + A4**：
   - 接入 H3 空间分类统计与安全清理结果到设置页存储体检与 `SettingsStorageSlimSheet`（T08）。
   - 执行 A4（O-08）7 页面生命周期泄漏排查与 5 轮进出回归测试；若 Codex M0 基准选中 O-01/O-02/O-03/O-04/O-07，仅实施入选的视图层配合（T16）。
   - **独立提交 3**：`feat(storage): add V12.4 A3 safe cleanup UI and A4 page lifecycle hardening`。
4. **阶段 M3 / A5 + A6 + A7**：
   - A5：接入 H4 导入结果报告、失败重试、最近导入待整理批次、按天全选/取消与归册影响预览（T09、T10）。
   - A6：在 `MemorySearchSheet` 落地「我喜欢的 / 我们都喜欢」筛选、空态/离线/读取失败与直达明信片制卡（T11）。
   - A7：升级 `choosePrivatePhotoShare` 为完整的 H6 分享结果预览确认弹层，并核验全部 3 个照片分享入口与明信片双次授权路径（T12）。
   - **独立提交 4**：`feat(organize): wire V12.4 A5 import triage, A6 mutual favorites, and A7 share preview`。
5. **阶段 M4 / A8 全面收口与交接**：
   - 补齐所有改动页面的 T13 矩阵（320×640 @ 1.5x/2.0x、840×900、横屏、高对比度、减少动画、语义动作实测）与撤权防泄露复核。
   - 生成最终交接文档 `docs/AGY_V124_HANDOFF.md`（附真实接线前后截图、测试报告、提交清单、未测真机项清单）。
   - **独立提交 5**：`docs(v12.4): add A8 accessibility verification and Antigravity handoff`。

---

## 4. 性能任务触发门槛（严守实测驱动）

- **O-01（首屏阻塞）**：仅当 M0 基准证实首屏被非必要工作阻塞时调整首屏占位，并确保配对和权限未加载时保守隐藏旧照片。
- **O-02（跨天扁平布局）**：仅当 10,000 张集中 vs 跨 2,000 天布局耗时证实随分组增长时试验减少布局节点；替换前与 Codex 冻结 `lib/utils/timeline_virtual_index.dart` 偏移契约，完整回归跨日标题、月份跳转、拖选滚屏、列数变化、空日期与旋转后中心照片。
- **O-03（离屏取消）**：仅入选后向 Codex 提供卡片可见/离屏回调，共享请求取消权归 Codex。
- **O-04（看图解码分级）**：仅入选后处理缩略图 → 适屏图切换、双击缩放与旧页释放，绝不回收当前在看照片。
- **O-07（滚动避让同步）**：仅入选后补充手势中断、页面退出和切后台的交互忙碌信号释放。
- **O-08（核心必做）**：本版必做 7 页面重进、监听/定时器/动画控制器/纹理释放核查。
