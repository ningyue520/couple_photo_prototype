# 与你同框 V12.3｜反重力 UI 线开发计划（AGY_V123_PLAN）

- 分支：`feat/v12.3-antigravity`
- 共同起点：`dd85f75`（父提交 V12.2 基线 `fe4ff10`）
- 环境：`Flutter 3.50.1` / `Dart 3.14.0`（`D:/Android/Flutter/bin`）
- 初始化备注：`flutter.bat pub get --offline --enforce-lockfile` 已完成依赖解析并生成 `.dart_tool/package_config.json`，随后因 Windows 未开启 Developer Mode 触发插件 symlink 限制退出码 1；按任务书要求不擅改系统设置，`flutter.bat test --no-pub` 与 `flutter.bat analyze --no-pub` 可正常运行。

---

## 一、第一阶段：O-03 设计规范复核

### 现有统计规则与基线结果
统计脚本来源：`test/v10_shell_unification_and_a11y_test.dart` Group 1（全站静态门禁与设计大一统扫描），统计范围为 `lib/` 下路径包含 `/pages/` 或 `/widgets/` 的所有 `.dart` 文件：

| 指标 | 分子 / 分母 | 实测覆盖率 | 目标阈值 | 状态 |
|---|---|---|---|---|
| 零 `package:flutter/material.dart` | 0 违规 | 100% 达标 | 0 | 已达标 |
| 零裸 `MaterialPageRoute` | 0 违规 | 100% 达标 | 0 | 已达标 |
| 零 `showSnackBar(` | 0 违规 | 100% 达标 | 0 | 已达标 |
| `ThemeTypography` 排版覆盖 | 124 / 176 | 70.45% | ≥ 70.00% | 已达标（余量仅 +0.45%） |
| `AppMotion` 动效覆盖 | 98 / 176 | 55.68% | ≥ 55.00% | 已达标（余量仅 +0.68%） |
| `Semantics(` / `tooltip:` 语义覆盖 | 121 / 176 | 68.75% | ≥ 60.00% | 已达标 |

- 验证证据：`flutter.bat test --no-pub test/v10_shell_unification_and_a11y_test.dart`（12/12 全部通过）。
- 执行约束：O-03 基线已全部达标，不做无意义凑数改动；后续若新增 UI 文件，必须自然使用现有 `ThemeTypography`、`AppMotion` 与 `Semantics`，并在全部界面完成后复跑 `v10_shell_unification_and_a11y_test.dart` 确认继续全面达标。

---

## 二、视觉与设计依据

沿用 V12.2 既有视觉与交互体系：
- 主题与色彩：`AdaptivePhotoTheme`、`GalleryThemePack`（支持亮/暗主题与高对比度）。
- 排版与动效：`ThemeTypography`、`AppTheme`、`AppMotion`（包含 `AppMotion.reduceMotionOf(context)` 减弱动态适配）。
- 通用容器与反馈：`OpticalSurfaceCard`、`GalleryModalSheet`、`SpringPressable`、`GlassToast`、`GalleryPageRoute`、`PhotoZoomRoute`。
- 适配维度：普通字号与 1.3x–1.5x 大字号、亮/暗主题、320dp–360dp 窄屏、平板横屏、TalkBack 语义标签与动作、系统减弱动态。

---

## 三、各阶段任务现状、缺口分析、涉及文件与验收规划

### 第三阶段｜批次 A：快速找图与返格（O-32、O-29）

#### O-32 快速拖动滚动条年月气泡
- **现有行为**：
  - `lib/pages/home/home_timeline_view.dart` 与 `lib/widgets/timeline_fast_scrubber.dart` 已在“全部照片”按日时间流提供右侧 `TimelineFastScrubber` 和拖动年月胶囊。
  - `lib/pages/album_page.dart` 的网格模式尚未接入快速找图滚动条与年月气泡。
