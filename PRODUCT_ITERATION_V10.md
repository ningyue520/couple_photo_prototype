# 《与你同框》V10.0「同框十代 · 脱胎换骨」全栈体验重塑定稿方案

- **分支与代码基线**：基于 `origin/main`（`3300d31`，V9.0.0+901 最新收口版）快进同步的 `feat/v10.0` 分支
- **目标版本**：`10.0.0+1000`
- **版本定位**：**零功能堆砌，全维度代际体验跃升**——经过 V3 → V9 七个大版本演进，「与你同框」已积累约 11.4 万行 Dart + 2.6 万行 Kotlin + 4.5 万行测试代码。V10.0 围绕 **8 大体验战役 · 37 项核心改造**，对全站进行一次从冷启动首帧、光学变焦环级双指段落缩放、空间连续手势、摄影级 P3/Ultra HDR 看图、端侧 AI 人像构图大脑、73 页视觉大一统、旗舰 X 轴线性马达与 Foley 微音效、原生 Android 零摩擦生态，到万图级 SQLite WAL 增量底座与核心巨型文件拆骨的全栈重塑。
- **定稿日期**：2026-12-06

---

## 0. 代码库真实体验体检（基于 V9.0 `3300d31`）

| 体检维度 | V9.0 实测现状 | V10 解决目标 |
| :--- | :--- | :--- |
| **设计系统覆盖断层** | 全站 73 个页面/弹窗中仅 9 个（12%）接入 `ThemeTypography`、4 个（5%）接入 `CardOpticalSpec`、7 个（10%）接入 `AppMotion` | 100% 全站统一到同一套排印、光学受光边、柔和阴影、阻尼曲线与标准弹层 |
| **转场与反馈割裂** | 20 处裸 `MaterialPageRoute`、47 处散落 `showModalBottomSheet`、9 处残留 `showSnackBar` | 全站收口至二代可中断边缘返回 `GalleryPageRoute` + `GalleryModalSheet` + 灵动撤销 `GlassToast` |
| **冷启动双层等待** | `launch_background.xml` / `styles.xml` 写死旧暗色 `#11131A` + 每次必等 `1.35s` `IntroRitualOverlay` | 日夜自适应原生 Splash 零黑闪 + 日常 0 秒瞬入画廊（首装/纪念日自动播仪式，设置可切换） |
| **双指缩放卡顿无手感** | `home_timeline_view.dart` 单次 `_pinchTriggered` 死锁、触屏即 `setState`、反复插拔 `Transform`、`0.92..1.09` 假缩放、切列缓存键失效重解码、单薄触感 | 全新 `DetentPinchZoomStage`：5 档连续对数刻度轴、零 rebuild 物理锁定、真实双指焦点交叉融合、共享解码桶零闪卡、四阶 X 轴线性马达段落震动 + 光学刻度浮标 |
| **摄影画质与形态封印** | `main.dart` 全局锁死竖屏；未启用 Display P3 广色域与 Ultra HDR；缺胶片微缩条与上滑 EXIF 暗房卡 | 解锁看图/对比/剧场横屏（附方向锁）+ 大屏/折叠屏双栏画册 + P3/Ultra HDR + 胶片条 + 上滑 EXIF 暗房卡与 5 色票 |
| **端侧 AI 算力闲置** | ML Kit 人脸检测已存在却未持久化 `boundingBox` 焦距中心 | 零额外推理成本保存 `(focusX, focusY)`，赋能全站封面/网格/小组件防裁脸与剧场人脸感知 Ken Burns 运镜 |
| **高频摩擦与长期债** | 导入时全屏死遮罩阻塞；多选不能滑动连选；巨型单文件（5,377 行 Dart / 5,129 行 Kotlin）；全量 JSON 覆写；`Semantics` 仅 63 处；默认 Debug 签名 | 后台静默导入队列 + 滑动连选 + 拖拽排序 + SQLite WAL 增量引擎 + 领域拆骨 + 兼容式 `key.properties` 正式签名 + 自动化门禁脚本 |

---

## 1. 五条不可突破的工程与美学铁律

1. **美学边界零跑偏**：100% 守住「阳光桌面」60-30-10 低饱和极净纯色美学、`0.6px` 发丝描边、现代无衬线中文 + `WithYouMono` 精密数字、6 套纯色昼夜主题；**零脏纸纹、零过度拟物、首页零新增元素**。
2. **隐私合规绝对红线**：Debug + Release Merged `AndroidManifest.xml` 严格 **零 `INTERNET`、零 `ACCESS_NETWORK_STATE`、零 `FOREGROUND_SERVICE`、零遥测组件**，`allowBackup="false"`。
3. **老机零损覆盖兼容**：严格保留 `applicationId = "com.withyou.couple_photo_prototype"` 不变；`build.gradle.kts` 支持 `key.properties` 正式 Release Keystore 注入，未配置时平滑回退默认签名以保持老实机覆盖安装 100% 兼容。
4. **全链路数据向下兼容**：V8/V9 既有本地数据、暗室密文、火漆信封（`.withyou-album` / `.withyou-capsule`）与 `.withyou` 整库备份 100% 自动平滑迁移、零丢失。
5. **UI 与体积红线**：严禁引入 `package:flutter/material.dart`（统一 `package:material_ui/material_ui.dart`）；零新增重量级第三方 SDK，单架构 `arm64-v8a` Release APK 净增量 `<= +1.5 MB`。

