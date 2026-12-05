# 《与你同框》V8.0「外净内深」全栈迭代定稿方案

- **分支与代码基线**：基于 `ui-v7-desk`（`b93e3a0`）切出的 `feat/v8.0` 分支
- **版本定位**：**外净内深 · 超级 V8.0**——100% 守住现有「阳光桌面」Apple/Muji 极净纯色视觉体验，先根治实机最高频的「选图分类不全 / 动图实况漏识别 / 加号导图步骤繁琐」三大痛点，再分期完成从“私人画廊”到“全生命周期离线情侣生活志”的大版本跨越
- **定稿日期**：2026-12-05
- **明确排除项**：不做「电影工坊 1080p MP4 短片导出」、不做云端账号/联机同步、不做破坏极净审美的重度修图滤镜
- **技术与合规红线**：
  - Flutter `3.50.1` / Dart SDK `^3.14.0`（`D:/Android/Flutter/bin`）
  - UI **严格使用 `package:material_ui/material_ui.dart`**（严禁引入 `package:flutter/material.dart`）
  - **100% 离线私密**：`allowBackup="false"`、合并后 `AndroidManifest.xml` 严格 **零 `INTERNET`、零 `ACCESS_NETWORK_STATE`、零遥测组件**
  - Android `minSdk = 24`、JVM 17、arm64-v8a 全期 APK 累计净增量控制在 **`<= 10.0 MB`**

---

## 0. 全局产品原则与「现有 UI 零破坏」铁律

V7.3「阳光桌面」已确立极高完成度的 **5 套 60-30-10 纯色高定主题**（晨光奶白 / 海盐云白 / 青瓷浅雾 / 静夜暖炭 / 月光冷灰）、`0.6px` 透光发丝描边、统一 `PureSwitch` 与硬件加速轻量转场。V8.0 的第一原则是 **“不破坏既有美感，甚至为首页做减法”**：

### 0.1 既有界面精确变动台账（透明可控）

| 界面位置 | V8.0 变动明细 | 视觉影响 |
| :--- | :--- | :--- |
| **首页「相册」主界面**（`desk_home_view.dart`） | **移除相册卡片右下角深色大圆 `▶` 播放按钮**，保持纯色极净留白；顶部刊头严守 3 图标上限、分类栏/日历纪念日徽章/往年今日胶囊均 **0 新增** | **净减法，比现版更干净** |
| **相册详情页**（`album_page.dart`） | **撤掉顶栏播放按钮与页脚「开启双模式回忆剧场」大卡片**；仅在右上角「更多」菜单保留 `剧场配乐`、`放映这本相册` 及新增 1 项 `封缄寄给 TA`；多选底栏在选中 `2–6` 张时增加 `拼图` 入口 | **净减法，浏览更纯粹** |
| **底部悬浮 Dock**（`home_floating_dock.dart`） | 由 `[相册] [照片] \| (+)` 轻扩为 **`[相册] [照片] [拾光] \| (+)`**（沿用原极净浮胶囊与 `0.6px` 描边，`<= 345dp` 窄屏自动收紧间距与非激活标签防溢出） | 全 App 仅 2 处肉眼新增之一 |
| **「照片」Tab 筛选条**（`home_timeline_view.dart`） | 横滑筛选胶囊栏新增 1 项 **`双人合照`**（端侧识图启用时生效，不换行、不增高） | 全 App 仅 2 处肉眼新增之二 |
| **底部 `(+)` 创作抽屉** | **彻底取消套娃二次弹窗**：一级直达 `从相册导入照片`（直开全分类内置选图器 + 底栏预选目标相册一步落库）、`跨时空同框拍摄`、`高定出片拼图`、`新建一本相册`、`拆封火漆信封` | 藏在抽屉内，且导图操作由 5 步 3 弹窗压缩至 2 步直达 |
| **搜索页 / 看图页 / 纪念日弹窗 / 设置页** | 搜索页空态加 1 排「智能聚落」横滑卡；看图页「更多」加 `以此图跨时空同框`、`点亮恋爱小事`（仅故地重拍配对图底部浮 `拉开时光对比` 轻胶囊）；纪念日弹窗原地增加 `公历/农历` 与 `提前提醒`；设置页增加 `桌面杂志小组件` 与 `离线智能识图` | 均藏在既有二级页/菜单内 |

### 0.2 「拾光」Tab 极净信息架构（杂志主次分层）

「拾光」作为全部时间、仪式感与回味能力的统一承接容器，采用 **1 主区 + 2×2 轻卡 + 1 底条** 的杂志主次分层布局，严守阳光桌面纯色风格与一屏半呼吸感：

```mermaid
flowchart TB
    subgraph MomentsTab["「拾光」Tab · 杂志主次分层（全页面 0 纹理纯色 + 0.6px 发丝描边）"]
        M1["顶部主区：恋爱手账月历\n• 含照片日期嵌微缩圆角静帧与 +N 等宽角标\n• 纪念日高亮圆环（公/农历统一真源）\n• 选中日期下方展开胶片横带 + 「放映这一天」轻钮"]
        subgraph Grid["中部 2×2 极净纯色四宫格轻卡（仅图标 + 标题 + 1 行动态数据，点进独立二级页）"]
            G1["恋爱 100 件小事\n例：已点亮 12 / 100"]
            G2["足迹与年度画报\n例：已点亮 6 城"]
            G3["时光胶囊信\n例：2 封待启封"]
            G4["拾光放映室\n例：配乐重温回忆（迁入原剧场）"]
        end
        M3["底部极简入口条：桌面杂志小组件（2×2 / 4×2 / 4×4 纯色皮肤预览与一键添桌）"]
    end
    M1 --> Grid --> M3
```