- **待核查与用户问题**：
  1. `TimelineFastScrubber` 当前 `minPhotoThreshold = 24`，短列表但可滚动场景（或相册详情网格）缺乏统一安全的年月提示行为；同时要确保空库、不可滚动短列表不误显，拖动结束后准确隐藏，不遮挡主要操作按钮或顶/底栏。
  2. 未知日期分组（无有效日期/“时间未详”）不得伪造年月（如不得拼出 `0000 · 00` 或误用当前系统时间），应原样展示“未知日期”或不伪造年月。
  3. 快速反向拖动、跨年切换与大字号（1.5x）下气泡位置不能出界或溢出；需核查时间解析是否严格沿用现有日期分组与拍摄地时间（civil date / offset）规则。
  4. 相册页 `album_page.dart` 在网格浏览下补充复用 `TimelineFastScrubber`（复用现有组件，不另造第二套滚动条），并按现有相册日期分组与自定义排序规则生成锚点（自定义排序/未知日期不伪造时间）。
- **涉及文件**：`lib/widgets/timeline_fast_scrubber.dart`、`lib/pages/home/home_timeline_view.dart`、`lib/pages/album_page.dart`、`lib/utils/timeline_virtual_index.dart`（仅核查，尽量保持不动或仅安全兼容）。
- **验收**：覆盖空库、短列表、跨年、未知日期、快速反向拖动、大字号、不遮挡主要操作。

#### O-29 按稳定照片 ID 返回原格
- **现有行为**：
  - `PhotoZoomRoute` 接受 `resolveSourceRect(String photoId)`，`AlbumPage` 使用 `_itemKeys[photoId]`，`HomeTimelineView` 使用复合键/照片 ID 查找。
- **待核查与用户问题**：
  1. 看图器内滑动多张后返回、或看图期间发生排序切换、删除、撤回、筛选变化时，源位矩形可能为旧元素或已离屏；若返回时直接飞回旧索引/错误照片，会出现“飞错格”或丢失原滚动位置。
  2. 需确保始终按稳定 `photoId` 解析原格，列表未变且目标离屏时可安全回退到相邻可见位置或淡出归位且保留合理滚动位置；发生排序/删除/撤回/筛选变化导致目标不存在或顺序变化时，绝不飞向错误照片（安全回退相邻位置或就地渐隐）。
  3. 减弱动态（`disableAnimations` / `reduceMotion`）开启时，必须直接回位无飞行动画，且清理隐藏源格标志不留白洞。
- **涉及文件**：`lib/widgets/photo_zoom_route.dart`、`lib/pages/album_page.dart`、`lib/pages/home/home_timeline_view.dart`、`lib/pages/photo_viewer/photo_viewer_part_01.dart`。

---

### 第三阶段｜批次 B：连续浏览与内存（O-06、O-07、O-12）

#### O-06 相册与时间流缩略图解码与离屏控制
- **现有行为**：
  - `HomeTimelineView` 使用 `SliverGrid`（懒加载）+ 离散解码桶 `PhotoImageProviders.sharedGridTile` + 高速甩滑 120px 微缩降级（V12.0 M2）+ `TimelineSectionOffsetIndex`。
  - `AlbumPage` 使用 `SliverGrid` + `_AlbumLazyThumbProviderMap`，但需核查其是否完整复用离散桶解码、是否全量预创建子组件或 `GlobalKey` 无限膨胀、快速滚动时是否触发多余重绘/解码工作。
- **计划改进**：
  - 优先核查并记录现有缓存与复用机制，不新增第二套图片缓存。
  - 优化 `AlbumPage` 网格快速滚动期间降低无效离屏解码/按需裁剪 `_itemKeys` 仅跟踪挂载项或安全窗口，避免万张相册在 `_AlbumPageState` 中累积大量无效 key/回调与离屏解码压力。

#### O-07 滑动停稳后按内存预算预热相邻图片 + 缩放降重绘
- **现有行为**：
  - `photo_viewer_part_01.dart` 的 `_precacheNeighbors(index)` 在 `onPageChanged` 立即触发 3 张（`+dir, +2*dir, -dir`）无防抖预热，不感知滑动停稳、不感知 `ImageCache` 内存压力。
