# 《与你同框》V6 全栈迭代与动效升级定稿方案

- **产品定位**：Flutter + Android 100% 离线私密情侣相册
- **评审基线**：`1.0.1+2`（分支 `feat/v5-backend-reliability`，V6.0 已于提交 `c63c911` 完成并推送；V6.1 已扩充动态照片与分类定稿）
- **定稿日期**：2026-12-04
- **文档状态**：V6.0 已实现待终验；V6.1（含动态照片与分类）已定稿待实施
- **配套参考**：[BACKEND_OPTIMIZATION_V6.md](BACKEND_OPTIMIZATION_V6.md) · [ALBUM_SCROLL_PERFORMANCE.md](ALBUM_SCROLL_PERFORMANCE.md)

---

## 1. 本轮目标与核心原则

V6 的核心目标是在**不破坏现有“雾蓝月光银”高定视觉气质、全屏大画面展示效果、半透明液态玻璃与剧场胶片质感**的前提下，系统性解决纯净版上线后真实用户高频使用中的核心体验与技术瓶颈：

1. **让旧照片按真实拍摄时间归位**：从 EXIF / 系统相册读取真实拍摄时间与相机焦段摘要，支持真实导入进度条与批量整理地点/日期，彻底消除“批量导入老照片全挤在导入当天、全部显示「此刻所在」”的痛点。
2. **让整体动效在现有基础上“质感与帧率双超越”**：不做廉价功能减配，而是精准重构源码中拖垮手感与帧率的根因——以**物理弹簧接管手势速度 + 局部 `ValueNotifier` 刷新消除整页重绘 + 移除逐帧动态 `ImageFilter.blur` + 触控反馈分层**，让日常交互更跟手、更干脆、更省电。
3. **补全离线相册长期可靠性与换机闭环**：纳入后端 P0 数据健康加固（删图联动清理孤儿互动、状态双备容灾、残留临时文件回收）与流式离线整库备份/预览恢复；随后落地「往年今日」时光胶囊与自定义本地剧场配乐。

---

## 2. 三期版本路线图（V6.0 → V6.1 → V6.2）

> 严格执行**分期验证、逐期交付**：每期开发完必须跑通 `flutter analyze` + 全量 `flutter test` + MuMu/真机实测并由你确认通过后，再进入下一期。

```mermaid
flowchart LR
    V60["V6.0 · 真实时光与丝滑手势\nEXIF时间+焦段 · 批量改地点/日期\n导入真实进度 · 看图物理弹簧手势\n3D叠牌380ms可打断连抽 · 后端P0自愈"]
    V61["V6.1 · 动态照片、离线换机与高级剧场\n阶段A: 实况/GIF/WebP全链路与多维分类\n阶段B: 流式备份恢复 · 省空间 · 千图治理\n柔光景深转场 · 剧场局部刷新与静音连播"]
    V62["V6.2 · 情感仪式与细节收口\n往年今日/里程碑时光胶囊卡\n自定义本地剧场BGM · 明信片长留言2行\n全链路60/120Hz Profile量化验收"]
    V60 --> V61 --> V62
```