---

## 1. V8.0 全景路线图（实机痛点根治 + 11 大全栈模块 × 4 期闭环交付）

```mermaid
flowchart LR
    M1["V8.0-M1 · 实机体验根治 + 拾光底座\n━━━━━━━━━━━━━━━━━━\n• 【优先】内置全分类极净选图器(读完手机全相册+动图角标/筛选)\n• 【优先】MotionPhotoParser 升级(魅族/国产实况+HEIC+APNG)\n• 【优先】「+」导图零套娃压缩(5步3弹窗→2步直达)\n• 首页卡片去 ▶ 减负 & 相册页撤剧场大按钮\n• Dock 升级 [相册][照片][拾光]|(+)\n• 「拾光」杂志分层首页 + 拾光放映室\n• 原地升级 AnniversaryItem（公/农历+提醒）\n• 恋爱手账月历 + WorkManager 离线调度\n• 极净纯色 2×2/4×2/4×4 桌面杂志小组件"]
    M2["V8.0-M2 · 招牌出片双引擎\n━━━━━━━━━━━━━━━━━━\n• 「跨时空同框」CameraX 120Hz 叠影相机\n  + Sobel 轮廓线稿 + 24 套纯矢量情侣姿势\n• 故地重拍配对 + 「昔日今朝」时光拉帘对比\n• 「高定出片排版工坊」4 套招牌极净模板\n  (杂志双/三联刊 / 35mm长卷 / 拍立得 / 旧照同框)"]
    M3["V8.0-M3 · 端侧智能与百事成就\n━━━━━━━━━━━━━━━━━━\n• ML Kit Bundled 离线识图（零联网裁剪）\n• 原生 SQLite WAL + FTS5/FTS4/普通表降级\n  + 中文 2-gram 毫秒级搜索 & 8 大聚落\n• 「恋爱 100 件小事」照片点亮成就墙\n  (识图推旧照 + 抽签 + 自定义 + 战报导出)"]
    M4["V8.0-M4 · 足迹画报与火漆协作\n━━━━━━━━━━━━━━━━━━\n• EXIF GPS 离线提取 + <40KB 城市坐标库\n• 精简矢量中国省级轮廓点亮足迹地图\n  + 一键生成「年度回忆画报」高清长卡\n• 「火漆信封」.withyou-album 单册无损协作\n• 「离线时光胶囊信」火漆封印/应急启封/寄 TA"]
    M1 --> M2 --> M3 --> M4
```

| 阶段 | 核心交付模块 | 新增原生依赖 | 新增权限与合规裁剪 | APK 单架构增量（arm64-v8a） |
| :--- | :--- | :--- | :--- | :--- |
| **V8.0-M1** | **内置全分类选图器 + 国产实况/动图识别全面修复 + `+` 极速导图**；首页/相册减负、3 Tab Dock、拾光首页、拾光放映室、手账月历、公/农历纪念日离线提醒、3 尺寸纯色桌面杂志小组件 | `androidx.work:work-runtime-ktx:2.10.0` | `READ_MEDIA_IMAGES` / `READ_MEDIA_VISUAL_USER_SELECTED`（Android 13+/14+ 按需动态，拒绝自动回退系统选择器）、`READ_EXTERNAL_STORAGE`（`maxSdkVersion=32`）、`POST_NOTIFICATIONS`（API 33+ 按需）、`RECEIVE_BOOT_COMPLETED`；`tools:node="remove"` 裁剪 `ACCESS_NETWORK_STATE`/`FOREGROUND_SERVICE` | `~ +0.35 MB` |
| **V8.0-M2** | 「跨时空同框」叠影相机 + 24 套姿势 + 时光拉帘对比、「高定出片排版工坊」（4 套招牌模板） | `androidx.camera:camera-{core,camera2,lifecycle}:1.4.2`（无 `camera-view`） | `CAMERA`（按需动态）+ `camera.any required="false"` | `~ +1.0 MB` |
| **V8.0-M3** | 离线端侧智能识图（8 大聚落）、原生 SQLite WAL/FTS 中文检索、「恋爱 100 件小事」成就墙 | `com.google.mlkit:image-labeling:17.0.9`<br>`com.google.mlkit:face-detection:16.1.7` | **零新增权限**；`tools:node="remove"` 彻底移除 `datatransport` 注入的 `INTERNET`/`ACCESS_NETWORK_STATE` 与全部遥测服务 | `~ +7.5 MB` |
| **V8.0-M4** | 离线矢量足迹地图 + 年度回忆画报、「火漆信封」`.withyou-album`、「离线时光胶囊信」（含寄给 TA） | **无新增依赖**（复用 `WYE1`、ExifInterface、`WorkManager`、纯矢量 `CustomPainter`） | 仅新增限定后缀 `.withyou-album` / `.withyou-capsule` 的 `ACTION_VIEW` 过滤（严禁劫持全局 `octet-stream`） | `~ +0.2 MB`<br>（四期总计 `~ +9.0 MB`） |

---

## 2. 分期详细工程设计

### 2.1 V8.0-M1：实机选图/动图/导图三大痛点根治 + 拾光底座、月历、农历提醒、桌面小组件与界面减负