- **计划改进**：
  - 改为“滑动停稳后”延迟/防抖预热（沿用 `ScrollEndNotification` / 短稳态定时器），快速连续翻页期间取消旧预热请求避免浪费解码。
  - 按 `PaintingBinding.instance.imageCache` 当前占用率动态计算预热预算：正常预算预热左右相邻（`+dir, -dir`，充裕时可含 `+2*dir`），高占用/低内存压力（如占用 > 70% 或限额偏小）自动缩减为仅前进方向 1 张或 0 张，不扩大原图常驻范围。
  - 核查缩放手势期间（`_handleGestureDetailsChanged` / `_doubleTapZoomController`）是否有不必要的整树 `setState` 或无关覆盖层重绘，确保缩放时仅更新必要图层（`RepaintBoundary` + 局部 `ValueListenableBuilder`）。

#### O-12 重复浏览 100 张 × 5 轮内存与资源释放校验
- **现有行为**：
  - `_PhotoViewerPageState` 中 `_resolvedAspects` 缓存无上限清理；需全面审计全部 `AnimationController`、`Timer`、`StreamSubscription`、`ValueNotifier`、`ImageStreamListener`、`TextEditingController`、`FocusNode` 与 `GlobalKey` 映射。
- **计划改进**：
  - 为 `_resolvedAspects`、`_gestureKeys` 等按 photoId 键控的 Map 增加有界窗口/LRU 裁剪，防止 500 次切页后无限增长。
  - 编写确定性组件级回归测试：模拟 100 张照片连续浏览 5 轮，校验图片流监听清零、控制器/计时器/订阅安全释放、Map 容量受控；同时记录本机/真机 Dart、原生与总内存测量条件（无实机 120 Hz 万张库设备时明确标注待真机实测清单，绝不用单测耗时冒充帧率或原生内存）。

---

### 第三阶段｜批次 C：手势与实况（O-30、O-34）

#### O-30 双击落点放大与双入口统一
- **现有行为**：
  - `photo_viewer_part_06.dart` 存在两处双击入口：外层 `GestureDetector`（L671–676，传入 `details.globalPosition`）与内层 `ExtendedImage.onDoubleTap`（L799–804，传入 `state.pointerDownPosition`）。
  - 两者都调用 `photo_viewer_part_02.dart` 的 `_handleDoubleTap` → `_handleDoubleTapZoomAt` → `targetState.handleDoubleTap(scale: ..., doubleTapPosition: globalOrigin)`。
- **待核查与用户问题**：
  1. 需精确追踪 `ExtendedImageGestureState.handleDoubleTap` 对 `doubleTapPosition` 的坐标约定（局部 vs 全局），杜绝二次换算或两入口坐标系错位。
  2. 靠边双击放大时需保证偏移受图片显示边界约束，不把黑边拖入中心或越界；再次双击稳定复位 1.0x。
  3. 需兼容翻面（背面/翻转中禁缩放）、长按（实况/留声）、双指缩放和快速换图（切页时立即中止未完成的 `_doubleTapZoomController` 动画并解绑旧 listener，避免把动画作用到新页或已卸载节点）。
- **涉及文件**：`lib/pages/photo_viewer/photo_viewer_part_02.dart`、`lib/pages/photo_viewer/photo_viewer_part_06.dart`、`lib/pages/photo_viewer/photo_viewer_part_01.dart`。

#### O-34 实况图首帧门控与迟到回调防串音/防闪黑
- **现有行为**：
  - `photo_viewer_part_01.dart` / `photo_viewer_part_02.dart` 已有 `MotionPlayerEventType.firstFrame`、`_motionSessionGen`、`_motionGovernor`（350ms 停稳）和长按原声逻辑。