| 迭代阶段 | 用户可感知变化 | 前端核心改动 | Dart 与 Android 后端改动 |
| --- | --- | --- | --- |
| **V6.0 · 真实时光与丝滑手势** | 老照片自动按拍摄年月日排序；可看导入实时张数；支持一键批量改地点/日期；看图缩放下拉/回弹物理跟手；首页叠牌可连续快抽 | 统一 `AppMotion` 词典；`PhotoViewerPage` 局部刷新与物理弹簧；`PhotoZoomRoute` 视口展开；`CardSwapStack` `380ms` 可打断连抽；`SpringPressable` 分级；多选批量改地点/日期与真实进度浮条 | `MediaImportController` 三级拍摄时间 + 焦段提取 + `media_progress` 事件流 + 过期 `awaiting` 回收；`MemoryInteractionStore` 孤儿清理；`MainActivity` `.bak` 容灾与 `createAlbum` 防碰撞；`ImmutableBuffer.fromFilePath` 低内存取色 + 单飞队列 |
| **V6.1 · 动态照片、离线换机与高级剧场** | **阶段 A**：支持手机实况照片与 GIF/WebP 导入、全部时光/相册内页/首页「动态瞬间」分类、看图自动播一遍且保留长按星轨、静音偏好；<br>**阶段 B**：整库打包导出恢复（含伴生视频）、省空间高清开关（自动跳过动态图）、首页进画册柔光景深感、120Hz 回忆剧场动态静音连播 | 全部时光与相册内页动态筛选、`MotionMomentsPage` 智能合集、网格/3D 叠牌静帧封面 + 角标、`PhotoViewerPage` 动态与手势解耦、`GalleryPageRoute` 柔光景深路由、`MemoryPlayerPage` 局部刷新去动态 `blurSigma` + 动态静音连播 | `MotionPhotoParser.kt` + `MotionVideoPlayerController.kt` 单实例纹理播放、`BackupArchiveController.kt` 流式 `.withyou`（含伴生 `.motion.mp4`）、可选静态 `3840px / Q92` 重编码（动态跳过）、千图 $O(1)$ 索引 + 后台 Isolate `jsonEncode`、现代 `AudioFocusRequest` / `VibratorManager` |
| **V6.2 · 情感仪式与细节收口** | 首页出现「往年今日 / 里程碑」轻量胶囊卡（取代旧回响卡，与动态瞬间单槽位互斥不挤占大画报）；可为单本相册配专属本地 BGM；导出明信片长悄悄话完整显示且不溢出 | 首页「往年今日 / 里程碑」胶囊（按日收起持久化 + 一键看图/虚拟剧场放映）；相册与真实剧场 BGM 选择/热切；明信片 2 行悄悄话与大字体防溢出；新建相册深浅双向极性锁定 | 可信拍摄日期月日/闰年 `2/29→2/28` 与精确日历周年匹配；`AudioImportController` SAF 选曲 + `25MB/15min` 真实音轨校验 + `user_audio/` 事务回收 + `prepareAmbient` 异步单次回落 + `.withyou` 备份联动；全链路 `ErrorClassifier` 错误码与脱敏环形诊断日志；清理遗留 `album_repository.dart` |

---

## 3. 整体动效升级专项方案

核心设计准则：**保留现有全部高定视觉资产（雾蓝月光银、GLSL 丝绸流光、3D 叠牌、3D 翻面水晶明信片、电影宽银幕剧场），通过架构重构让每一处交互“比现在更流畅、更跟手、更精致”。**

### 3.1 建立统一动效规范与物理弹簧原语（V6.0）
- **新增文件**：`lib/theme/app_motion.dart`
- **具体设计**：
  - 统一全应用 4 档动效节奏，结束各文件散落硬编码时长：
    1. **瞬态触控反馈**：下压 `90ms` / 回弹临界阻尼弹簧（`stiffness: 420, damping: 28`）；
    2. **高频切换（分类、叠牌、弹窗）**：`260–380ms`；
    3. **空间转场（进相册、大图开合、3D 翻面）**：`280–360ms`（支持手势释放瞬时初速度 `velocity` 注入）；
    4. **剧场慢镜**：保持 `3.8–4.2s` 从容电影运镜节奏。
  - 统一封装 `AppMotion.reduceMotionOf(context)`：当系统开启「减少动态效果」时，全局自动关闭非必要 3D 翻转、陀螺仪视差与持续粒子，保留 `120ms` 清晰状态淡入淡出。

### 3.2 全屏看图器：升级为原生相册级物理跟手（V6.0）
- **涉及文件**：`lib/pages/photo_viewer_page.dart` · `lib/widgets/photo_zoom_route.dart`
- **现状痛点**：
  - `photo_viewer_page.dart` 中下拉拖拽与 `_springBackPull` 每帧调用整页 `setState()` 重建顶栏、底栏与 `PageView`，且回弹是 `220ms easeOutCubic` 线性曲线；
  - `photo_zoom_route.dart` 飞行层全程 `BoxFit.cover`，从 `1:1` 缩略图点开 `16:9` 横图或 `9:20` 长图时，动画结束切换至真图 `BoxFit.contain` 易有 1 帧比例跳变。