#### 优先专项 2.1.0：实机三大高频痛点根治（最先落地验证）
1. **痛点 1 根治 —— 自研「阳光桌面极净内置全分类相册选择器」（告别残废系统 Photo Picker）**：
   - **根因**：此前 `MediaImportController.kt` 在 Android 13+ 调用 AOSP `ACTION_PICK_IMAGES`（且漏设 `type = "image/*"`），国产机（如魅族 Flyme 等）仅暴露「相机/视频/屏幕截图/下载内容」4 个固定目录，完全读不到用户自建分类相册与微信/小红书/微博等目录，找图极难。
   - **原生方案**：新增 `android/.../LocalMediaGalleryController.kt` + 通道 `couple_photo_prototype/local_gallery`：
     - 按需动态申请 `READ_MEDIA_IMAGES`（Android 14+ 兼容 `READ_MEDIA_VISUAL_USER_SELECTED` 部分授权提示与一键追加权限；Android 12 及以下用 `READ_EXTERNAL_STORAGE`）；拒绝权限时无阻断回退系统选择器（并修复 `type = "image/*"` 过滤视频）。
     - 通过 `MediaStore.Images.Media.EXTERNAL_CONTENT_URI` 聚合全部 `BUCKET_ID` / `BUCKET_DISPLAY_NAME`，**完整读取手机全部相册分类**（相机、自建相册、微信、QQ、小红书、截屏、下载等），显示每本分类的封面与准确张数，支持顶栏下拉丝滑切换分类与按名称快速搜索分类。
     - 分页加载缩略图（API 29+ 走 `ContentResolver.loadThumbnail` 高速硬件缩略图缓存），千图翻页 120Hz 丝滑不卡顿；选完后直接将 `content://media/external/images/media/<id>` 原图 URI 批量送入既有 `MediaImportController.importUris(...)` 走原图零损拷入、防转码、单趟 SHA-256/dHash 与断点恢复管线！
   - **Dart UI**：新增 `lib/pages/local_media_picker_page.dart`（100% 沿用阳光桌面 5 套纯色主题与 `0.6px` 发丝描边）：
     - 顶部：分类下拉选择器（显示全部手机相册 + 张数）+ 快捷筛选胶囊 **`全部` / `实况与动图`**；
     - 网格：每张缩略图支持右下角清晰标出 **`LIVE` / `GIF` / `WEBP` / `APNG` 动图角标**，右上角带顺序勾选圈（支持 1–100 张多选），长按可预览大图与动态效果；
     - 底部栏：内置 **目标相册快捷切换胶囊**（可一键切换目标相册或原地新建相册）+ 主按钮 **`导入（N）`**。
2. **痛点 2 根治 —— 选图可见动图标记 + 全机型实况/动图识别引擎升级**：
   - **选图期实时探测**：`LocalMediaGalleryController` 对分页加载的每屏照片在后台线程池执行极速动态特征探测（带 `mediaId + dateModified` 内存缓存）：识别 `image/gif`（多帧）、`image/webp`（多帧 `ANIM`/`ANMF`）、`image/png`（多帧 **APNG `acTL`**）、以及实况照片（XMP `MotionPhoto` / `MicroVideo` / OEM 实况标识与尾部 MP4 探测），实时回推至 Flutter 网格点亮角标并支持「只看实况与动图」筛选。
   - **导入期 `MotionPhotoParser.kt` 深度加固**：
     - 修正 `isJpegEndingAtEoi` 过早短路导致部分国产机型实况图（如魅族 Flyme / 小米 / OPPO / vivo / 华为部分在尾部 MP4 后附带厂商元结构或末字节恰好为 `FF D9` 的实况 JPEG）被误判为静态图的隐患：改为**先快速检查文件头部 XMP 是否声明 `MotionPhoto`/`MicroVideo`/`LivePhoto`/三星/魅族/小米/OPPO/vivo/Google 实况标签，或是否存在超过合理 JPEG 体积的尾部载荷，仅当确认无实况特征且正常 EOI 结尾时才短路**；
     - 新增 **多帧 APNG（`MEDIA_TYPE_ANIMATED_PNG`）识别与播放支持**；
     - 新增 **HEIC/HEIF 实况容器（`mif1`/`heic` 内嵌或尾部视频轨）与国产 OEM 伴生 MP4 偏移边界容错扫描**；
     - 原图直读 `MediaStore` 原始文件字节流，彻底规避部分 ROM 的系统 Photo Picker 转码剥离实况 MP4 尾部载荷的顽疾。
3. **痛点 3 根治 —— 点击底部 `+` 导入照片流程极速化（5 步 3 弹窗 → 2 步直达）**：
   - **消灭嵌套二次弹窗**：彻底移除 `home_shell_page.dart` 中「点 `+` → 弹第 1 个抽屉选导入 → 再弹第 2 个 `showImportPhotosSheet` 选相册/相机 → 选完再弹第 3 个选目标相册」的繁琐套娃链路；
   - **首页点 `+` 极速路径**：
     - 底部 `+` 弹出的第一层纯色抽屉中，首位突出「从相册导入照片」，**点 1 下直接打开内置全分类选图器**；
     - 选图器底部栏已默认预选当前聚焦相册（或最近使用的相册，点一下可秒换/新建），勾完图点 **`导入（N）`** 一步完成归类落库（全程仅 **2 步、0 二次弹窗**）；
     - 抽屉其余并列项一级直达：`跨时空同框拍摄`（M2 接入，M1 可直连系统快拍）、`高定出片拼图`（M2 接入）、`新建一本相册`、`拆封火漆信封`（M4 接入）；
   - **相册详情页加图极速路径**：在相册详情页内点「添加照片」时，**一步直达内置全分类选图器并自动锁定当前相册**，选完即落库，零额外弹窗；
   - **断点恢复无缝兼容**：若检测到未完成的异常导入草稿，在选图器顶部以轻量提示条提供一键恢复，不再阻断主流程。