- **待核查与用户问题**：
  1. 详查纹理叠层渲染条件（`photo_viewer_part_04.dart` / `part_06.dart`）：确认静态封面始终保持可见直到 `hasFirstFrame == true` 且 `textureId != null && photoId == currentPhoto.id`，绝不提前隐藏封面导致闪黑，也绝不以超时定时器冒充首帧。
  2. 核查快速切页/缩放/翻面/退场后，前一张实况图的 `prepare()` 异步返回和迟到 `firstFrame`/`completed`/`error` 事件是否 100% 丢弃并立即释放纹理，防止串音、残帧或误覆盖当前照片状态。
  3. 核查 350ms 停稳静音预览、长按原声播放、以及长按期间松手/切页行为。

---

### 第四阶段：O-42、O-43 和同步结果回执

- **现有行为**：
  - `lib/widgets/sync_transfer_queue_sheet.dart` 展示总体 `completed/total`、滑动窗口速率、`autoConnectedViaLan`/`autoDiscoveryActive` 横幅、列表项与单条/全量重试按钮。
  - `lib/pages/couple_sync_center_page.dart` 负责双人同步中心、连接状态、重试与打开传输队列入口。
  - `lib/services/sync/sync_transfer_queue_models.dart`（Codex 归属，只读）目前仅含 `SyncTransferItemStatus`（`queued / transferring / completed / failed`），**尚无对端确认（peerAck）字段或“实况主图+动态组件联合确认”字段**。
- **计划改进（严格守住边界，不改 `lib/services/`）**：
  1. **剩余数量与稳定速度估算时间（ETA）**：在 UI 状态层维护近期速度样本稳定性判断（样本充足、无剧烈抖动、剩余字节已知且总量明确时显示剩余数量与估算剩余时间；未知总量或速度不稳定时隐藏时间，只展示安全事实）。
  2. **网络中断与恢复轻提示**：基于现有 `CoupleSpaceStore` 可观测状态（连接/断网/发现态），断网时明确说明“等待同一局域网恢复”，按实际状态保留已有进度，绝不承诺锁屏常驻；在断网→恢复传输的状态边沿切换时，使用 `GlassToast` 轻提示**仅一次**（绝不因每个字节进度回调重复弹窗）。
  3. **部分失败保留成功与筛选重试**：保留已完成项计数与展示，有失败项时提供清晰筛选/焦点视图（如“全部 / 仅看失败”切换）并直接复用既有单条重传与“重传全部失败”入口。
  4. **诚实的同步结果回执**：
     - 严格区分**文件项**与**照片数**（队列条目包含缩略图/原图/实况视频/留声语音，不能直接把文件条数说成“张照片”，统一用“个文件”或明确区分）；
     - 在无对端确认信号时，已完成项展示“本机发送完成 · 等待确认”（下载完成展示“已接收”），绝不伪造“已送达”；
     - 在 `docs/AGY_V123_NOTES.md` 记录所需 Codex 底层信号（对端确认回执、实况主图+动态组件联合确认语义、显式网络中断原因与重连态字段）、缺失时的安全降级策略与最小测试样例。
- **涉及文件**：`lib/widgets/sync_transfer_queue_sheet.dart`、`lib/pages/couple_sync_center_page.dart`（及相关顶栏状态提示组件，仅 UI 展示层）。

---

### 第五阶段：F-09 往年今日明信片和一句话寄语

- **现有行为**：
  - `HomeMemoriesCapsule`（首页胶囊）与 `HomeMomentsTab._buildOnThisDayQuietCard`（拾光页那年今日卡）已复用现有往年今日查询，无可用回忆时不渲染卡片；目前支持点开看图与播放剧场，不支持在入口内滑动选择多年份或直接制作明信片。
  - `lib/widgets/postcard_export_sheet.dart` 的 `showPostcardExportSheet` 已提供“经典拍立得 / 杂志胶片卡”双版式预览、悄悄话开关（默认关闭）与留声声纹印章及现有保存/分享回调。
