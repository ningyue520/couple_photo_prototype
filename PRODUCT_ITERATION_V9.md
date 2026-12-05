# 《与你同框》V9.0「同框如初，质感入微」全栈迭代定稿方案

- **分支与代码基线**：基于 `main`（`5683fd2`，V8.0 正式合入收口版）切出的 `feat/v9.0` 分支
- **版本定位**：**同框如初，质感入微 · 旗舰质感 V9.0**——100% 守住现有「阳光桌面」Apple/Muji 极净纯色视觉边界与所有既有动效，以 **120Hz 零妥协流畅度底盘 + 旗舰级物理手感 + 出版物微距排印与光学层次 + 原生级大库浏览画册化 + 留声同框离线语音与生命里程碑** 五维联动，完成从“功能齐备”到“奢品级日常质感”的大版本跃升
- **定稿日期**：2026-12-05
- **纳入需求总表（共 12 项）**：
  - 性能与手感底座：`P0`（全站 120Hz 丝滑引擎）、`S3`（全站跟手回弹手感精修）
  - 微距视觉与昼夜：`Q1`（出版物级排印精修）、`Q2`（卡片微距光学层次 + 深色主题扩充 + 昼夜随光）
  - 浏览与画册化：`N1`（照片墙双指捏合 + 右侧秒跳月份滑块）、`S1`（年/月/日三档时间线）、`N5`（相册按天分章）、`S2`（极简章节目录浮卡）、`S4`（相册全部/精选切换 + 封面自由裁切构图）
  - 温度与沉浸体验：`F1`（留声同框 · 照片背面与时光胶囊离线语音）、`S6`（看图零打扰纯净模式 + 实况/语音无缝轻触）、`S8`（我们的里程碑极简时光纵轴）
- **技术与合规红线（延续并强化）**：
  - Flutter `3.50.1` / Dart SDK `^3.14.0`（`D:/Android/Flutter/bin`）
  - UI **严格使用 `package:material_ui/material_ui.dart`**（严禁引入 `package:flutter/material.dart`）
  - **100% 离线私密**：`allowBackup="false"`、合并后 `AndroidManifest.xml` 严格 **零 `INTERNET`、零 `ACCESS_NETWORK_STATE`、零 `FOREGROUND_SERVICE`、零遥测组件**
  - Android `minSdk = 24`、JVM 17；V9.0 全期单架构（arm64-v8a）APK 净增量控制在 **`<= +1.2 MB`**（且顺手完成一次 ABI 拆分与包体体检）

---

## 0. 美学铁律与「现有风格边界零破坏」契约

V9.0 的第一原则是 **“不换皮、不炫技、不减效、不添乱”**：用户打开软件第一眼依然是熟悉的极净「阳光桌面」，但每一次滑动、缩放、切换、翻面、聆听都显著更跟手、更精致、更有温度。

### 0.1 四条不可突破的风格红线
1. **底色与形态零跑偏**：严格保留 60-30-10 低饱和纯色底布、`0.6px` 发丝描边、统一 `PureSwitch` 与底部 `[相册] [照片] [拾光] | (+)` 悬浮 Dock；**零脏纸纹、零复古重滤镜、零花哨贴纸或土味金边**。
2. **排印不改中文气质**：中文正文与标题继续保持现有现代无衬线体，绝不强行改成花哨复古体；排印精修仅体现在字重/字距/行高秩序校准，以及数字、日期、帧号、章标处的精密等宽字体升级。
3. **光学层次严守微距克制**：卡片受光高光与软影仅做极克制的物理通透层次，绝不破坏纯色极净感；新增深色主题延续 `静夜暖炭` 同款低饱和哑光克制美学。
4. **现有动效 100% 保留不降级**：所有流体切换、3D 翻面、主画报微光扫光、4 阶火漆破蜡开封动效、铜章盖印动效 **一帧不砍、效果不缩水**；流畅度全部通过架构重构、隔离重绘与离屏休眠换取。

### 0.2 既有界面精准变动台账（透明可控）