#### 核心改动与新增文件（拾光底座与减负）
- **界面减负与导航演进**：
  - `lib/pages/home/layouts/desk_home_view.dart`：移除相册卡片右下角深色大圆 `▶` 按钮及对应多余视觉占位，回归极净纯色留白卡片。
  - `lib/pages/album_page.dart`：移除顶栏「播放回忆」按钮和列表底部「开启双模式回忆剧场」大卡片；保留右上角「更多」菜单中的 `剧场配乐` 与 `放映这本相册`。
  - `lib/pages/home/home_types.dart` / `lib/pages/home/home_floating_dock.dart` / `lib/pages/home_shell_page.dart`：`HomeTab` 增 `moments`（`拾光`），Dock 升级为 `[相册][照片][拾光] | (+)` 并实现 `<= 345dp` 窄屏自适应。
- **原地升级纪念日单一真源（不另建第二套模型）**：
  - `lib/utils/lunar_calendar.dart` + `android/.../LunarCalendarEngine.kt`：双端 100% 一致的 1900–2100 年离线公农历互转与闰月算法（201 个整型位图，零外部依赖）。
  - `lib/models/anniversary_item.dart`：向后兼容新增可选字段 `calendarType`（`'solar' | 'lunar'`，默认 `'solar'`）、`isLeapMonth`（默认 `false`）、`leadDays`（默认 `[7, 1, 0]`）、`reminderEnabled`（默认 `false`），`ResolvedAnniversary` 支持公/农历统一下次发生日计算（平年无闰月时按正同月回落并清晰标注）。
  - `lib/widgets/couple_anniversary_sheet.dart`：在既有新建/编辑面板中无缝加入「公历 / 农历」切换、闰月开关与「提前提醒（7天/3天/1天/当天）」选项。
- **「拾光」首页、月历与放映室**：
  - `lib/models/rituals_model.dart`、`lib/services/rituals_store.dart`：持久化独立分舱 `rituals_state.json`（小组件偏好、并预留 M3 `bucketList` 与 M4 `timeCapsules` 插槽），接入 `CouplePhotoApp` 与 `AppLifecycleListener(onHide: flushChanges)`。
  - `lib/pages/home/home_moments_tab.dart`：按 0.2 节杂志主次分层落地——顶部「恋爱手账月历 + 当日照片胶片横带 + 一键放映当日」、中部 2×2 极净纯色四宫格轻卡（M1 激活「拾光放映室」与预置其余三卡优雅预览占位）、底部「桌面杂志小组件」轻入口。
  - `lib/pages/moments_theater_hub_page.dart`：拾光放映室二级页，支持按「单本相册 / 选中某天 / 心动精选 / 往年今日」一键进入现有 `MemoryPlayerPage` 播放并配置 BGM。
- **极净纯色桌面杂志小组件 + `WorkManager` 离线提醒**：
  - `android/.../WithYouWidgetRenderer.kt`：完全对齐阳光桌面 5 套纯色主题（`0.6px` 细线卡框、等宽天数、零脏纸纹），原图下采样 `<= 720px` 缓存至 `filesDir/widget_thumbs/`，输出 **`RGB_565` 位图**严守 Binder 1MB 红线（2×2/4×2 `<= 420×420`、4×4 `<= 480×480`，单次载荷 `< 512KB`）。
  - `android/.../WithYouAppWidgetProvider.kt`（2×2 / 4×2 / 4×4 三尺寸）+ `RitualReminderWorker.kt` + `BootCompletedReceiver.kt` + `res/layout/widget_withyou_*.xml` + `res/xml/widget_info_*.xml`。
  - `lib/widgets/widget_studio_sheet.dart`：5 套纯色皮肤实时预览、轮播范围选择、**防偷窥纯文字模式**开关、API 26+ `requestPinAppWidget` 一键添桌（不支持 ROM 优雅降级图文指引）。
  - **隐私铁律**：`widget_snapshot.json` 严格只含公开活跃照片，删除照片或移入暗室后立即刷新并抹除桌面缓存；点击小组件深链若遇全局锁先过 `VaultGatePage` 再直达目标照片。

---

### 2.2 V8.0-M2：「跨时空同框」叠影相机 + 时光拉帘对比 +「高定出片排版工坊」

#### 模块 A：「跨时空同框」叠影相机与时光拉帘
- **原生层**：
  - `android/.../OverlayCameraController.kt`：CameraX `1.4.2` 精简三件套（`camera-core`、`camera-camera2`、`camera-lifecycle`）+ `Preview.SurfaceProvider -> Flutter TextureRegistry.SurfaceTextureEntry` 120Hz 零拷贝直出纹理；监听 `SurfaceRequest.setTransformationInfoListener` 实时推送硬件旋转角与前摄镜像信息，彻底杜绝横倒/拉伸；`onPause()` 自动 `unbindAll()` 释放硬件防发热。
  - `android/.../OverlayComposeEngine.kt`：640px 灰度图 Sobel 边缘提取透明白轮廓 PNG（`< 25ms`，存于 `cacheDir/camera_cache/` 退出即清）；以及异地同框「左右无缝双拼 / 中心柔光羽化」离线高清合成落盘 `user_photos/`（复用单趟 SHA-256/dHash 与完整 EXIF）。