- **计划改进**：
  1. **往年今日入口增强（零新增栏目、零强提醒）**：
     - 无可用回忆时严格保持零空卡片；
     - 单年份直接显示“制作明信片”轻量入口直达 `showPostcardExportSheet`；多年份时在现有入口内支持平滑横向切换年份（或内置年份选择芯片/滑动），选中对应年份照片后直接进入明信片编辑器。
  2. **明信片编辑器一句话寄语**：
     - 在 `showPostcardExportSheet` 内增加可选、可跳过的一句话寄语输入框，占位提示为 `那天最想记住的，是……`；
     - 占位提示仅作 `hintText`，绝不写入明信片预览画布或导出成品；
     - 只使用用户本次主动填写的内容，绝不预填私人备注（悄悄话/caption），绝不自动发送；
     - 保留现有保存与分享回调、权限校验与导出路径，不建立第二条导出路径（F-02 元数据清理交 Codex）。
  3. **隐私与失效实时防护**：
     - 过滤与覆盖 2 月 29 日、跨年、未知日期、隐藏、暗室、回收站、伴侣撤回；
     - 编辑期间监听 `libraryStore` / `coupleSpaceStore` 变更：一旦当前照片被隐藏、移入暗室、进入回收站、删除或伴侣撤回，立即清掉旧预览（用安全占位替换，避免闪现）、阻止继续使用旧图与导出；若缺少实时授权信号则暂停相关外发并在 `docs/AGY_V123_NOTES.md` 记录接口缺口；
     - 切换照片或关闭重新打开时重置本地寄语状态，绝不把上一张的私密寄语带入下一张。
  4. **布局与输入体验**：
     - 覆盖空寄语、长中文、Emoji、大字号、软键盘弹起不遮挡输入框、取消后重开重置、两种版式（经典拍立得 / 杂志胶片卡）实时预览。
- **涉及文件**：`lib/pages/home/home_memories_capsule.dart`、`lib/pages/home/home_moments_tab.dart`、`lib/pages/home/home_creation.dart`、`lib/pages/home/home_gallery.dart`、`lib/widgets/postcard_export_sheet.dart`。

---

## 四、风险清单与分批交付计划

1. **O-03 覆盖率余量窄**：`ThemeTypography`（70.45%）和 `AppMotion`（55.68%）紧贴阈值，所有新增/拆分 UI 文件必须严格复用现有设计体系，并每批复跑静态扫描。
2. **共享服务边界**：严禁修改 `lib/services/`、`lib/models/`、`android/`、`scripts/`、`MEMORY.md`、`docs/V12_3*`；所有需要底层新信号的缺口统一沉淀至 `docs/AGY_V123_NOTES.md`。
3. **硬件环境限制**：若当前开发机无 120 Hz 真机万张图库或双真机局域网环境，性能帧率（≤1% 迟帧率）、原生进程内存（≤10% 增幅）和双机联调项将提供组件级回归测试 + 明确待测清单，绝不伪造数据。
4. **分批提交顺序**：
   - Commit 1：规划文档 `docs/AGY_V123_PLAN.md`（及 O-03 基线证据）
   - Commit 2：第三阶段批次 A（O-32 快速找图 + O-29 稳定 ID 返格）+ `test/v123_agy_phase3_a_test.dart`
   - Commit 3：第三阶段批次 B（O-06/O-07/O-12 连续浏览、停稳预热与资源释放）+ `test/v123_agy_phase3_b_test.dart`
   - Commit 4：第三阶段批次 C（O-30 双击缩放 + O-34 实况首帧）+ `test/v123_agy_phase3_c_test.dart`
   - Commit 5：第四阶段（O-42/O-43 同步进度、断网恢复与结果回执）+ `test/v123_agy_phase4_sync_test.dart` + `docs/AGY_V123_NOTES.md`
   - Commit 6：第五阶段（F-09 往年今日明信片与一句话寄语）+ `test/v123_agy_phase5_postcard_test.dart` + 更新 `docs/AGY_V123_NOTES.md`
   - Commit 7：最终全量校验 + `docs/AGY_V123_HANDOFF.md`