| 界面位置 | V9.0 变动明细 | 对现有风格的影响 |
| :--- | :--- | :--- |
| **首页「相册」主界面**（`desk_home_view.dart` / `home_album_cards.dart`） | 布局、刊头、分类栏、3D 叠牌与抽屉结构 **0 新增元素**；仅应用 `Q1` 排印微调、`Q2` 极克制卡片光学层次、`S4` 封面自定义构图焦距对齐 | **零侵入，第一眼完全熟悉但更通透耐看** |
| **「照片」Tab 时间线**（`home_timeline_view.dart`） | 支持双指捏合切换 2/3/4 列，顶部筛选栏旁轻配「日 / 月 / 年」极简三档切换胶囊（窄屏自动收紧零溢出），右侧新增滑动时才浮现的极细月份速跳滑块 | **静止时几乎无新增视觉占用，滑动交互媲美原生系统相册** |
| **相册详情页**（`album_page.dart` / `desk_album_layout.dart`） | 吸顶轻栏整合 `全部 / 精选` 切换与 `按天分章` 开关；开启分章后呈现极净 `Day 1 · MM.DD` 章节头，轻点章标浮出纯色目录卡；「更多」中「设置封面」升级为自由缩放裁切预览 | **默认关闭分章不打扰旧习惯，按需开启秒变精装画册** |
| **看图页 & 明信片背面**（`photo_viewer_page.dart` / `viewer_postcard_back.dart`） | 支持下拉跟手无级缩放并精准归位原网格卡片；轻点进入零打扰纯净看图，实况/语音仅以角落极轻呼吸点提示、长按零黑屏无缝触发；明信片背面在悄悄话区旁新增极简纯色语音录制/声波播放条 | **看图画面更干净，背面更有温度** |
| **「拾光」Tab**（`home_moments_tab.dart`） | 保留周/月日历 + 2×2 四宫格核心骨架；底部极简入口区轻并列呈现「我们的里程碑」与「桌面杂志小组件」（均走 0 红点、极简纯色发丝描边轻条） | **一屏半呼吸感不变，首页 0 侵入** |
| **时光胶囊编辑器 & 启封展信页**（`time_capsule_editor_sheet.dart` / `wax_envelope_reveal_dialog.dart`） | 写信区可选附带 1 条 `1–60s` 留声语音；4 阶开封动效展信后在信纸下方优雅展示纯色声波播放条 | **原 4 阶开封动效零改动，听觉情感倍增** |
| **主题面板与设置页**（`theme_palette_sheet.dart` / `gallery_settings_sheet.dart`） | 主题面板扩充为 6 套极净纯色主题（含新增深色主题），顶部新增「昼夜随光」模式切换（手动 / 跟随系统 / 定时入夜） | **收纳在既有面板内** |

---

## 1. V9.0 全景路线图（12 项方案 × 4 期闭环交付）

```mermaid
flowchart LR
    M1["V9.0-M1 · 120Hz 丝滑引擎 & 物理手感\n━━━━━━━━━━━━━━━━━━\n• [P0] HomeShell 细粒度重建隔离\n• [P0] 3 大 Tab 懒挂载保活 + 离屏冻结\n• [P0] 消灭全站 12 处 shrinkWrap 长网格\n• [P0] 全量 JSON 落盘迁移后台 Isolate\n• [P0] GPU 合成层精修 + 快滑缩略图预热\n• [S3] 看图下拉跟手 Hero 归位 & 弹层阻尼\n• 顺手完成 APK ABI 拆分与包体瘦身体检"]
    M2["V9.0-M2 · 排印精修 × 光学层次 × 昼夜随光\n━━━━━━━━━━━━━━━━━━\n• [Q1] 精密等宽数字/日期/帧号排印子集\n  + 全站字距行高阶梯精修(<120KB)\n• [Q2] 极克制卡片受光细边 + 双层柔影\n• [Q2] 新增第 6 套纯粹中性深灰主题\n  「石墨深灰」\n• [Q2+S3] 跟随系统/定时昼夜平滑过渡\n  (全屏不闪屏 + 桌面小组件同步适配)"]
    M3["V9.0-M3 · 原生级大库浏览 × 相册画册化\n━━━━━━━━━━━━━━━━━━\n• [N1] 照片墙双指捏合 2/3/4 列丝滑切换\n  + 右侧极细秒跳月份滑块(含触感刻度)\n• [S1] 时间线「按日 / 按月 / 按年」三档\n  (按年呈大留白纯色年度封面卡)\n• [N5] 相册一键「按天分章」Day 1..N\n  + 可编辑当日小标题\n• [S2] 轻点章标浮出「极简章节目录卡」\n• [S4] 相册「全部/精选」+ 封面自由裁切"]
    M4["V9.0-M4 · 留声同框 × 纯净看图 × 里程碑\n━━━━━━━━━━━━━━━━━━\n• [F1] 原生离线 AAC 录音/波形/播放引擎\n  (照片背面 + 时光胶囊信 1-60s 留声)\n• [F1] 暗室 AES-256-GCM 同步加密语音\n  + 火漆信封/.withyou 整库备份全兼容\n• [S6] 看图零打扰纯净模式\n  + 实况零黑屏 / 语音长按无缝触发\n• [S8] 「我们的里程碑」极简时光纵轴\n  + 一键导出纪念长卡(零 OOM)"]
    M1 --> M2 --> M3 --> M4
```

| 阶段 | 纳入编号 | 核心交付模块 | 新增原生依赖 | 新增权限与合规裁剪 | APK 单架构增量（arm64-v8a） |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **V9.0-M1** | `P0`、`S3` | 120Hz 零妥协渲染与状态架构重构、看图跟手下拉 Hero 归位、弹层阻尼精修、包体瘦身体检 | **无新增依赖** | **零新增权限** | `~ 0 MB`（目标通过 ABI/资源核查净减包体） |
| **V9.0-M2** | `Q1`、`Q2` | 精密等宽/数字子集排印、微距光学卡片层次、第 6 套纯粹中性深灰主题「石墨深灰」、昼夜随光平滑切换 | **无新增依赖** | **零新增权限** | `~ +0.15 MB`（子集化字体文件） |
| **V9.0-M3** | `N1`、`S1`、`N5`、`S2`、`S4` | 照片墙双指捏合 + 年/月/日三档 + 右侧月份滑块；相册按天分章 + 章节目录卡 + 全部/精选 + 封面自由构图裁切 | **无新增依赖** | **零新增权限** | `~ +0.15 MB` |
| **V9.0-M4** | `F1`、`S6`、`S8` | 留声同框（原生 `MediaRecorder`/`MediaPlayer` + 波形采样 + 暗室加密 + 火漆/整库备份）、纯净看图与实况零黑屏、我们的里程碑 | **无新增依赖**（纯 Android SDK 原生音频与既有 AES-256-GCM） | 仅按需动态申请 `RECORD_AUDIO` + `microphone required="false"`；**严守零网络、零前台服务、零遥测** | `~ +0.25 MB`<br>（四期总计 **`~ +0.55 MB`**） |