- **Dart 层**：
  - `lib/data/couple_pose_guides.dart`：24 套极简高审美纯矢量情侣姿势线稿（`CustomPainter` Path 定义，**0 字节图片资源增量**，覆盖海边背影/牵手侧影/街头回眸/靠肩自拍/隔空比心/咖啡馆对坐 6 大场景）。
  - `lib/pages/time_frame_camera_page.dart`：全屏取景器——半透明叠影（`15%–75%` 调节）、一键白轮廓线稿、双指微调叠影缩放/位移、水平镜像、长按对比原画面、24 套姿势横滑、复用 `TiltSensorService` 提供 `±1.5°` 水平仪微震吸附、3s/5s 倒计时自拍。
  - `lib/widgets/time_frame_result_sheet.dart`：拍后仪式面板——选保存单人原片 / 绑定故地重拍配对（写入 `PhotoItem.pairedOriginPhotoId` 与 `pairKind`）/ 生成异地双拼或羽化同框新图。
  - `lib/pages/time_curtain_compare_page.dart`：全屏「昔日今朝」时光拉帘对比页——左右丝滑拖动中轴拉手、50% 中线微震吸附、自动显示两图年份铭牌、一键导出带阳光桌面纯色装裱的高清对比长卡；原图若被删除/移入回收站/移入暗室，看图页的「拉开时光对比」轻胶囊自动安全隐藏。

#### 模块 B：「高定出片排版工坊」（V8.0 新王牌）
- **入口**：底部 `(+)` 创作抽屉「高定出片拼图」+ 相册页 & 照片 Tab 多选底栏（选中 `2–6` 张照片自动出现「拼图」按钮）。
- **精选 4 套极净招牌模板**（全部自动消费当前 5 套阳光桌面纯色主题，支持一键换底色、编辑极简标题/日期地点水印、高清无损 PNG 导出）：
  1. **极简杂志双联 / 三联刊**：大留白出版物构图 + 思源宋体标题 + 拍摄日期/地点角标 + 悄悄话短句。
  2. **35mm 胶片故事长卷**：3–6 张竖排等宽画面 + 极克制细线边框与等宽帧号（`01`–`06`）+ 顶部主题片头。
  3. **桌面拍立得拼贴**：2–4 张经典留白相纸微倾拼贴在阳光纯色桌面底布上，适合发朋友圈/小红书。
  4. **已有旧照同框合成**：无需现场重拍，直接从相册挑 2 张旧照调用原生 `OverlayComposeEngine` 做 **左右无缝双拼** 或 **中心柔光羽化同框**（支持手动拖动微调各自对齐位置与羽化宽度），既可保存到相册也可直接分享。
- **防 OOM 导出**：高分辨率画布渲染写至 `cacheDir/shared_postcards/` 临时文件，经既有 `saveFileToGallery` / `shareFile` 文件路径通道落库系统相册或唤起系统分享，绝不走大 `ByteArray` 跨 Binder 拷贝。
- **新增文件**：`lib/pages/editorial_collage_studio_page.dart`、`lib/models/collage_template_model.dart`。

---

### 2.3 V8.0-M3：100% 离线端侧智能识图 + 原生 SQLite WAL/FTS 搜图 +「恋爱 100 件小事」

#### 模块 A：离线端侧识图 & 原生 SQLite 中文检索加速
- **原生层**：
  - `android/.../OfflineVisionIndexController.kt`：基于 ML Kit Bundled（`image-labeling:17.0.9` + `face-detection:16.1.7` `PERFORMANCE_MODE_FAST`），低优单线程队列（并发 `= 1`、解码 `<= 480px RGB_565` 并立即 `recycle()`、80ms 节流、滑动/剧场/电量 `< 20%` 自动让步暂停），动态照片仅取静帧首帧；英文标签映射为 **8 大情侣高频中文聚落**（双人合照 `faceCount >= 2` / 山海风景 / 美食甜点 / 夜景星光 / 萌宠 / 鲜花植物 / 建筑街拍 / 旅途雪景）。
  - `android/.../LibrarySearchIndexDb.kt`：原生 `SQLiteOpenHelper`（WAL 模式），运行时自动探测并按 **`FTS5 -> FTS4 -> 普通表`** 三档无感降级；写库与检索双端做 **中文 2-gram 滑窗分词**（单字兜底 `LIKE`），千图搜索 `< 8ms`，支持随时从 JSON 真源幂等一键重建。
  - **Manifest 严格裁剪**：显式 `tools:node="remove"` 剥离 ML Kit `datatransport` 注入的 `INTERNET`、`ACCESS_NETWORK_STATE`、`TransportBackendDiscovery`、`JobInfoSchedulerService`、`AlarmManagerSchedulerBroadcastReceiver`。
- **Dart 层**：
  - `PhotoItem` 新增可选字段 `autoTags`、`mutedAutoTags`、`faceCount`、`aiModelVersion`。
  - `lib/models/vision_cluster_model.dart`、`lib/services/offline_vision_service.dart`、`lib/pages/vision_cluster_page.dart`：支持聚落详情浏览、长按误识图「移出此分类」永久写入 `mutedAutoTags`；搜索页空态展示 8 大聚落横滑卡（隐藏 0 张类目）；「照片」Tab 筛选栏增「双人合照」；设置页提供「离线智能识图」开关、进度条与重建入口。
  - **新增「扫描今日拍摄 & AI 智能分类选图」**（`lib/pages/today_capture_scan_page.dart` + `LocalMediaGalleryController.listMediaInRange`）：底部 `(+)` 抽屉新增一级入口「扫描今日拍摄」，一键扫描手机当天（支持切换「今日 / 近 3 天」与「隐藏截屏」）拍摄的照片，离线调用 ML Kit 实时识别并按 8 大聚落 + 其他瞬间自动分类（带每类张数、`LIVE`/`GIF`/`WEBP`/`APNG` 动图角标与「已收录」防重标记），支持按分类一键全选或勾选后底栏直选目标相册一步导入（并将已算好的 AI 标签与人脸数一并写入 `PhotoItem`）。
  - **隐私隔离**：严禁对暗室或回收站照片建索引；照片软删或移入暗室时立即从 `withyou_index.db` 剔除。