- **升级方案**：
  1. **拖拽期零整页重建**：将 `_pullOffset` / `_pullScale` 抽离为 `ValueNotifier`，仅包裹主图 `Transform` 与背景渐隐局部重绘，彻底释放主线程帧预算。
  2. **真·物理弹簧接管手势速度**：`_springBackPull` 与上滑翻面吸合改用 `SpringSimulation`，将手指离开屏幕瞬间的 `_pointerVelocityY` 注入物理仿真，轻甩即走、短拉速弹。
  3. **防手势冲突**：放大态（`_currentImageScale() > 1.04`）严格锁定照片平移，完全屏蔽下拉退出与上滑翻面；竖向分流斜率判定从 `1.15` 提高到 `1.35`，避免左右高速切图误触发翻面或下拉。
  4. **轻量翻面引导**：首次进入查看器的翻面引导不再整图晃动，改为仅轻抬底部「上滑翻面」指示条与微弱光晕脉动。
  5. **视口裁切展开转场 + 方向预取**：`PhotoZoomRoute` 改用动态裁切视口展开（由源比例平滑展开为完整目标比例）并缓存主题色与 `ImageProvider`，消除结束帧跳变与重影；翻页按滑动方向优先预热前方 2 张 + 后方 1 张（并发上限 `2`，跳过已滑过的过时预热）。

### 3.3 首页 3D 叠牌：可打断实体洗牌手感（V6.0）
- **涉及文件**：`lib/widgets/card_swap_stack.dart`
- **升级方案**：
  1. 换牌总时长由 `600ms` 调优至 **`380ms`**，缩短末尾拖尾停滞感；
  2. 抽出弧线升级：前排牌下沉时增加轻盈侧向弧线（`dx: -14 * sin(pi * t)`、`rotZ: -0.06 * sin(pi * t)`），再绕后入底，消除直接“垂直穿模”的扁平感；
  3. **取消动画中硬锁**：将 `if (_swapCtrl.isAnimating) return;` 放宽为允许在进度 `>= 0.35` 后响应下一次点击直接接力切牌，高频连抽跟手如真实翻照片堆；
  4. 适当提高纵向拖拽触发阈值（`22dp -> 30dp`），减少上下滑动首页列表时的误抽牌。

### 3.4 首页进相册转场 & 全局触控反馈分级（V6.0–V6.1）
- **涉及文件**：新增 `lib/widgets/gallery_page_route.dart` · 修改 `lib/pages/home_shell_page.dart` · `lib/widgets/spring_pressable.dart`
- **升级方案**：
  1. **触控分级（V6.0）**：在 `SpringPressable` 引入 `SpringFeedbackStyle { subtle, ritual }`（默认 `subtle`）：
     - `subtle`（高频照片卡/列表项）：`0.97x` 极轻快下压（`90ms`）+ 柔和边光扫过，**不爆 8 颗碎星**，画面更清透且大幅减少无效粒子绘制；
     - `ritual`（心动星芒徽章、宝石播片钮、核心 CTA）：保留完整高折射光环与 8 颗微碎星，把高光仪式感留给核心情绪交互。
  2. **柔光景深页面路由（V6.1）**：替换首页打开相册时的默认 `MaterialPageRoute`，以 `320ms` 柔光景深动效呈现：目标相册 `scale 0.965 → 1.0` + `translateY 18dp → 0` + 淡入，后方首页同步 `1.0 → 0.97` 微缩退隐；兼顾空相册、长标题与侧滑手势返回，质感优于平淡切换且绝不产生 Hero 错位。

### 3.5 回忆剧场：局部刷新架构 + 影院级运镜提纯（V6.1）
- **涉及文件**：`lib/pages/memory_player_page.dart`
- **现状痛点**：`_onTick` 每帧调用整页 `setState()`；`TiltSensorService.instance.tilt` 包裹了整个 `Scaffold`（含顶栏 `BackdropFilter`）；`_SpeedRampCinemaLayer` 前 `400ms` 动态调整全屏 `ImageFilter.blur(sigma: 7.5 → 0)`，耗 GPU 且画面先糊后清显生硬。
- **升级方案**：
  1. **局部驱动状态拆分**：将 `_stageElapsedMs` 与 `_fadeElapsedMs` 改为 `ValueNotifier<int>`，仅驱动字幕 `_FocusRevealSubtitle`、切镜交叉淡入与拍立得进度；`MemoryPlayerPage` 主体仅在切张、切模式、暂停、显隐 HUD 时重建；将 `tilt` 监听下沉至舞台背景与视差层内部。
  2. **去除动态高斯模糊，改柔暖胶片曝光呼入**：去掉每张前 `400ms` 的动态 `ImageFilter.blur` 和急缩放，改为**柔暖光晕渐透（`0.18 → 0`）+ 稳健匀速慢推（`1.02 → 1.075`）**，横竖图及靠边人像构图全程清晰稳定、帧率显著提升。
  3. **动态照片静音连播**：宽银幕与液态梦境模式播到动态照片时同步驱动原生纹理播放实况或轻循环动图，**实况强制静音**以保持剧场环境音连贯（短于 4s 播完平稳过渡回静帧慢推）；拍立得模式仅顶层聚焦卡播放动态；`reduceMotion` 下统一降级静帧淡入淡出。
  4. **切后台恢复一致性**：切后台/锁屏自动同步暂停音频焦点、动态纹理与时钟进度；回到前台展示柔和「轻触继续」，确保画面、字幕与音效三端同步。