---

## 2. 分期详细工程设计

### 2.1 V9.0-M1：零妥协「120Hz 丝滑引擎」& 全站跟手回弹手感（`P0` + `S3`）

> **核心承诺**：保留全部既有动效（3D 牌叠、微光扫光、翻面明信片、4 阶火漆破蜡开封、铜章盖印、流体切页），**只砍冗余计算与无效重绘，绝不砍任何一帧视觉效果**。

#### 模块 A：`P0` 全站 120Hz 流畅度底盘重构
1. **首页重建作用域拆解（`lib/pages/home_shell_page.dart`）**：
   - 将当前顶层单个巨大的 `AnimatedBuilder(animation: Listenable.merge([libraryStore, interactionStore, vaultStore, ritualsStore]))` 拆分为独立细粒度监听域：
     - 顶栏与背景仅订阅 `themeRevision` / `activeTab`；
     - 「相册」Tab 仅订阅 `libraryStore` 的结构版本号与相册封面变化，屏蔽单图点赞或仪式变更引发的整页 rebuild；
     - 「照片」Tab 仅订阅照片时间线快照版本与筛选/多选状态，点赞数由单卡内部 `interactionStore.extraHeartListenableFor(photoId)` 局部刷新；
     - 「拾光」Tab 仅订阅 `ritualsStore` 与轻量照片日期索引，不因无关状态反复重建日历格。
2. **三大主 Tab「懒挂载保活 + 离屏休眠」（`lib/pages/home_shell_page.dart`）**：
   - 新增轻量容器 `lib/widgets/keep_alive_tab_stage.dart`：
     - 首次访问某 Tab 时才构建子树（不拖慢冷启动首帧），构建后保持挂载不销毁（切回秒开、保留滚动位置与缩略图缓存）；
     - 保留现有 `260ms` 淡入 + 轻微位移动效（尊重 `reduceMotion`）；
     - 非激活 Tab 自动套用 `TickerMode(enabled: false)` + `Offstage`/忽略指针，同步暂停该 Tab 内的 `TiltSensorService` 监听与微光定时器，杜绝离屏空转耗电和主线程抢帧。
3. **彻底消除全站 12 处 `shrinkWrap: true` 长列表/网格卡顿**：
   - 逐一无损改造为 `CustomScrollView` + `SliverGrid` / `SliverList`（或 `SliverMainAxisGroup`）懒加载，视觉像素 100% 不变：
     - 高频核心页：`local_media_picker_page.dart`（2 处）、`today_capture_scan_page.dart`、`love_bucket_list_page.dart`、`footprint_and_annual_page.dart`（2 处）、`memory_search_sheet.dart`、`bucket_photo_picker_sheet.dart`；
     - 次级弹窗页：`album_action_sheets.dart`、`anniversary_date_picker.dart`、`bucket_poster_export_sheet.dart`、`time_capsule_editor_sheet.dart`。
4. **全量 JSON 快照写盘编码迁出 UI 线程**：
   - 封装统一编解码工具 `lib/utils/background_json_codec.dart`：在真机环境使用 `Isolate.run` 执行 `jsonEncode` / `jsonDecode`，在 `testWidgets` 的 FakeAsync Zone 下自动降级同步（复用 `AlbumLibraryStore` 既有安全探测模式，零死锁风险）；
   - 接入 `album_library_store.dart`（写入编码）、`memory_interaction_store.dart`（读写编码）、`rituals_store.dart`（读写编码）与 `vault_store.dart`，消除大库（1000+ 照片）保存瞬间掉 1–2 帧的毛刺。
5. **GPU 合成层精修与快滑缩略图管线**：
   - 将高频动画路径中的 `Opacity(...)`（会触发昂贵离屏 `saveLayer`）替换为 `FadeTransition` 或直接 `Color.withValues(alpha: ...)` / `Paint` 调制（重点治理 `wax_envelope_reveal_dialog.dart`、`memory_player_page.dart`、`photo_viewer_page.dart`、`home_floating_dock.dart`）；
   - 为主画报扫光层、4 阶火漆破蜡画布、5 处 `BackdropFilter` 卡片与时间线单卡建立精准 `RepaintBoundary` 隔离，降低每帧重绘面积；
   - 优化 `PhotoWarmupService` 与 `HomeTimelineView` / `AlbumPage` 的滚动视口双向预热窗口（向前预热 2 屏、向后保留 1 屏，按真实显示尺寸 `ResizeImage` 命中单一缓存键，减少猛滑白块闪烁）；
   - 启动首帧分帧调度（`lib/main.dart`）：仅阻塞首屏必需的 `libraryStore` + 主题读取，将 `ritualsStore` 完整水合、小组件同步、FTS 索引巡检统一推迟至首帧渲染完成后分帧执行。
6. **APK 包体体检与 ABI 规范**：
   - 核查 M4 实机包升至 `~50MB` 的精确组成（确认是否未开启 `--split-per-abi` 或 ML Kit 模型/多架构 `.so` 冗余），在 `AGENTS.md` 固化 V9.0 单架构实机 Release 构建与体积回归基线。