#### 模块 B：「恋爱 100 件小事」照片点亮成就墙
- **新增文件**：`lib/data/love_bucket_list_catalog.dart`（5 大篇章「四季烟火 / 远行看世界 / 两人三餐 / 深夜仪式 / 成长里程碑」× 20 条，每条含 `NO.001`–`NO.100` 与 `suggestedVisionTags`）、`lib/models/bucket_list_model.dart`、`lib/pages/love_bucket_list_page.dart`、`lib/widgets/bucket_photo_picker_sheet.dart`、`lib/widgets/bucket_poster_export_sheet.dart`。
- **核心体验**：
  - 点开未点亮条目时，选图面板顶部自动通过 `suggestedVisionTags` 推荐最多 8 张匹配旧照（识图关闭时平滑退化为近期照片），支持 1 秒绑定或跳转「跨时空同框」现拍；
  - 支持「今日灵感抽签」、自定义新增/编辑/隐藏小事、以及随时导出阳光桌面风高清成就进度长图；
  - **健壮容错**：绑定照片被移入回收站/删除时自动退化为「已纪念 · 待补选照片」温润文字态；所属相册被移入暗室且锁定时自动渲染为「已点亮 · 暗室珍藏」抽象印章，零泄密。

---

### 2.4 V8.0-M4：离线矢量足迹地图 + 年度回忆画报 + 首页 4 项极净精修 + 相机方向根治 + 恋爱百事志 2.0 +「火漆信封 × 时光胶囊信」4 阶开封与珍藏馆

> 已完整合并用户终极拍板规格（含支线审核通过的「子分类融合版」与「全部抽屉方式 C」两张视觉参考图）。

#### 模块 A：极简矢量离线足迹地图 + 年度回忆画报（V8.0 新王牌）
- **100% 离线零地图 SDK 架构**：
  - `MediaImportController.kt` 导入期同步读取 `ExifInterface.getLatLong()` 返回可选 `latitude` / `longitude`，并为老照片新增原生低优批量补读方法 `backfillPhotoGpsBatch`（仅读 EXIF 头不解码像素，千图 `< 1.5s`，拦截暗室/路径穿越）。
  - `lib/data/offline_geo_catalog.dart`（`< 40KB`）：内置 **中国 34 个省级行政区精简矢量轮廓路径** + **~380 个中国地级市及热门海外旅行地离线坐标与别名表**。
  - **双源匹配策略**：优先用 `latitude/longitude` 最近邻反查城市与省份；无 GPS 的照片自动用手动填写的 `location` 文本精确/关键词匹配城市；仍未命中的照片收纳进「秘密角落」，支持在足迹页手动一键补标城市（仅更新该图 `resolvedCity`/`resolvedProvince`）。
- **页面体验**：
  - `lib/pages/footprint_and_annual_page.dart`（从「拾光」2×2 第 2 格进入）：
    - **上半区 · 极简矢量点亮地图**：消费当前 5 套纯色主题，已去过的省份/城市以主题 `accent` 柔光点亮并标注足迹圆点，支持手势轻缩放、点击省份/城市筛选该地全部照片并按时间编年浏览；
    - **下半区 · 「年度回忆画报」生成器**：按年份一键离线汇总当年统计（全年新增照片数、足迹城市数、最常去的季节、最高频 AI 场景标签、点亮的恋爱小事数、年度最心动瞬间 Top 照片），支持浏览多页杂志简报并经 `cacheDir/shared_postcards/` 导出高清长卡 PNG 零 OOM。
  - **隐私隔离**：严格仅统计公开活跃照片，绝不计入回收站与暗室照片。

#### 模块 B：首页 4 项极净精修（`desk_home_view.dart` / `home_album_cards.dart` / `home_shell_page.dart` / `memory_search_sheet.dart`）
1. **全子分类页统一升级「融合版」**（覆盖旅行 / 日常 / 纪念日 / 美食 / 全部自定义分类）：
   - 彻底隐藏子分类中的全局纪念日卡与旧版“全部桌面相册抽屉”；
   - 有 `>= 1` 本相册时：上半区纯白大圆角总览卡（左侧 3D 可划切牌叠 `CardSwapStack` 仅切本分类精选照 + `1 / N 帧`，右侧 `<分类名>总览` 轻标、`<分类名>光影集`、`X 本分册 · N 帧`、`浏览全部<分类名>照 ›`；**唯有「纪念日」分类总台右侧额外带出一行最近纪念日倒数**）；下半区 `<分类名>分册 · 共 X 册` + 2 列等宽圆角竖版分册卡 + 末尾极轻虚线边框 `+ 新建<分类名>分册` 卡位配平；
   - `0` 本相册（空分类）时仅居中展示极净空态创建卡。
2. **「全部」Tab 抽屉升级「方式 C（分类 3D 叠牌合集卡）」**：
   - 上半区保留阳光桌面三件套；下方「全部桌面相册抽屉（`M 个分类 · 共 X 册`）」将每个非空分类折叠为 1 张带 3D 叠牌封面的横向合集卡（左最多 3 张该分类相册白边叠牌，右分类名 + 分册名摘要 + `X 册 · N 帧` 胶囊 + `>`，点击直切对应子分类 Tab；未归类收进末尾「未分类」合集卡）。