---

## 4. 分期详细功能与后端任务拆解

### V6.0 · 第一批任务（真实拍摄时间 + 批量整理 + 后端 P0 加固 + 核心动效）

#### 任务 A：Android 原生 EXIF 拍摄时间、相机焦段与精确导入进度
- **Android 端**（`android/app/src/main/kotlin/com/withyou/couple_photo_prototype/MediaImportController.kt`、`MainActivity.kt`）：
  1. **三级拍摄时间解析**：
     - 第 1 优先：`ExifInterface.TAG_DATETIME_ORIGINAL`（结合 `TAG_OFFSET_TIME_ORIGINAL` 解析带时区偏移时间，无偏移时保留相机记录的当地日期时间）；
     - 第 2 优先：`ContentResolver.query(uri, arrayOf(MediaStore.Images.Media.DATE_TAKEN))`；
     - 第 3 兜底：保留收录当前时间戳，并将 `takenTimeSource` 标记为 `"unknown"`（区分 `"exif"` / `"media_store"` / `"manual"` / `"unknown"`）。
  2. **轻量级 EXIF 焦段/机型提取**：尝试读取 `TAG_FOCAL_LENGTH_IN_35MM_FILM`、`TAG_F_NUMBER`、`TAG_MODEL`，生成简洁 `exifSummary`（如 `26mm · f/1.8`）；缺失时回落既有 `width×height · Digital`。
  3. **精确导入进度事件流**：选图回调获得 `uris` 后总数已完全确定，新增 `EventChannel("couple_photo_prototype/media_progress")`，在 `worker` 每处理完一张即推回 `{operationId, processed, total, succeeded, failed}`。
  4. **过期 `awaiting` 清理（后端 P0-4）**：为导入日志补齐 `createdAtMs`，扫描 `pending()` 时自动安全回收超过 24 小时且非当前 `activeId` 的 `awaiting` 日志与 `.capture.part.jpg` 孤儿临时文件。

#### 任务 B：Dart 数据模型、批量修改地点/日期与导入汇总交互
- **模型与状态层**（`lib/models/album_model.dart`、`lib/services/album_library_store.dart`）：
  1. `PhotoItem` 新增可选且 100% 向后兼容旧档的字段：`takenAtMs`、`takenTimeSource`、`exifSummary`。
  2. 「全部时光」统一按 `takenAtMs ?? createdAtMs` 倒序分组排序。
- **交互层**（`lib/widgets/album_action_sheets.dart`、`lib/pages/album_page.dart`、`lib/pages/home/home_timeline_view.dart`）：
  1. **批量导入真实进度条 + 结果清单**：导入期间展示实时张数进度（例如 `已收录 14 / 30`）；部分失败时清楚列出成功数、失败原因并直接衔接「继续上次导入 / 重试」。
  2. **单张拍摄日期/时间修正**：编辑照片弹窗加入拍摄日期与时间选择（复用 `AnniversaryDatePicker`），用户手改后强制记为 `takenTimeSource = "manual"`（优先级高于任何自动解析结果）。
  3. **多选「批量改地点 / 改日期」**：在相册多选底栏与全部时光多选底栏增加批量编辑入口，选中多张照片一键修改地点（如「青岛八大关」）或日期。

#### 任务 C：后端 P0 数据可靠性自愈与低内存取色
- **孤儿互动清理（后端 P0-2）**（`lib/services/album_library_store.dart`、`lib/services/memory_interaction_store.dart`）：
  - 在相册/照片批量删除**持久化写入确认成功后**，校验无共享路径引用，联动清理对应 `photoId` 的 `_hearts`、`_userWhispers` 与计数 Notifier，重算 `totalExtraHeartsNotifier`。