---

## 2. 四期闭环交付计划（8 大战役 · 37 项改造）

### V10-M1：瞬时底盘、后台导入、SQLite WAL 底座与核心拆骨
1. **日夜自适应原生 Splash + 瞬入画廊**：重构 `values/styles.xml`（暖纸白 `#FAF8F5`）、`values-night/styles.xml`（石墨深灰 `#141416`）、`launch_background.xml` 与 `main.dart` 状态栏图标首帧亮暗自适应；`IntroRitualOverlay` 默认改为首装/纪念日触发（`AlbumLibraryStore` 持久化 `alwaysShowIntroRitual` 开关，默认 `false`，兼容既有启动测试）。
2. **后台非阻塞队列导入 + 顶部灵动呼吸进度胶囊**：新增 `BackgroundImportCoordinator` 与 `FloatingImportProgressPill`，选图确认后即刻回相册并在后台分批落盘实时渐显，零全屏锁死等待，支持取消与断点续传。
3. **速度感知自适应缩略图管线**：升级 `PhotoWarmupService`，支持滚动速度分层解码与内存告警分级降载，消除猛滑白块闪烁。
4. **SQLite WAL 增量持久化引擎（兼容自动迁移）**：新增 `LibraryStateDb.kt`（Android SQLite WAL 增量表 + JSON 双向快照桥接）与 Dart 侧透明适配层，支持大库万图级毫秒更新，100% 兼容旧 JSON 自动导入与 `.withyou` 整库备份；配套 10,000 张模拟图库性能压测基准测试。
5. **核心巨型文件领域拆骨（零行为回归）**：按清晰职责对 `album_library_store.dart`（抽离主题偏好/查询选择/清理子模块）、`VaultSecurityController.kt`、`BackupArchiveController.kt` 及超 3,000 行核心页面进行模块化拆分与解耦。
6. **正式签名兼容配置 + V10 一键自动化发布门禁脚本**：`build.gradle.kts` 接入可选 `key.properties` 正式签名；新增 `android/key.properties.example` 与 `scripts/verify_v10_release.ps1`（全自动串跑 analyze、全量 test、Kotlin 编译、全套原生 JVM 测试、Merged Manifest 隐私门禁、Release `arm64-v8a` 构建、`dexdump` R8 防删审计与归档至 `C:\Users\momo\Desktop\10.0\`）。

### V10-M2：光学变焦环级双指段落缩放、物理空间手势与摄影画质天花板
7. **★王牌★ 光学变焦环级「连续多段式双指缩放引擎」（`DetentPinchZoomStage`）**：
   - 同时赋能「全部时光（照片 Tab）」与「相册详情页网格」；
   - 5 档连续对数刻度轴 `z ∈ [0, 4]`（`2列 ↔ 3列 ↔ 4列 ↔ 月 ↔ 年`），移除 `_pinchTriggered` 单次死锁，支持不松手连续来回把玩 + 双向迟滞防抖 + 两端非线性橡胶阻力回弹；
   - 零 `setState` 自定义 `ScrollPhysics` 物理锁滚动 + 常驻 GPU `Transform` + `RepaintBoundary`；
   - 真实双指中点（Focal Point）锚定缩放 + 真实列宽比例交叉渐变融合 + 松手 `SpringSimulation` 承接残余速度矢量落槽/弹回 + 共享标准缩略图解码桶零重解码闪卡；
   - 四阶 X 轴线性马达段落震动（`preDetentTension` 蓄力微阻 → `detentSnap` 双脉冲清脆咔哒落槽 → 连跨 42ms 防黏连棘轮 → `boundaryThud` 极限低频柔撞）+ 可选机械拨盘微声效 + 极净光学刻度浮标与顶栏胶囊实时随指联动。
8. **二代全站可中断边缘跟手返回路由 + Android 14+ 预测性返回**：消灭全站 20 处裸 `MaterialPageRoute`；`GalleryPageRoute` 支持左边缘跟手滑返与中途触控打断；Manifest 启用 `enableOnBackInvokedCallback="true"`。
9. **全站「苹果照片级」滑动连选（`GridDragSelectController`）**：接入本地选图页、照片时间线与相册详情页，支持横向触发连选 + 边缘自动变速滚动 + 逐格轻触感。
10. **相册长按浮起拖拽排序 + 双击 Dock/顶栏丝滑回顶**：相册内支持手动自定义排序与“按时间排序”一键切换。
11. **灵动浮胶囊 `GlassToast` 二代 + 全站一键撤销安全网**：清除全站 9 处残留 `showSnackBar`，统一升级为带微进度条与内嵌「撤销」轻钮的顶部浮胶囊。
12. **Display P3 广色域 + Android 14+ Ultra HDR 渲染适配**：窗口动态启用广色域/HDR 显示模式。
13. **看图页底部实体胶片微缩导航条（`ViewerFilmstripScrubber`）**：120Hz 同步联动翻帧 + 表冠刻度微震 + 纯净态自动隐退。
14. **横屏沉浸看图/对比/剧场（附悬浮方向锁）+ 折叠屏/平板对开双栏精装画册**：解锁看图、幕布对比、双人剧场重力横屏，宽屏 `>= 600dp` 自动启用双栏对开布局。
15. **看图上滑「EXIF 暗房信息卡」+ 5 枚主色色票联动 + 超清渐进缩放**：单指上滑优雅呼出专业光学参数、可校正拍摄时间、离线地名与 5 色色票（点色票联动全库同色调搜图）；支持双指/精准落点双击缩放（兼容既有双击行为并提供设置偏好切换）。

### V10-M3：端侧 AI 人像构图大脑、智慧搜索与旗舰微感官工艺
16. **全站「智能人脸锚点构图」（防裁脸）**：`OfflineVisionIndexController.kt` 零额外成本持久化归一化人脸包围盒质心 `(focusX, focusY)`，按 `手动裁切 > AI 人脸锚点 > 居中` 优先级赋能首页主画报/叠牌、时间线网格、桌面 2×2/4×2/4×4 小组件、杂志拼图与里程碑海报。
17. **双人剧场「电影级人脸感知 Ken Burns 运镜」**：基于人脸坐标动态规划从环境推进至笑脸或双人温柔摇移的电影镜头轨迹。
18. **搜索代际升级（拼音/首字母 + 多维组合胶囊 + 7 色主色调找图）**：全离线轻量拼音索引表（`< 60KB`）、键入即搜高亮、叠加筛选「双人/实况/留声/悄悄话/精选/年份/城市」、点击 7 枚莫兰迪色谱点秒搜相似色调照片。
19. **导入已收录指纹识别 + 快速整理连拍清晰度最佳帧推荐**：选图页柔和角标与一键隐藏已收录，闪电筛图自动为连拍组标出清晰笑脸推荐星标。
20. **Android 11+ `VibrationEffect.Composition` 10 组 X 轴线性马达词典 + 极克制 Foley 微音效**：覆盖段落缩放、纸片翻转、火漆四阶破蜡、铜章落印、表冠棘轮、水平仪磁吸与极限柔撞；配总增量 `< 280KB` 精剪 OGG 拟音。
21. **时光重拍（CameraX）变焦/曝光手感 + 杂志拼图格内缩放/拖拽互换/磁吸辅助线**。

### V10-M4：73 页视觉大一统、原生生态直达、物理防窥与十年收官
22. **73 页 100% 设计语言大一统 + `GalleryModalSheet` 统一标准弹层**：剩余全部页面/弹窗收口至 `ThemeTypography` + `OpticalSurfaceCard` + `AppMotion`；收编全部 47 处散落底部 Sheet；统一空态矢量插画、温暖出版物短句与 `KeyboardAwareSheetWrapper` 键盘交互。
23. **系统级「分享到与你同框」（`ACTION_SEND` / `ACTION_SEND_MULTIPLE`）+ 桌面 App Shortcuts + 小组件精准直达单图 Deep-link**。
24. **物理级隐私防窥（多任务栏实时模糊遮罩 + 暗室扣桌翻转秒锁）+ 「那年今日」拾光页静默回忆卡**。
25. **存储空间可视化仪表盘 + 一键自愈体检 + 可选高清无感归档瘦身**。
26. **无障碍（Semantics & `>= 48dp` 热区）与 320dp 极窄屏 / 1.5x 大字号 / 平板双栏全覆自动化回归 + 全栈红队对抗终审**。

---

## 3. 已拍板默认项与质量门禁

1. 双指段落缩放同时赋能「全部时光」与「相册详情页网格」，默认四阶 X 轴线性马达 + 可选极轻机械微音效（服从全局静音）。
2. 冷启动默认「日夜自适应原生 Splash + 日常 0 秒瞬入画廊」，首装与纪念日自动呈现开场仪式，设置页可随时切回每次播放。
3. 严格保留原 `applicationId` 与默认老机覆盖兼容，同时支持 `key.properties` 正式 Release Keystore 注入。
4. 看图支持精准落点缩放并 100% 兼容既有双击契约（设置内支持自由切换双击缩放 / 双击比心）。
5. 首页与列表保持竖屏秩序，看图/对比/剧场解锁横屏（附方向锁），平板/折叠屏宽屏自动启用双栏精装画册。
6. 每期（M1 / M2 / M3 / M4）交付均须跑绿 `scripts/verify_v10_release.ps1` 全量门禁，于 `feat/v10.0` 干净提交并归档单架构 `arm64-v8a` Release APK 至 `C:\Users\momo\Desktop\10.0\`，命名：`与你同框_V10.0_<阶段与核心修改摘要>_<YYYYMMDD_HHmm>.apk`。