3. **彻底移除首页「相册」顶部「动态瞬间」大横条**：
   - 首页分类栏下方顶格呈现主画报大相框（仅在真正的往年今日触发回忆胶囊）；在搜索页空态智能聚落横滑卡首位补充「动态瞬间」小封面卡。
4. **闪卡升级为「1 + 2 融合 · 实体相纸微光（Silky Photo Glint）」**：
   - 流光严格裁切在**主画报封面照片圆角内部**（不扫白框与文字，抽屉小卡无扫光），45° 宽幅渐隐柔光（浅色 4 主题 `14%–16%` 柔白，静夜暖炭 `10%–12%` 微暖柔金），去掉 `0.92 -> 1.0` 切页反复弹跳，尊重 `reduceMotion`；
   - 三层防乱闪触发：① 新建/导入/拆封火漆信封回首页 `900ms` 慢掠 1 遍后立即 `clearRecentlyAddedMarkers()` 清零；② 拨牌切封面落稳 `250ms` 防抖轻掠 1 遍（`12%`, `700ms`）；③ 复用 `TiltSensorService` 首页静止可见时 `|ΔtiltX| >= 0.28` 触发 `10%–12%` 物理微光带 `2.5s` 冷却锁（静止 0 重绘，切 Tab/滚出/退后台自动暂停）。

#### 模块 C：跨时空同框相机竖屏横倒与异常角度彻底根治
- **原生与 Dart 双向修复**：`OverlayCameraController.kt` 优先采用 `TextureRegistry.createSurfaceProducer()` 并透传 `handlesCropAndRotation` 标志与真实方向，同步注册 `OrientationEventListener` 实时更新 `imageCapture.targetRotation`；`time_frame_camera_page.dart` 仅当 `!handlesCropAndRotation` 时才做旋转补偿，彻底杜绝已自动转正纹理上的二次 `RotatedBox` 90° 旋转与错误交换宽高拉伸。

#### 模块 D：「恋爱 100 件小事」仪式感防刷 + 满 100% 解锁「第二卷 · 进阶 100 件」
1. **每日限点亮 1 件（自然日 `YYYY-MM-DD`）**：当日已点亮 1 件后再点其他条目弹温润提示卡（含距明日 `HH:MM` 倒计时 +「设为明日约定」）；允许修改或撤销当天刚点亮的那 1 件并释放今日名额。
2. **一图限绑 1 件 + 四要素见证仪式**：同一张照片默认仅可绑定 1 件小事；选图后进入「点亮见证卡」（带入 EXIF 日期/地点、至少 1 句见证语、**长按 0.8 秒蓄力「盖章点亮」**生成编号票根）；本周约定当日现拍点亮叠加「现场打卡 ✨」金色徽章。
3. **三卷《恋爱百事志》体系**：第一卷《初见与烟火》（NO.001–NO.100）、**第二卷《深海与共鸣》（NO.101–NO.200，5 大进阶篇章 × 20 条，必须第一卷 100/100 才触发华丽启封解锁）**、第三卷《我们的续篇》（无限自定义）。

#### 模块 E：「火漆信封 × 时光胶囊信」深度融合、4 阶华丽开封动效与永久珍藏馆
- **原生与协议（`WaxEnvelopeController.kt`）**：复用 `WYE1` 256KB 分块 AES-256-GCM 容器协议（入口魔数 `PK\x03\x04`/`WYE1` 强校验、明文封面头 `coverMeta` 绑全局 AAD 防篡改、`< 50ms` 秒判 6 位口令），统一支持 `.withyou-album`（单册无损增量包，含 `>95MB` 3840px 分享瘦身开关、暗室默认口令、按 `sha256` 去重合并悄悄话并集与异常 100% 回滚）与 `.withyou-capsule`（寄给 TA 的锁定态时光胶囊信）；`AndroidManifest.xml` 仅限定后缀 `ACTION_VIEW`（严禁劫持全局 `octet-stream`）。
- **到期自动弹窗 + 4 阶华丽开封动效（`wax_envelope_reveal_dialog.dart`）**：
  - 写信选解封日（可一键关联公/农历纪念日）+ 4 种火漆蜡色纹样（琥珀金双心 / 酒红山海 / 松青星月 / 暖陶同框）长按盖印封印；保留「紧急提前启封（二次确认并刻录提前启封印记）」兜底；
  - 到期日打开首页柔和延迟 `400ms`（隐私锁解锁后）自动浮现立体火漆信封（右下角「稍后在拾光启封」不挡路）；
  - 120Hz `CustomPainter` + `Matrix4` 3D 透视实现 **4 阶段实体开封动效**（0–450ms 点击破蜡迸散蜡屑星尘 → 450–950ms 封口 `0° → -175°` 3D 翻开 → 950–1550ms 抽出折纸与拍立得附图 → 1550ms+ 阅读画布与永久残印，`reduceMotion` 优雅淡入）。
- **永久珍藏馆 + 月历微标 + 整库备份**：
  - 「拾光 → 时光胶囊信」（`time_capsules_page.dart`）设 **`待启封`** 与 **`已启封珍藏`** 双 Tab，已启封按年份排成「时光信笺陈列架」，支持随时重读、**一键重播 4 阶开封动效**、导出纪念长信图（经 `cacheDir/shared_postcards/` 零 OOM）、一键收录附图进公开相册；
  - 「拾光」手账月历的写信日与启封日点缀小巧**信封微标**；所有待启封/已启封胶囊信完整纳入 `rituals_state.json` 与 `.withyou` 整库备份。