- **双备容灾与防碰撞（后端 P0-3）**（`MainActivity.kt`、`lib/services/album_library_store.dart`）：
  - `MainActivity.kt` 写盘 `Os.rename` 前备份前一版健康快照为 `$fileName.bak`；读盘捕获全部 `Exception`（不仅限 `IOException`）并提供受控容灾恢复；
  - `AlbumLibraryStore.createAlbum()` 采用 `'album_${nowMs}_${_idSeq++}'` 彻底杜绝同毫秒碰撞；为两个 JSON 快照补齐 `schemaVersion`（兼容无该字段的 V3–V5 旧档案）。
- **低内存取色与单飞调度（后端 P1-1/P1-2 前置）**（`lib/services/photo_palette_extractor.dart`、`lib/services/album_library_store.dart`）：
  - 用 `ui.ImmutableBuffer.fromFilePath(path)` 替代 `file.readAsBytes()` 全量读原图进 Dart 堆，消除批量取色 GC 锯齿；
  - 为 `_hydratePalettes()` 增加单飞队列锁，封面与当前浏览相册优先取色、分批回填。

---

### V6.1 · 第二批任务（阶段 A 动态照片与分类 + 阶段 B 离线换机、千图性能与剧场重构）

> 详细实施设计与分阶段验收清单见桌面 `与你同框-V6.1-离线换机与高级剧场方案.md`，V6.1 拆为阶段 A 与阶段 B 两个可独立验收里程碑：

#### 阶段 A：动态照片全链路与多维分类
1. **Android 原生实况与动图解析 + 单实例纹理播放**：
   - 新增 `MotionPhotoParser.kt` 与 `MotionVideoPlayerController.kt`，基于系统相册选图自动探测 `motion_photo`（XMP V1/V2 + 尾部 MP4 签名提取伴生 `.motion.mp4`）、多帧 `animated_gif` 与 `animated_webp`；提取失败优雅降级 `still`，`deletePhotoFile` 与 `pending()` 同步安全清理伴生 `.motion.mp4` 与 `.motion.part`；
   - 原生 `MediaPlayer` + `SurfaceTextureEntry` 提供单活跃实例纹理通道 `couple_photo_prototype/motion_player`。
2. **多维分类体系与网格静帧性能底线**：
   - 「全部时光」扩展 `全部 / 动态照片 / 静态照片 / 心动精选 / 有悄悄话` 筛选；含动态图相册内页新增「仅看动态」切换；首页「相册」Tab 在存在动态图时自动展示「动态瞬间」智能聚合入口（无动态图自动隐藏）；全局搜索支持「实况 / 动态 / LIVE / GIF」；
   - 网格与 3D 叠牌统一渲染静帧封面 + `LIVE` / `GIF` 极简角标，严禁列表并发循环解码。
3. **全屏看图器播放与手势解耦**：
   - 切图停稳自动播一遍实况并回落封面，点击 `LIVE` 角标可重播/暂停，原声喇叭默认静音并持久化 `motionSoundEnabled`；GIF / 动态 WebP 轻循环可点击暂停；长按继续保留「仙女棒星轨」不冲突；放大、翻面、下拉、切后台及 `reduceMotion` 立即暂停回落封面，明信片导出与飞图路由取静帧封面。

#### 阶段 B：离线换机、省空间策略、千图性能与高级剧场
1. **100% 离线整库备份导出与预览后恢复（含伴生视频）**：
   - 新增 Android `BackupArchiveController.kt` 与 Dart `BackupArchiveService`；
   - 通过 SAF `ACTION_CREATE_DOCUMENT` 后台流式导出 `.withyou`（ZIP）归档包（不整库读入内存），包含 `manifest.json`（含 `schemaVersion`、相册数、照片数、`motionPhotoCount`、校验摘要）、`library_state.json`、`memories_state.json`、全部 `user_photos/*.photo` 与伴生 `user_photos/*.motion.mp4`，界面明确提示“归档包含私密照片与悄悄话，请妥善保管”。
   - 恢复前先校验包结构、剩余存储空间与媒体/伴生视频可读性，弹窗预览待恢复数量并二次确认；任何校验失败、空间不足、损坏或用户取消均自动回滚保留原图库。