#### 模块 B：`S3` 全站物理跟手回弹手感精修
1. **看图页物理跟手下拉关闭 + Hero 精准归位（`lib/widgets/photo_zoom_route.dart` / `lib/pages/photo_viewer_page.dart`）**：
   - 在未放大的看图状态下，向下拖动照片时：图片严格跟手位移并按拖拽距离非线性柔和缩放（`1.0 -> 0.58`），底层背景同步实时淡出露出背后相册/时间线；
   - 松手超过阈值（位移或向下甩动速度达标）时，以临界阻尼物理弹簧（`SpringSimulation`）沿着当前速度矢量精准飞回**当前所看这张照片**在底层网格中的最新真实坐标（即使你在看图页左右滑了 10 张，退出也能精准飞回第 10 张卡片，原卡片不再“瞬移跳变”）；未达阈值则跟手弹性回正。
2. **弹窗与底部抽屉阻尼统一**：
   - 梳理全站高定底部 Sheet，统一采用物理阻尼下滑跟手曲线与边界轻微橡皮筋反馈，消除生硬截断感；配合 `HapticsService` 的轻盈微震反馈。
3. **主题切换全屏柔和渐变**：
   - 封装顶层主题过渡容器（`ThemeTransitionScope`），在手动切换主题或触发昼夜自动切换时，使底布、卡片、文字、发丝描边在 `280ms` 内按 `Curves.easeInOutCubic` 丝滑过渡（尊重 `reduceMotion`），杜绝闪烁跳色。

---

### 2.2 V9.0-M2：出版物级排印精修 × 光学微材质 × 昼夜随光主题（`Q1` + `Q2`）