---

## 3. 数据模型、持久化与 `.withyou` 整库备份全兼容契约

1. **`library_state.json`（沿用 `schemaVersion: 3`，全可选扩展零迁移报错）**：
   - `PhotoItem` 新增可选字段：`pairedOriginPhotoId`、`pairKind`、`autoTags`、`mutedAutoTags`、`faceCount`、`aiModelVersion`、`latitude`、`longitude`、`resolvedCity`、`resolvedProvince`。
   - `AnniversaryItem` 新增可选字段：`calendarType`、`isLeapMonth`、`leadDays`、`reminderEnabled`。
2. **`rituals_state.json`（新增独立状态分舱，走 `storage/writeDetailed` 原子双备）**：
   - 顶层结构：`{ "schemaVersion": 1, "widgetPreference": {...}, "bucketList": {...}, "timeCapsules": [...] }`。
   - **完整接入 `.withyou` 整库备份与 `restore_tx.json` 两阶段原子恢复事务**：旧版无 `rituals_state.json` 的备份包向下 100% 兼容；恢复完成后自动清理 `thumb_cache/`、刷新 `widget_snapshot.json`、重建 `WorkManager` 调度与 `withyou_index.db`。
3. **派生与临时文件不打入备份**：`withyou_index.db`、`widget_snapshot.json`、`widget_thumbs/`、`cacheDir/camera_cache/`、`cacheDir/shared_envelopes/` 均不进入备份包，支持按需无损重建或超期自动回收。

---

## 4. 每期必过自动化门禁与验收标准

每个里程碑（M1 / M2 / M3 / M4）完成后，**必须全部跑绿以下门禁并在 `feat/v8.0` 提交干净 Commit，随后向用户汇报验收**：

```powershell
# 1. Dart 静态分析（严格 0 error, 0 warning, 0 info）
D:\Android\Flutter\bin\flutter.bat analyze

# 2. 全量 Flutter 单元 + Widget + 集成回归测试（含既有 30+ 套件与每期新增测试）
D:\Android\Flutter\bin\flutter.bat test

# 3. Android Kotlin 编译检查
Set-Location d:\Codexapp\couple_photo_prototype\android
.\gradlew.bat :app:compileDebugKotlin

# 4. 合并后 AndroidManifest 零联网与零遥测自动化门禁
.\gradlew.bat :app:processDebugMainManifest
$manifest = Get-Content 'app\build\intermediates\merged_manifests\debug\processDebugMainManifest\AndroidManifest.xml' -Raw
if ($manifest -match 'android\.permission\.INTERNET|android\.permission\.ACCESS_NETWORK_STATE|android\.permission\.FOREGROUND_SERVICE|TransportBackendDiscovery|JobInfoSchedulerService|AlarmManagerSchedulerBroadcastReceiver') {
  throw 'OFFLINE_COMPLIANCE_VIOLATION: forbidden permission or telemetry component detected!'
}

# 5. Android 原生 JVM 纯逻辑测试脚本回归 + V8 新增脚本
Set-Location d:\Codexapp\couple_photo_prototype
powershell -ExecutionPolicy Bypass -File test\native_snapshot_read_test.ps1
powershell -ExecutionPolicy Bypass -File test\native_motion_parser_test.ps1
powershell -ExecutionPolicy Bypass -File test\native_backup_archive_test.ps1
powershell -ExecutionPolicy Bypass -File test\native_v62_audio_and_errors_test.ps1
powershell -ExecutionPolicy Bypass -File test\native_v70_vault_and_tx_test.ps1
# V8 分期新增原生 JVM 测试：
# M1: test\native_v80_lunar_and_widget_test.ps1
# M3: test\native_v80_fts_and_vision_test.ps1
# M4: test\native_v80_wax_envelope_and_capsule_test.ps1
```

### 分期验收红线摘要
- **M1**：**内置选图器完整列出手机全部分类相册且拒绝权限优雅降级；实况/GIF/WebP/APNG 在选图网格清晰标出且国产机实况导入 100% 识别不退化静态；点 `+` 导入照片 2 步直达零套娃**；首页卡片无 `▶` 且 `320dp` 窄屏 3 Tab Dock 零溢出；1900–2100 双端公农历与闰月对拍 100% 一致；`widget_snapshot.json` 绝对不含暗室与回收站照片且位图 `< 512KB`；剧场在「拾光放映室」与相册「更多」均可完整播放。
- **M2**：CameraX `SurfaceTextureEntry` 预览方向校正、权限拒绝优雅降级、Sobel 轮廓 `< 25ms`、`pairedOriginPhotoId` 删图/进暗室自动隐藏拉帘按钮；4 套高定排版模板在 5 套纯色主题下零硬编码脏色且文件路径导出零 OOM。
- **M3**：合并 Manifest 零联网权限门禁 100% 通过；SQLite `FTS5 -> FTS4 -> 普通表` 三档降级与中文 2-gram 检索测试全绿；`mutedAutoTags` 永久生效；100 件小事删图退化文字态、暗室锁态不泄图。
- **M4**：EXIF GPS 与手写 `location` 离线城市匹配准确、零地图 SDK；`.withyou-album` 与 `.withyou-capsule` 明文/加密双模式魔数校验、错口令 `< 50ms` 秒判、`sha256` 去重与异常回滚全绿；时光胶囊信到期前锁定、紧急提前启封留印记且支持寄给 TA 后到期解锁。