2. **超大原图策略（已定稿方案 A + 动态无损保护）**：
   - **默认保留原图不压缩**（依赖 `ImmutableBuffer.fromFilePath` 与分级解码 `PhotoDecodeTier` 压住内存峰值）；
   - 在轻量「画廊设置」面板中提供可选开关：**「省空间高清模式（长边上限 3840px · Q92）」**（默认关闭），开启后新导入的高像素静态原图（如 50MP+）在原生 `worker` 线程完成方向归正与高清限边重编码；**动态照片（`motion_photo` / `animated_gif` / `animated_webp`）强制跳过重编码原样无损保留**。
3. **千图并发与原生现代 API 治理**：
   - 为 `AlbumLibraryStore` 维护惰性 `Map<String, AlbumModel>`、`Set<String>` 路径集合与动态条目缓存，将 `albumById` 与 `containsPhotoPath` 降至 $O(1)$；照片总数达到阈值（`>= 150` 张）时把 `jsonEncode` 移入 `Isolate.run`（带快照版本号校验）。
   - `MainActivity.kt` 按版本分支升级 `AudioFocusRequest.Builder`（Android 8+）与 `VibratorManager`（Android 12+），为 `SoundPool` 补齐 `OnLoadCompleteListener` 就绪态保护与音频焦点打断回调。
4. **落地动效 3.4（`GalleryPageRoute` 柔光景深转场）与 3.5（回忆剧场局部刷新去动态模糊重构 + 动态照片静音连播）**。

---

### V6.2 · 第三批任务（往年今日 + 自定义剧场 BGM + 细节收口）

> 详细实施设计、接口契约与交叉终验清单见桌面 `与你同框-V6.2-情感仪式与细节收口方案.md`。

1. **「往年今日」与相爱里程碑时光胶囊卡（取代旧 `HomeMemoryEchoCard`）**：
   - 基于可信拍摄日期（`exif` / `media_store` / `manual`，排除 `unknown`），每日匹配月日相同且年份早于今年的回忆照片（平年 `2 月 28 日` 展示闰年 `2 月 29 日` 记忆）；里程碑拆分「整天数（`100/200/520/1000/1314`）」与「精确日历周年（规避 `365/366` 差 1 天）」并支持合并展示与按自然日收起持久化；
   - 与 V6.1「动态瞬间」遵守置顶大画报上方**最多 1 个轻槽位**规则（有胶囊时「动态瞬间」顺延至画报下方，无匹配时胶囊彻底隐藏），支持一键进大图浏览或构造虚拟合集放映回忆剧场（首页缩略图严守静帧底线）。
2. **相册专属本地剧场 BGM（含事务清理与 `.withyou` 备份联动）**：
   - 通过 SAF 挑选 `.mp3` / `.m4a` / `.ogg` / `.aac`，经 `MediaMetadataRetriever` 校验真实音轨、`<= 25 MB` 与 `3s–15min`（拦截损坏与 `.ncm/.qmc` 加密音乐），拷贝至私有 `user_audio/` 并保存友好曲名 `bgmTitle`；
   - 更换/清除 BGM 或删相册统一纳入 `_pendingFileDeletions` 事务管线安全回收（含 `user_audio/` 白名单与取消建册草稿清理）；`MainActivity.prepareAmbient` 支持同步/异步解码失败单次回落内置 `seaside_ambient.ogg` 与柔和响度；剧场内仅真实相册支持实时热切配乐（虚拟合集自动隐藏），并同步纳入 `.withyou` 离线备份范围（向下兼容 V6.1 无音频备份包）。
3. **轻优先级视觉细节收口、全链路错误码诊断与遗留清理**：
   - `lib/widgets/postcard_export_sheet.dart`：放宽悄悄话至 `maxLines: 2`（拍立得版式单条 2 行配额防溢出），画布包裹 `MediaQuery.withClampedTextScaling(maxScaleFactor: 1.1)` 并统一静帧封面解码；
   - `lib/widgets/create_album_sheet.dart`：选图取色按进场极性**深浅双向锁定**弹窗底色，仅同步校准后的点睛色 `accent` 与高对比度按钮色；
   - 新增原生 `ErrorClassifier` 统一覆盖存储/导入/音频/明信片/动态播放/备份的结构化错误码（`disk_full`、`permission_denied`、`decode_failed`、`unsupported_audio`、`io_error`）与内存 80 条脱敏环形诊断日志（支持隐藏连点版本号复制），严格不暴露私有路径；迁移生产未用的 `album_repository.dart` 至测试辅助层。