#### 模块 A：`Q1` 出版物级排印精度提纯（严守现代无衬线中文气质）
- **子集化精密展示与等宽数字字体（`< 120KB`）**：
  - 在 `assets/fonts/` 引入经严格字符子集裁剪的开源高定字体（仅含 `0–9`、`A–Z`、`a–z` 及 `.:/-·°+×—` 等符号，**不含汉字字形以严控体积 `< 120KB`**），专用于：
    - 首页与纪念日大数字天数、日历刊号 `2026.12`、相册章节编号 `DAY 01`、百事志 `NO.001`、里程碑数字、以及明信片/画报日期坐标与 EXIF 光学参数；
  - 中文正文、标题继续走系统现代无衬线体，在 [theme_typography.dart](file:///d:/Codexapp/couple_photo_prototype/lib/theme/theme_typography.dart) 建立统一的 **6 级排印标尺**（DisplayNumeral / PageTitle / SectionTitle / Body / EditorialCaption / MonoMeta），彻底消除全站散落硬编码字号与不齐的基线行高。

#### 模块 B：`Q2` 卡片微距光学层次 + 新增第 6 套极简哑光深色主题 + 昼夜随光
1. **极克制微距物理光学模型（`GalleryThemePack` 扩展）**：
   - 为纯色主题卡片引入统一的 `CardOpticalSpec`（零破坏现版 60-30-10 纯色观感）：
     - **受光细边**：浅色主题卡片顶缘叠加 `0.5px` 极细柔白高光（`alpha 0.55`），深色主题顶缘叠加 `0.5px` 极细冷白微光（`alpha 0.08`），搭配原有 `0.6px` 发丝描边；
     - **双层柔光环境影**：用“贴底微接触影（blur 4, alpha 0.03）+ 柔和弥散环境影（blur 18, alpha 0.045）”替代单层偏灰硬影，让纯色白卡在奶白/云白底布上呈现真实的实体相纸悬浮通透感；
     - **零脏色铁律**：严禁引入噪点纹理或夸张外发光。
2. **新增第 6 套纯粹中性深灰主题：`GalleryThemeId.graphiteSlate`（「石墨深灰」）**：
   - 与 `eveningCinema`（静夜暖炭 · 偏暖黑胶暗房感）形成一暖一纯中性的双深色矩阵，零色偏不干扰任何照片原本色彩：
     - `canvasBase`: `#141416`（纯粹低噪哑光中性深灰）
     - `paperSurface`: `#1C1C1F`
     - `cardSurface`: `#222226`
     - `textPrimary`: `#F0F0F2` / `textSecondary`: `#9B9BA2`
     - `accent`: `#B8BAC2`（雾银中性灰白） / `cardBorder`: `rgba(240, 240, 242, 0.09)`
   - 完整同步至 `WithYouWidgetRenderer.kt` 桌面小组件 6 套皮肤渲染器与 `WidgetPreference.normalizeThemeOverride`。
3. **昼夜随光自动切换（`ThemeScheduleMode`）**：
   - 在 `AlbumLibraryStore` 持久化中向后兼容新增可选配置（旧版默认 `manual`，零迁移破坏）：
     - `themeScheduleMode`: `'manual'`（默认手动固定）| `'system'`（跟随手机系统深浅色）| `'schedule'`（离线自定义昼夜时段，默认 `07:00` 切日间、`21:00` 切夜间）；
     - `dayThemeId`（默认 `warm_paper`，可从 4 套浅色主题任选）；
     - `nightThemeId`（默认 `evening_cinema`，可在 `evening_cinema` / `ink_indigo` 间任选）；
   - 通过 `WidgetsBindingObserver.didChangePlatformBrightness` 与前后台恢复校时实时生效，切换触发 `S3` 全屏柔和渐变；桌面小组件在定时刷新时同步按 `ThemeScheduleMode` 解析当前应展示的日/夜纯色皮肤。

---

### 2.3 V9.0-M3：原生级大库浏览 × 相册画册化（`N1` + `S1` + `N5` + `S2` + `S4`）

#### 模块 A：`N1 + S1` 照片墙「双指捏合 × 年/月/日三档 × 右侧秒跳月份滑块」
- **核心文件**：`lib/pages/home/home_timeline_view.dart`、`lib/pages/home/home_types.dart`、新增 `lib/widgets/timeline_fast_scrubber.dart`、`lib/widgets/timeline_year_month_views.dart`。
- **双指捏合列数无级反馈（`N1`）**：
  - 在「照片」Tab 网格上支持原生双指捏合手势（不干扰单指上下滑动、不干扰长按多选）：
    - 捏合过程中提供细腻的缩放阻尼预览反馈，跨过阈值触发轻量触感 `HapticCue.glassSwitch`，在 **2 列（大图欣赏）↔ 3 列（标准秩序）↔ 4 列（全景总览）** 间丝滑切换并保持当前锚点日期尽量停留在视口中；
    - 4 列状态下继续双指内捏可平滑缩进至「按月」或「按年」宏观视图；在「按年/按月」点任一卡片丝滑展开落回对应日期网格。
- **年 / 月 / 日三档视图（`S1`）**：
  - 在「照片」页顶部既有筛选区右侧，提供极克制的单枚循环胶囊（`日` / `月` / `年`）或三段微胶囊（`<= 345dp` 窄屏自动切换紧凑单钮防溢出）：
    - **按日（默认）**：现版极净日期分组网格（支持 2/3/4 列）；
    - **按月**：按 `YYYY 年 MM 月` 聚合成高定月度画册组（顶部月度大字 + 张数 + 当月足迹地名，下接紧凑 4 列微缩阵）；
    - **按年**：每年浓缩为 1 张大留白极净纯色「年度封面卡」（精选当年最高心动/最新横图封面 + 精密等宽大年份 `2026` + `N 帧 · M 城`），点击直接切回该年首月。
- **右侧极细秒跳月份滑块（`N1`）**：
  - 照片数 `>= 24` 且滚动时自动柔和淡入、静止 `1.4s` 自动淡出（不遮挡画面、零常态视觉干扰）；
  - 手指按住右侧极细圆角抓手上下拖动时，抓手旁浮出极净纯色年月胶囊（如 `2025 · 08`），每次跨月触发极轻微震 `HapticCue.lightTap`，基于预计算节段偏移实现 **O(1) 像素直跳**，千图 1 秒直达任意月份。

#### 模块 B：`N5 + S2` 相册「按天分章（Day 1 / Day 2…）× 极简章节目录浮卡」
- **数据模型扩展（`AlbumModel` 100% 向后兼容）**：
  - 新增可选字段：`chapterByDayEnabled`（`bool`，默认 `false`）、`dayChapterTitles`（`Map<String, String>`，键为 `YYYY-MM-DD`，值为用户自定义当日小标题，长度上限 24 字）。
- **按天分章引擎（`lib/utils/album_day_chapters.dart`）**：
  - 开启「按天分章」后，按每张照片的 `effectiveTakenDate`（无 EXIF 则回退 `createdAtMs`）自动归并为有序章节：`Day 1 · 10.01`、`Day 2 · 10.02`…，并自动提取该天最主要地名作为默认副标（如 `Day 1 · 10.01 · 大理`）；
  - 兼容相册的「画册流」与「网格」两种既有版式；轻点章节头小标题即可原地弹出极简输入条写/改当日标题（如「在洱海边等一场日落」）。
- **极简章节目录浮卡（`lib/widgets/album_chapter_toc_sheet.dart`）**：
  - 当相册开启按天分章且 `>= 2` 个章节时，相册吸顶轻栏右侧浮现当前所在章节轻标签（例：`Day 2 ▾`）；
  - 轻点后优雅浮出一张极净纯色「精装目录卡」，纵向列出 `DAY 01`～`DAY N`、日期、自定义小标题、当日缩略封面与照片数；点选任意一章，通过精确计算/缓存的章节锚点丝滑滚动直达该章首行。

#### 模块 C：`S4` 相册一键切换「全部 / 精选」+ 封面自由裁切构图
1. **相册「全部 / 精选」轻筛选（`lib/pages/album_page.dart`）**：
   - 在相册既有吸顶轻栏整合极简切换：`全部` / `精选`（保留既有「动态」过滤作为并行轻态，不增高栏位）；
   - 「精选」判定标准清晰直觉：**满足以下任一条件即自动入选**——① 点过额外爱心（`extraHeartsFor(photo.id) > 0`）；② 写过用户悄悄话；③ 录过留声语音（M4 接入）。空精选时呈现温润引导提示，绝不突兀白屏。
2. **封面自由构图裁切（`lib/widgets/album_cover_crop_sheet.dart`）**：
   - `AlbumModel` 新增可选字段：`coverAlignmentX`（`double`，`[-1.0, 1.0]`，默认 `0.0`）、`coverAlignmentY`（`double`，`[-1.0, 1.0]`，默认 `0.0`）、`coverScale`（`double`，`[1.0, 2.5]`，默认 `1.0`）；
   - 在相册内设封面或点「调整封面构图」时，弹出高定极净构图裁切面板：实时以首页主画报与分册竖卡双比例虚线安全框预览，支持双指缩放与单指拖动微调人物居中，一键保存立即同步生效于首页主画报、全部抽屉叠牌、子分类分册卡与相册顶部头图（绝不修改原图文件，纯非破坏性矩阵渲染）。

---

### 2.4 V9.0-M4：留声同框 × 纯净看图 × 我们的里程碑（`F1` + `S6` + `S8`）

#### 模块 A：`F1` 留声同框（100% 离线语音手记全栈引擎）
1. **数据模型与文件存储（零迁移破坏）**：
   - 新增模型 `lib/models/voice_note_model.dart`（`VoiceNoteAttachment`）：
     - `voiceFileName`（仅存相对文件名如 `vn_<uuid>.m4a`，防绝对路径硬编码与跨机还原失效）、`durationMs`（`1000..60000`）、`waveformBars`（28 根归一化 `0.0..1.0` 浮点峰值列表，持久化后渲染波形无需解码音频）、`recordedAtMs`、`authorLabel`、`sha256`、`fileSizeBytes`。
   - 挂载点：
     - **照片语音**：持久化于 `memories_state.json`（`MemoryInteractionStore` 新增可选字段 `voiceNotes: Map<String, VoiceNoteAttachment>`，按 `photoId` 索引，单张照片支持录制/重录/删除 1 条语音，无缝接入现有原子写盘、防抖与 `flush()`）；
     - **时光胶囊语音**：`TimeCapsuleEntry` 新增可选字段 `voiceNote: VoiceNoteAttachment?`，落盘于 `rituals_state.json`。
   - **存储目录**：统一落盘于应用私有目录 `filesDir/user_voice/`，单条 60 秒 AAC-LC（64kbps, 44.1kHz, Mono）仅约 `480KB`。
2. **原生 Android 录音、振幅采样与播放控制器（`android/.../VoiceNoteController.kt` + `lib/services/voice_note_service.dart`）**：
   - 通道 `couple_photo_prototype/voice_note` + 事件流 `couple_photo_prototype/voice_note_events`；
   - **零第三方重依赖**：纯原生 `MediaRecorder`（API 31+ 用 `MediaRecorder(context)`）+ `MediaPlayer` + `AudioFocusRequest`（录制/播放语音时自动柔和 duck 或暂停剧场 BGM，结束后干净释放音频焦点，避免和 `SoundService` 抢焦点）；
   - 录音期每 `50ms` 读取 `maxAmplitude` 归一化推流给 Flutter 绘制实时呼吸声波，结束时重采样为 28 根静态峰值柱并计算 `SHA-256` 原子落盘至 `filesDir/user_voice/`；
   - **防死锁与边界保护**：最短 `1.0s`（不足温和提示不生成废文件）、最长 `60.0s` 自动平滑截止并保存；退后台/来电/音频焦点丢失自动安全收尾或暂停播放；
   - **权限合规**：按需动态申请 `RECORD_AUDIO`，拒绝时给出温润说明卡片且完全不阻断文字悄悄话与胶囊写信；`AndroidManifest.xml` 声明 `<uses-feature android:name="android.hardware.microphone" android:required="false" />`。
3. **双入口极净 UX（首页 0 侵入）**：
   - **明信片背面（`lib/pages/viewer/viewer_postcard_back.dart`）**：在悄悄话区域下方放置极简纯色留声胶囊——未录时为细线轻钮「录一段留声（最长 60 秒）」，录制中展开实时极细声波条 + 倒计时 + 取消/完成，录完后化作纯色圆角声波播放条（播放/暂停 + 进度点亮波形 + 拖动进度 + 删除/重录）；
   - **时光胶囊信（`time_capsule_editor_sheet.dart` & `wax_envelope_reveal_dialog.dart`）**：写信页可选录 1 条伴信语音；封存态不暴露声音内容；到期触发 4 阶破蜡开封动效展信后，在信纸落款下方呈现同一套极净声波播放条，一键听见当年声音。
4. **隐私暗室、火漆信封与 `.withyou` 整库备份全链路闭环**：
   - **隐私暗室加密（`VaultSecurityController.kt` + `VaultStore`）**：照片移入暗室时，若该图存在公开语音，自动以同一套暗室主密钥 AES-256-GCM 加密写入暗室密文目录并安全擦除 `user_voice/` 明文；在暗室看图翻面/长按可临时解密至受控内存/临时会话播放并在切后台或锁暗室时立即清理；移出暗室时无损解密恢复至 `user_voice/`；
   - **火漆信封协作（`WaxEnvelopeController.kt`）**：`.withyou-album` 单册打包自动附带所含照片的 `user_voice/` 文件与元数据，`.withyou-capsule` 自动附带伴信语音；解包严格做 Zip Slip 白名单与音频魔数/后缀校验（`.m4a`），接收方拆封即可离线回放 TA 的声音；
   - **`.withyou` 整库备份（`BackupArchiveController.kt`）**：将 `USER_VOICE_PREFIX = "user_voice/"` 纳入导出白名单与 `restore_tx.json` 两阶段原子恢复事务；向下 100% 兼容 V8 无 `user_voice/` 备份包；删除照片/清空回收站/删除胶囊时校验共享引用后自动清理孤儿语音文件。

#### 模块 B：`S6` 看图「零打扰纯净模式」+ 实况/语音无缝轻触
- **核心文件**：`lib/pages/photo_viewer_page.dart`、`lib/pages/viewer/viewer_overlay_chrome.dart`、`android/.../MotionVideoPlayerController.kt`。
- **零打扰纯净模式**：
  - 轻点照片空白区丝滑切换纯净模式（隐藏顶栏、底栏与文字覆层，系统状态栏同步柔和隐入），满屏仅留照片本身；
  - 纯净模式下，若当前照片为实况动图或带有留声语音，仅在画面左下/右下极克制位置保留一枚 `6–8dp` 微呼吸小圆点（无丑陋大字块或重遮罩）；
- **实况零黑屏 & 语音无缝轻触**：
  - 优化 `MotionVideoPlayerController.kt` 与看图页渲染叠层：起播实况前保持高清静态首帧在底层常驻，待原生 `Texture` 第一视频帧就绪回调（`onFirstFrameRendered`）后再 `120ms` 交叉淡入视频层，彻底消灭“长按先黑屏闪一下再出画面”的顽疾；
  - 纯净模式下长按带语音的静态图直接轻声播起该图留声（角落呼吸点平滑化作极细声波律动），松手渐弱停播；若同时既有实况又有语音，提供清晰的点击/长按互不冲突约定（长按播实况、轻点角落极简声波微点播语音）。

#### 模块 C：`S8` 「我们的里程碑」极简时光纵轴
- **新增文件**：`lib/models/milestone_model.dart`、`lib/services/milestone_timeline_service.dart`、`lib/pages/love_milestones_page.dart`。
- **入口（严守极净克制）**：置于「拾光」Tab 底部极简入口区（与「桌面杂志小组件」并排或上下轻量分条，零红点、零未读徽章、零打卡催促）。
- **全离线自动里程碑发现引擎**（严格排除回收站与暗室照片，零隐私泄漏）：
  - **影像序数节点**：第 1 张照片、第 100 / 300 / 500 / 1000 张照片、第 1 张双人合照（若开启端侧识图）；
  - **时间相伴节点**：在一起第 100 天 / 365 天 / 520 天 / 1000 天及每周年纪念日当天（或前后 3 天内）留下的照片、一起跨过的第 1 个新年；
  - **足迹与仪式节点**：点亮的第 1 座 / 第 5 座 / 第 10 座足迹城市、第一封已启封的时光胶囊信、第一条留声语音、恋爱百事志第一卷满百启封节点；
  - **交互体验**：极净纯色纵轴 + `Q1` 精密等宽年份/日期标尺 + 微缩圆角照片卡，点任何节点直接跳转对应照片看图页或已启封时光胶囊重温；支持一键导出阳光桌面纯色「我们的里程碑」高清长卡（经 `cacheDir/shared_postcards/` 文件路径通道零 OOM）。

---

## 3. 数据模型、持久化与 `.withyou` 整库备份全兼容契约

1. **`library_state.json`（沿用 `schemaVersion: 3`，全可选扩展零迁移报错）**：
   - 顶层偏好新增可选字段：`themeScheduleMode`（`'manual' | 'system' | 'schedule'`）、`dayThemeId`、`nightThemeId`、`nightStartMinutes`（默认 `1260` 即 `21:00`）、`dayStartMinutes`（默认 `420` 即 `07:00`）；
   - `AlbumModel` 新增可选字段：`chapterByDayEnabled`（`bool`）、`dayChapterTitles`（`Map<String, String>`）、`coverAlignmentX`（`double`）、`coverAlignmentY`（`double`）、`coverScale`（`double`）。
2. **`memories_state.json`（沿用 `schemaVersion: 3`，全可选扩展）**：
   - 新增可选字段：`voiceNotes`（`Map<String, VoiceNoteAttachment>`，键为 `photoId`）。
3. **`rituals_state.json`（沿用 `schemaVersion: 1`，全可选扩展）**：
   - `TimeCapsuleEntry` 新增可选字段：`voiceNote`（`VoiceNoteAttachment?`）。
4. **私有媒体目录与备份/事务契约**：
   - 新增 `filesDir/user_voice/` 存放公开照片语音与时光胶囊伴信语音；
   - `BackupArchiveController.kt` 白名单新增 `user_voice/`，导出时严格按活跃库 + 回收站 + 时光胶囊引用集合收集，不打入孤儿文件；恢复时随 `restore_tx.json` 两阶段原子提交与回滚；
   - `VaultSecurityController.kt` 完整覆盖暗室照片附带语音的同步加密迁移、锁态临时文件清除与移出还原；
   - 派生缓存不进备份：继续排除 `withyou_index.db`、`widget_snapshot.json`、`widget_thumbs/`、`thumb_cache/`、`cacheDir/*`。

---

## 4. 每期必过自动化门禁与验收标准

每个里程碑（M1 / M2 / M3 / M4）完成后，**必须全部跑绿以下门禁并在 `feat/v9.0` 提交干净 Commit，通过 `dexdump` 实检与红队对抗审查后再归档实机 APK**（V9 实机 APK 归档至 `C:\Users\momo\Desktop\9.0\`，沿用清晰带时间戳与摘要的命名规范 `与你同框_V9.0_<阶段与核心修改摘要>_<YYYYMMDD_HHmm>.apk`）：

```powershell
# 1. Dart 静态分析（严格 0 error, 0 warning, 0 info）
D:\Android\Flutter\bin\flutter.bat analyze

# 2. 全量 Flutter 单元 + Widget + 集成回归测试（既有全部套件 + V9 分期新增测试）
D:\Android\Flutter\bin\flutter.bat test

# 3. Android Kotlin 编译检查
Set-Location d:\Codexapp\couple_photo_prototype\android
.\gradlew.bat :app:compileDebugKotlin

# 4. Debug + Release 合并后 AndroidManifest 零联网、零前台服务、零遥测自动化门禁
.\gradlew.bat :app:processDebugMainManifest :app:processReleaseMainManifest
Set-Location d:\Codexapp\couple_photo_prototype
foreach ($variant in @('debug\processDebugMainManifest', 'release\processReleaseMainManifest')) {
  $path = "build\app\intermediates\merged_manifest\$variant\AndroidManifest.xml"
  if (-not (Test-Path $path)) { throw "MISSING_MANIFEST: $path" }
  $manifest = Get-Content $path -Raw
  if ($manifest -match 'android\.permission\.INTERNET|android\.permission\.ACCESS_NETWORK_STATE|android\.permission\.FOREGROUND_SERVICE|TransportBackendDiscovery|JobInfoSchedulerService|AlarmManagerSchedulerBroadcastReceiver') {
    throw "OFFLINE_COMPLIANCE_VIOLATION ($variant): forbidden permission or telemetry component detected!"
  }
}

# 5. Android 原生 JVM 纯逻辑测试全量回归（V5–V8 既有脚本 + V9 新增脚本）
Set-Location d:\Codexapp\couple_photo_prototype
powershell -ExecutionPolicy Bypass -File test\native_snapshot_read_test.ps1
powershell -ExecutionPolicy Bypass -File test\native_motion_parser_test.ps1
powershell -ExecutionPolicy Bypass -File test\native_backup_archive_test.ps1
powershell -ExecutionPolicy Bypass -File test\native_v62_audio_and_errors_test.ps1
powershell -ExecutionPolicy Bypass -File test\native_v70_vault_and_tx_test.ps1
powershell -ExecutionPolicy Bypass -File test\native_v80_lunar_and_widget_test.ps1
powershell -ExecutionPolicy Bypass -File test\native_v80_m2_compose_test.ps1
powershell -ExecutionPolicy Bypass -File test\native_v80_m3_fts_and_vision_test.ps1
powershell -ExecutionPolicy Bypass -File test\native_v80_m4_wax_envelope_and_capsule_test.ps1
# V9 分期新增原生 JVM 测试：
# M2: test\native_v90_theme_schedule_and_widget_test.ps1
# M4: test\native_v90_voice_note_vault_and_archive_test.ps1
```

### 分期验收红线摘要
- **M1**：首页点心/后台识图回写不触发整页重建（Widget 重建计数单测固化）；3 大主 Tab 切回保持滚动位置且离屏 Ticker 休眠、过渡动效 100% 保留；全站长列表/网格 `shrinkWrap: true` 清零；全量 JSON 写盘进入后台 Isolate 且测试环境零死锁；看图页下拉跟手缩放、跨图翻页后退出 Hero 精准归位原网格卡片。
- **M2**：新增子集字体 `< 120KB` 且中文无衬线气质不变；6 套纯色主题卡片光学细边与软影对比度均满足可读性要求；新增「石墨深灰」纯粹中性深灰主题与昼夜随光（默认手动固定，按需开启跟随系统或定时）在 App 与桌面小组件全同步、切昼夜平滑不闪屏。
- **M3**：双指捏合在 2/3/4 列丝滑切换且与滑动/长按多选零手势冲突；年/月/日三档及右侧月份滑块在 320dp 窄屏零溢出、千图跳转精准；相册按天分章可开关、小标题持久化、章节目录卡精准滚达；相册「全部 / 精选」准确筛选；封面自由缩放裁切在首页主画报/叠牌/分册卡/相册头图四处一致生效且不损原图。
- **M4**：离线 AAC 语音 `1–60s` 录制/波形持久化/回放/焦点互让全链路健壮，麦克风拒绝优雅降级不阻断文字功能；暗室移入/移出语音同步 AES-256-GCM 密文加解密零明文残留；`.withyou-album` / `.withyou-capsule` / `.withyou` 整库备份含 `user_voice/` 双向无损兼容 V8 旧包；看图纯净模式零遮挡、实况起播首帧交叉淡入零黑屏闪烁；「我们的里程碑」零暗室/回收站泄漏且长卡导出零 OOM。

---

## 5. 已拍板确认项
1. **新增第 6 套深色主题**：已拍板为纯粹中性深灰 **「石墨深灰（`graphite_slate`）」**，零色偏不干扰照片原色。
2. **昼夜自动切换默认值**：已拍板默认保持**手动固定**（零打扰老习惯，在主题面板按需开启「跟随系统」或「定时 07:00 / 21:00」）。
3. **V9.0 桌面实机包归档目录**：已拍板归档至 `C:\Users\momo\Desktop\9.0\`（不覆盖旧包，按 `与你同框_V9.0_<阶段与核心修改摘要>_<YYYYMMDD_HHmm>.apk` 命名）。