---

## 5. 数据契约与兼容性底线

1. **JSON 向后兼容**：所有新增字段（`takenAtMs`、`takenTimeSource`、`exifSummary`、`mediaType`、`motionVideoPath`、`motionDurationMs`、`hasMotionAudio`、`motionSoundEnabled`、`spaceSaverEnabled`、`schemaVersion`、`dismissedCapsuleDate`、`bgmPath`、`bgmTitle`、`customAudioCount`、`customAudioBytes`）全部为可选字段，V3–V6.1 既有本地数据升级打开 100% 零迁移报错。
2. **Channel 名称保持稳定**：继续沿用现有 `couple_photo_prototype/{storage,media,sound,haptics,tilt,wakelock}`，新增进度、动态纹理播放（`couple_photo_prototype/motion_player`）与备份通道采用增量命名，不破坏既有调用方。
3. **UI 框架规范**：全量 Dart UI 源码继续严格使用 `package:material_ui/material_ui.dart`（禁止引入 `package:flutter/material.dart`）。
4. **不破坏既有视觉**：保留“雾蓝月光银”配色、`HomeFeaturedAlbumCard` / `HomeHorizontalAlbumCard`、看图全幅展示与顶/底栏渐变护幕效果，不缩水照片画面占比。

---

## 6. 量化验收矩阵

### 6.1 自动化回归命令
```powershell
D:\Android\Flutter\bin\flutter.bat analyze
D:\Android\Flutter\bin\flutter.bat test
```
各期新增必须覆盖的测试点：
- **V6.0**：三级 EXIF 拍摄时间（含时区与缺省）解析、手动修正最高优先级、孤儿互动自动清除、同毫秒建册 ID 唯一性、`awaiting` 过期临时文件清理、看图放大锁手势与 `CardSwapStack` 35%+ 可打断连抽顺序测试。
- **V6.1**：
  - **阶段 A**：Motion Photo V1/V2 与多帧 GIF/WebP 解析及异常降级测试、伴生 `.motion.mp4` 删图联动共享保护与 `.motion.part` 过期清理、`TimelineFilter` 动态/静态筛选、相册「仅看动态」、首页「动态瞬间」显隐、看图自动播一遍/静音偏好持久化/放大锁与长按星轨无冲突测试；
  - **阶段 B**：`.withyou` 流式导出（含伴生视频）/预览/原子切换/损坏回滚事务测试、省空间限边开关行为验证（静态压缩、动态跳过）、千图 $O(1)$ 查询与隔离区编码耗时测试、剧场动态静音连播与锁屏恢复测试。
- **V6.2**：「往年今日」跨年/闰年 `2/29→2/28`/未知日期过滤/整天数与精确日历周年里程碑/首屏单槽位互斥测试、自定义 BGM 限额与加密音频拦截/`user_audio/` 事务回收/异步单次回落/虚拟合集隐藏配乐入口/`.withyou` 含音频备份兼容测试、明信片 2 行悄悄话大字体零溢出、`CreateAlbumSheet` 双向极性锁定及 `ErrorClassifier` 脱敏错误码回归测试。

### 6.2 实机与 MuMu Profile 对比基准
- 使用同一设备与 MuMu Android 15（包含 `1080×2400 @ 420dpi` 真机 20:9 比例），对比 `aec4fbb` 基线与候选版：
  - **关键录制场景**：千图画册滚动、看图连翻 30 张后下拉带速度退场、3D 叠牌连续快抽 10 次、后台取色期间滑图、回忆剧场切镜与切换三模式、开启系统「减少动态效果」全链路遍历。
  - **性能门禁**：60Hz 设备（`16.7ms/帧`）与 120Hz 设备（`8.3ms/帧`）下，重点交互的超帧预算比例与 Dart 堆峰值内存均须低于 `aec4fbb` 基线，且保持零重影、零闪白、零错卡。

---

## 7. 暂缓与非本期范围

- **暂缓：本地隐私锁（系统生物识别 + 4 位纪念日 PIN 锁）**——按本次确认结论，V6 暂不纳入隐私锁模块；若后续版本需要，可作为独立轻量门禁模块无缝接入根路由，不影响当前图库数据模型。
