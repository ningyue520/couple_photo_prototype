# 《与你同框》V12.0 大版本整体方案（定稿 · 全量导出）

> **项目**：`couple_photo_prototype`（与你同框）
> **定稿日期**：2026-12-06（原始定稿） / 2026-12-10（M1 落地与复审整改完成）
> **权威工作树**：`D:/Codexapp/.wt/feat-v12.0` · 分支 `feat/v12.0` · 基线 `HEAD = 3cadad9`
> **当前版本**：`12.0.0`（M1 交付 `versionCode = 5202`）
> **只读保护现场**：V11.8-5188 工作树 `C:/Users/momo/.codex/worktrees/withyou-v118-couple-followup/couple_photo_prototype`（`fix/v11.8-couple-final-blockers`）与主仓 `D:/Codexapp/couple_photo_prototype`（`feat/v11.0`）全程零触碰。

---

## 目录

- [零、V12.0 界面与交互三大铁律](#零v120-界面与交互三大铁律)
- [一、M1 · Bug 与隐患清零（B-01 ~ B-14）](#一m1--bug-与隐患清零b-01--b-14)
- [二、M2 · 120Hz 极致流畅度与内存专项（P-01 ~ P-10）](#二m2--120hz-极致流畅度与内存专项p-01--p-10)
- [三、M3 · 页面简洁度 × 极致易用性双全重构（U-01 ~ U-10）](#三m3--页面简洁度--极致易用性双全重构u-01--u-10)
- [四、M4 · V12.0 新增高价值功能（F-03 ~ F-08，已移除 F-06）](#四m4--v120-新增高价值功能f-03--f-08已移除-f-06)
- [五、底层工程治理（A-01 ~ A-05）](#五底层工程治理a-01--a-05)
- [六、五阶段执行里程碑](#六五阶段执行里程碑)
- [七、M1 实际落地结果与复审整改闭环（已完成）](#七m1-实际落地结果与复审整改闭环已完成)
- [八、交付物与门禁证据](#八交付物与门禁证据)
- [九、剩余待办与真机验收清单](#九剩余待办与真机验收清单)

---

## 零、V12.0 界面与交互三大铁律

> 贯穿全案的三条不可突破的硬红线。任何一项改动若违反其中任一条，即视为方案缺陷，必须回退重做。

1. **铁律一 · 100% 零功能缺失**
   现有全部功能、6 大拾光仪式卡、4 大双人共管板块、3 种同步通道（LAN / WebDAV / Cloud）、暗房参数色票、全套个性化与隐私微调开关，**一个都不删减、一个都不降级**。

2. **铁律二 · 高频操作步数「只减不增」**
   现在 1 步能点到的常用操作（换主题、搜照片、进设置、看暗房色票、播留声、切双人动态 / 默契挑图、开小组件），改版后 **100% 保持 1 步直达**；原本需要退出重进的操作（如两种图片对比模式切换）缩短为**同页 1 步秒切**。

3. **铁律三 · 只砍「视觉噪音与重复复读」，不砍「功能触点」**
   把同一屏幕重复出现 2~3 次的状态文字、叠了三四层的厚重胶囊边框、生硬的协议报错代码清理干净，让界面**看上去极度清爽，用起来反而比以前更快、更好找**。

---

## 一、M1 · Bug 与隐患清零（B-01 ~ B-14）

> 全部基于全仓 **346,267 行代码**（Dart 288,515 行 + Kotlin 57,752 行）逐行定位产出。共 14 项实证缺陷，已全部完成 TDD 红→绿闭环（详见第七章）。

### 1.1 发版安全与数据零丢失级（P0）

#### `B-01` Release 构建静默回退 Debug 测试签名隐患（老实机覆盖升级断档根因）

- **定位**：`android/app/build.gradle.kts:74-78`
- **实证**：未配置 `key.properties` 或环境变量时，`release` 构建自动回退 `signingConfigs.getByName("debug")`（5188 APK 带 v2 测试签名的直接原因）。一旦跨机器打包或调试证书重置，老手机覆盖安装直接报签名冲突，卸载重装会导致私有相册与暗室数据丢失。
- **修复**：正式 `release` 强制锁定持久化签名指纹（缺失即阻断构建），日常内测拆分为独立 `qaRelease` 变体，并在出包脚本自动校验证书 SHA-256。

#### `B-02` 隐私暗室转移日志（Transfer Journal）写盘失败被空 `catch` 吞没导致状态分叉

- **定位**：`lib/services/vault_store.dart:1775-1820`、`:1948-1982`、`:1500-1555`（单文件 35 处 `catch (_) {}`）
- **实证**：`updateTransferJournal(..., phase: 'completed')` 与 `completeTransferJournal(tx.opId)` 异常被空 `catch` 吞掉后，仍无条件更新内存日志并触发 `flushPendingFileDeletionsNow` 删除源明文文件。磁盘满或 I/O 抖动时，内存与磁盘事务阶段不一致，强杀重启存在回滚 / 残留分叉风险。
- **修复**：事务推进严格校验原生落盘返回值；未确认落盘前严禁提前清理内存挂起项与释放源明文删除锁，下次解锁自动幂等收敛。

#### `B-03` 双人高清原图同步跨 JNI 4 次全量字节拷贝（大图 / 批量传图 OOM 与掉帧元凶）

- **定位**：`lib/services/sync/couple_library_bridge.dart:1935-2021` + `CoupleSyncChannelController.kt` + `CoupleCryptoEngine.kt`
- **实证**：传一张 15~30MB 的 48MP 原图时，`buildSyncMediaBytes` 读入 JVM `ByteArray` → 跨 `MethodChannel` 拷进 Dart `Uint8List` → `encryptMediaBlob` 又把整块明文拷回 Kotlin 加密 → 再把整块密文拷回 Dart → 再送传输层。**单张图在 JVM + JNI + Dart 主堆产生 6~8 份全尺寸内存副本（峰值瞬时分配 120~200MB）**，批量传图极易卡顿或 OOM。
- **修复**：下沉为 **Kotlin 原生流式分块（64KB~256KB）文件加解密与流式传输管道**，Dart 主线程仅传递文件路径、staging 令牌、长度与 SHA-256，跨通道大字节数组拷贝清零。

### 1.2 核心功能失效与同步 / 存储一致性级（P1）

#### `B-04` 拼图工坊选取两张伴侣同步照片（`sync://`）合成同框时无法解析写入目录

- **定位**：`lib/pages/editorial_collage_studio_page.dart:781-821`、`:874-900`
- **实证**：当用户在拼图工坊选两张伴侣同步过来的照片（`assetPath` 为 `sync://...`，`photo.isLocalFile == false`）制作「异地旧照同框」并保存入库时，既不走 `useNativeCompose`，回退到画布保存分支调用的 `_resolveWritablePhotoLibraryDir(left, right)` 又会跳过所有 `!photo.isLocalFile` 的照片直接返回 `null`，导致无法写入应用私有图库目录。
- **修复**：新增原生标准私有导入目录查询接口兜底（无论源图是本机文件还是伴侣 `sync://` 缓存图，一律写入标准私有媒体目录并自动登记入库与双人同步）。

#### `B-05` 后台相册导入完成刷盘失败时静默吞错并误播「成功欢呼震动」

- **定位**：`lib/pages/local_media_picker_page.dart:547-556`
- **实证**：媒体选择器弹出关闭转入后台导入后，`onCompleted` 回调里 `await widget.libraryStore.flushChanges()` 被空 `catch (_) {}` 吞掉，紧接着只要 `succeededCount > 0` 就照常触发 `heart_bloom` 成功庆祝触感，磁盘满导致图库索引未落盘时用户完全被蒙在鼓里。
- **修复**：后台刷盘失败时抑制成功庆祝反馈，通过顶部灵动轻提示明确告警「存储空间不足，部分导入索引待重试保存」，并挂载持久化重试队列。

#### `B-06` 原生 `readDetailed` 与 Dart `AlbumLibraryStore` 错误协议错位（I/O 错误被误判为状态损坏）

- **定位**：`MainActivity.kt:447-501` vs `lib/services/album_library_store.dart:1079-1096`
- **实证**：Dart 侧读取 `detailed['exists']`，但 Kotlin 从未填充该键；且底层 `readStateWithWalAndBackup` 遇到瞬时 I/O 失败返回 `hasError` 时，Kotlin 第 472 行硬编码报 `CODE_CORRUPT_STATE`（状态损坏）。
- **修复**：补齐 `exists` 字段并透传真实错误分类码，瞬时 I/O 异常进入只读重试保护而非损坏报错。

#### `B-07` 开启 VPN / 代理 / 双卡时局域网连线码误选虚拟网卡 IP 与握手慢

- **定位**：`LanSyncServerController.kt` + `lan_realtime_transport.dart`
- **实证**：开启 Clash / V2Ray / 企业 VPN（`tun0`、`198.18.x.x`）或 `clat46` 接口时，候选地址易混入不可达虚拟网段导致扫码超时。
- **修复**：基于 `NetworkCapabilities` 严格剔除 `TRANSPORT_VPN` 与 `tun/ppp/clat/dummy` 接口，锁定 Wi-Fi 与热点网段；连接端对多候选 IP 执行 **220~250ms 错峰并发竞速快连**。

#### `B-08` 系统时间曾被手动调快导致 HLC 逻辑时钟「锁死未来」压制伴侣正常编辑

- **定位**：`lib/services/sync/couple_sync_merge_engine.dart` + `couple_sync_protocol.dart`
- **实证**：单侧手机若曾调快系统日期再调回，HLC 最高水位停留在未来时间戳，此后该机一切 LWW（最后写入胜出）操作永远覆盖伴侣编辑。
- **修复**：引入单调时钟与 **HLC 最大前向偏移护栏**（>15 分钟异常墙钟跳变隔离钳制 + 温和时间校准提示）；快照 `filteredCheckpointV1` 内嵌嵌套字段时钟同样钳制。

#### `B-09` 全仓 359 处空 `catch`（Dart 132 + Kotlin 227）分级清理与脱敏诊断入环

- **定位**：`couple_space_store.dart`（云会话 / 凭据清理 14 处）、`couple_sync_merge_engine.dart`（日记高亮 HLC 解析）、`couple_library_bridge.dart` 等。
- **修复**：仅允许 `close()` / `tmp.delete()` 静默；所有涉及凭据撤权清理、快照落盘、同步字段解析的异常统一记入 `DiagnosticLogService` 并走 fail-closed 重试。

#### `B-10` 全局悬浮轻提示与超长异步回调跨路由竞态修复

- **定位**：`lib/widgets/glass_toast.dart:18-123`、`couple_space_hub_page.dart`（81 处 `setState`）、`time_frame_camera_page.dart`（59 处 `setState`）。
- **修复**：消除 `GlassToast` 静态全局单实例抖动，与后台导入胶囊共享统一状态队列；为相机、扫码、SAF 导入、WebDAV 握手长链路 `await` 统一加装 `AsyncEpochGuard`，切页 / 切空间即刻作废旧回调。

#### `B-11` V11.8-5188 未提交工作树 3 项修复冻结闭环与真机实证收口

- **修复**：将 5188 工作树已通过 1003 条测试的 3 项修复（历史 Cloud 凭据冷启门控、WebDAV 提交锁与停止等待语义、SAF 合法连续点文件名放行）正式合入基线，并补齐锁屏刚亮屏时 Android Keystore 短暂未就绪的延迟重试保护。

### 1.3 写放大、机型兼容与自动化门禁级（P2）

#### `B-12` 大图库单一巨型 JSON 全量覆盖写放大（高频互动升级为轻量增量 WAL）

- **定位**：`album_library_store.dart` + `memory_interaction_store.dart`
- **修复**：万张照片规模下，点一颗红心或写一句悄悄话不再每次重写数 MB 整库 JSON，改为 **< 512B 增量 Delta WAL 追加落盘**，退后台或空闲时异步合并回主快照（100% 向下兼容旧备份格式）。

#### `B-13` 国产 Android 14–16 实况照片（小米 / OPPO / vivo / 荣耀 Live 图）与 UltraHDR 兼容加固

- **定位**：`MotionPhotoParser.kt` + `MediaImportController.kt` + `PostcardExportController.kt`
- **修复**：扩充国产 ROM 新版 XMP / MP4 尾挂偏移识别规则，实况图在温和省空间模式下严格跳过重编码防止丢动态轨道，导入与导出明信片强制归一化 EXIF 旋转方向；同时严格区分「结构化实况证据」与「普通厂商 EXIF 名」，避免静态照被误跳过省空间转码。

#### `B-14` 终结 Gradle `testDebugUnitTest = NO-SOURCE` 盲区并加入 R8 混淆存活校验

- **定位**：`android/app/build.gradle.kts`
- **修复**：补齐标准 Gradle JUnit / Robolectric 原生单测套件，并增加 `isMinifyEnabled = true` 下的 Release R8 反混淆与关键通道存活冒烟门禁。

---

## 二、M2 · 120Hz 极致流畅度与内存专项（P-01 ~ P-10）

> **硬指标**：120Hz 机型滑动与转场单帧 ≤ 8.33ms（UI P95 ≤ 3.5ms，Raster P95 ≤ 4.0ms），冷启动首屏真图直出 ≤ 350ms，后台同步几十张原图时前台滑相册零卡顿。

| 编号 | 主题 | 核心做法 |
|---|---|---|
| **`P-01`** | 常驻 `SyncWorkerIsolate`（同步全链路 JSON 编解码迁出 UI 主线程） | 把 `couple_space_store.dart`、`lan_realtime_transport.dart`、`cloud_sync_transport.dart`、`webdav_sync_transport.dart` 共 50+ 处主线程 JSON 编解码、Base64URL 与批量 HLC 校验全部迁入常驻后台 Isolate，收发大同步包时 UI 帧率纹丝不动 |
| **`P-02`** | 细粒度 `ValueListenable` 切片（终结 `ChangeNotifier` 一动全页重绘） | 改造 `AlbumLibraryStore`（41 处 `notifyListeners`）和 `CoupleSpaceStore`：按 `photoId` 订阅红心 / 悄悄话计数、按 `albumId` 订阅封面摘要、独立订阅同步进度百分比。点亮一颗红心或同步进度跳 1%，只局部重绘那 1 个小组件 |
| **`P-03`** | 39 处 `BackdropFilter` 实时模糊与 13 处常驻 `.repeat()` 动画 GPU 减负 | 列表快速滚动与页面转场期间自动冻结背景模糊采样或切为高定预烘焙半透渐变层（削减 70%+ 离屏 `saveLayer`）；所有循环呼吸灯、流光边框、微光动画在路由被遮挡、退后台或页面静止 5 秒后 100% 停表休眠；首帧后后台预热编译 3 套自定义 `FragmentProgram` 着色器 |
| **`P-04`** | 三级缩略图金字塔 + 快滑自动取消过期解码 | 快速拖拽 `TimelineFastScrubber`（速度 > 2500 px/s）仅加载 120px 极速微缩层，并立即取消已滚出屏幕的排队解码任务；停稳 120ms 内平滑叠化至 360px / 512px 清晰网格层；点击看图 0ms 复用网格已解码纹理做 Hero 过渡底图 |
| **`P-05`** | < 20KB 首屏极速摘要缓存（350ms 冷启动秒开真画廊） | 不再在 `main.dart` 首帧前阻塞苦等三大全量 JSON 仓库解析完：维护一份极小的首屏启动头缓存（主题色、在一起天数、首屏前 18 张相册封面缩略路径），冷启动第 1 帧直出真画面，全量数千张数据后台 50ms 渐进水合；同步引入 Android Baseline Profile 与原生库加载优化 |
| **`P-06`** | 看图页跟手下拉、双指缩放与 3D 翻面「零 `setState`」手势管线 | `PhotoViewerPage` 的下拉跟手位移缩放与明信片背面重力微倾直驱 `ValueNotifier<Matrix4>` → `Transform` RenderObject（跟手过程 0 子树 `build`）；陀螺仪仅在翻到明信片背面时按需开启，翻回正面立即断电退订 |
| **`P-07`** | 万张图库定高虚拟化时间轴与按内存档位自动释压 | 日 / 月 / 年时间轴建立 O(1) 预计算章节高度索引，拖动滚动条精准跟手不跳位；根据 `DeviceMemoryTier`（4G / 6G / 8G / 12G+）动态管控原图缓存，退出看图页 / 拼图工坊 / 放映室即刻释放超清大图纹理 |
| **`P-08`** | Android 原生 120Hz 高刷显示模式显式协商 + 时钟摆件低刷省电 | 在 `MainActivity.kt` 显式请求最高可用 120Hz `Display.Mode`（突破部分国产系统默认锁 60Hz），而在平板「全屏电子时钟相册」静态床头摆件态自动降至 30Hz / 60Hz 护屏省电 |
| **`P-09`** | 滑动优先的 I/O 避让调度器（Scroll-Aware IO Deferral） | 手指滑动列表或页面切换动画进行期间，自动挂起所有后台写盘、桌面小组件快照生成与离线视觉索引构建，待停稳 400ms 后再合并执行，根治「边滑边写盘掉帧」 |
| **`P-10`** | 字体子集化与包体精简守门 | 对 `WithYouMono` 等内置字体做字符子集裁剪并清理冗余资源，在功能全面增强的同时将 `arm64-v8a` 正式包体稳定压在 **26MB 以内** |

---

## 三、M3 · 页面简洁度 × 极致易用性双全重构（U-01 ~ U-10）

> 每一项都严格遵循：**砍掉视觉累赘与重复复读，但 100% 保留全部功能且常用操作步数只减不增。**

### `U-01` 首页顶栏、分类栏与悬浮 Dock

- **当前视觉噪音**：顶栏第 2 行套着厚边框胶囊 + 铅笔小标 + 硬邦邦的 `X 本 · Y 帧`，紧挨下方又是分类边框胶囊；顶部轻提示与导入进度胶囊还会上下叠排。
- **V12.0 做法**：去掉第 2 行外层冗余胶囊框与常驻铅笔图标，化为干净通透的杂志副刊头 `昵称 · 相伴 N 天`；顶部轻提示、导入进度、同屏邀请整合进**单一灵动状态槽**（不叠罗汉）；滚动时底部 Dock 仅微调轻透感，不消失不断流。
- **功能与易用性保全**：零入口隐藏——顶栏右上「搜索 / 主题换肤 / 设置」三键 1 步直达原位保留；点副刊头 1 步改纪念日保留；长按标题进暗室保留；底栏三 Tab 与 `+` 四大创作 1 步直达保留。

### `U-02` 双人共管中心（4 大工作区）

- **当前视觉噪音**：外壳顶栏有一套状态胶囊，里面的「双人空间页（8,750 行）」和「同步页（5,577 行）」各自又画了一遍重复的状态头、解绑条、设备卡，同屏复读 2~3 次。
- **V12.0 做法**：外层统一保留唯一清爽顶栏与四段切换条；彻底铲除子页面内部重复的状态复读横幅；将极低频危险项（解除绑定 / 清异常锁）收进页面底部的清爽「安全操作折叠栏」。
- **功能与易用性保全**：4 大核心板块（双人空间 / 同步备份 / 动态与回收站 / 默契挑图）顶栏 1 步秒切 100% 保留，不用去任何 `···` 菜单里翻找。

### `U-03` 同步与备份页（零黑话向导化）

- **当前视觉噪音**：LAN、WebDAV、Cloud 三大块连同「握手 / 撤权 / 通道接管」技术词平铺堆满几屏，普通用户配置网盘要手敲完整 HTTPS URL。
- **V12.0 做法**：当前启用通道置顶单卡聚焦，其余两个备用通道以简洁单行卡片排在下方（点一下原地平滑展开，首屏高度缩短 45%）；协议黑话全部改写为直白人话。
- **功能与易用性保全**：三大通道 + 三档流量策略 + 多设备挂接 + 完整自定义参数 100% 保留；并新增坚果云 / 群晖 NAS / Nextcloud 一键地址模板（小白填账号密码 10 秒连上，专家点「自定义」照样手填全参数）。

### `U-04` 「拾光」Tab（6 大仪式全保留）

- **当前视觉噪音**：顶部 4 个统计块（本月瞬间 / 纪念日 / 百事志 / 点亮城市）与下方大卡片里的数字上下重复；完整日历大网格把 6 张功能卡顶到第 2~3 屏。
- **V12.0 做法**：消除顶部重复统计块（百事志进度与点亮城市直接融合为对应卡片右上角精致徽标；纪念日融合进首屏「那年今日 / 纪念日」智能主卡）；月历支持「紧凑周视图 / 完整月历」一键轻推伸缩。
- **功能与易用性保全**：6 大功能入口（恋爱百事志 / 足迹年度画报 / 时光胶囊信 / 拾光放映室 / 我们的里程碑 / 桌面杂志小组件）100% 全部留在拾光页一级版面 1 步直达，且首屏一眼就能直接点到 6 大功能卡。

### `U-05` 看图页（无框画布 + 黄金直达位）

- **当前视觉噪音**：无悄悄话时底部也一直挂着 `上滑翻面 · 0` 文字条；更多菜单里高频项与低频项混排。
- **V12.0 做法**：不搞强制倒计时灭灯（由用户单击自主切纯享无框态）；背面为 0 条悄悄话时去掉 `· 0` 数字噪音，化为极简翻面微横线（有留言 / 未读时才点亮计数徽章）；优化 `···` 弹出面板为「顶排高频图标行 + 下方清单」。
- **功能与易用性保全**：顶栏「返回」「ⓘ 暗房参数与色票」「···」以及底栏「留声一键播录」「上滑 / 点击翻面写悄悄话」「❤️ 比心」全部 1 步直达；点开 `···` 顶排大图标一眼即点「分享 / 导出明信片 / 同框对比 / 投递桌面」。

### `U-06` 画廊设置中心（全开关保留 + 分组快跳）

- **当前视觉噪音**：3,437 行单抽屉近 20 项开关和工具从头排到尾，空间占用 5 行明细全展开，找底部功能要狂滑。
- **V12.0 做法**：升级为结构一目了然的设置面板——顶部 4 枚金刚快捷方块（最近删除 / 隐私暗室 / 全屏电子时钟 / 桌面小组件）+ 分类快速定位锚点条（外观手感 / 备份换机 / 隐私安全 / 存储空间）；存储占用默认显示 1 条彩色总览条 + 一键清缓存，点击平滑展开 5 舱明细。
- **功能与易用性保全**：原有全部近 20 项细节开关、加密整库导出 / 恢复、打开好友相册 / 时光信 100% 零删减；找任何设置从「盲滑 3 屏」变成 1~2 秒直达。

### `U-07` 图片对比 & 挑图工作台打通

- **当前视觉噪音**：「双图并排对比」与「时光卷帘对比」拆在两个独立页，想换对比方式得退出重选；三套挑图页底层手势与撤回交互不统一。
- **V12.0 做法**：将两套对比合并进同一个「同框对比舞台」，顶部分段胶囊同页 1 步互切「并排微距联动」与「时光卷帘叠影」；统一单人快筛、今日快扫与双人默契挑图的顺滑划卡手势阻尼与底部工具栏。
- **功能与易用性保全**：两种对比能力、三种挑图入口 100% 全保留，对比模式切换少走 2 步，所有挑图模式均标配「一键撤回上一张（防手滑）」。

### `U-08` 相册内页与长按拖拽多选提效

- **当前视觉噪音**：相册内页顶栏筛选与多选态工具栏文字偏挤，批量处理照片时部分常用动作要二次点更多。
- **V12.0 做法**：顶栏整合为高对比紧凑胶囊（`全部 / ❤️精选`、`按天分章`、`列数切换`）；长按滑动框选照片时，底部浮出清晰图标操作坞。
- **功能与易用性保全**：2/3/4 列双指缩放、目录浮卡快跳、回忆剧场双模式、封面裁切 100% 保留；多选底栏直接给出「全选当天 / 移入相册 / 拼图 / 移入暗室 / 分享 / 删除」1 步批处理。

### `U-09` 纪念日抽屉与里程碑纵轴双向打通

- **当前视觉噪音**：首页纪念日编辑抽屉与拾光页「我们的里程碑」各自独立，记完重要日子还要去另一处看轴。
- **V12.0 做法**：保持两处原有快捷入口不变，在纪念日抽屉底部增加「查看完整里程碑时光轴 →」一键跳转，且两边重要节点数据自动联动展现。
- **功能与易用性保全**：老习惯 0 改变，不用两边重复录入，体验自然连贯。

### `U-10` 全站弹窗归一、清爽空状态与大字号友好

- **当前视觉噪音**：部分空页面连排 4 条小字说教；窄屏 1.3x~1.5x 系统大字号下靠 `FittedBox.scaleDown` 把字硬缩得极小。
- **V12.0 做法**：空状态精简为「温暖短句 + 主操作大按钮 + 可点开的 🔒 隐私说明小标」；统一全站半屏抽屉跟手下滑关闭与按钮左右规范；窄屏大字号改用自适应舒适双行排布。
- **功能与易用性保全**：想看详细零外联隐私说明点一下小盾牌全都有；小屏与大字号模式下字迹清晰不缩水，所有按钮热区严格 ≥ 44×44dp，绝不误触。

---

## 四、M4 · V12.0 新增高价值功能（F-03 ~ F-08，已移除 F-06）

### 4.1 坚守产品纯粹度（F-01 ~ F-02）

- **`F-01` 绝不塞入破坏体验的臃肿模块**：不加陌生人社区广场、不加复杂贴纸滤镜修图台、不加签到打卡任务、不强制绑定注册云账号（单机永远开箱即用，双人永远端到端加密）。
- **`F-02` 新功能植入铁律——不增加任何复杂新一级导航**：所有新功能必须像原生能力一样生长在用户现有的顺手路径上，零学习成本。

### 4.2 定稿新增 5 项高价值功能

> **决策记录**：原方案的 `F-06`（相册一键导出有声回忆短片 1080P 60 帧 MP4，含悄悄话字幕 + 原声留声）经确认**永久移除**。理由：砍掉原生视频编码合成管线后，相册与放映室交互更纯粹，同时进一步减轻包体与发热负担。V12.0 新增功能最终定稿为下述 5 项。

#### `F-03`【整理省心】本机离线「智能出游 / 聚会一键成册」轻建议卡

- **怎么好用**：复用工程内已有的离线 GPS 城市解析 + 拍摄时间聚类 + `OfflineVisionIndexController.kt`。周末出去玩拍了几十张照片后，打开相册页顶部仅温柔浮现一张可划走的小卡：**「发现周末·杭州西湖 42 张新回忆，一键建册？」**——点一下 1 秒自动建好相册（已配对可顺手勾「共享给 TA」），再也不用一张张手选建册。

#### `F-04`【找图神速】毫秒级离线多维快搜

- **怎么好用**：升级现有 `LibrarySearchIndexDb.kt`。点开顶栏现有的 🔍 搜索按钮，不打字也能 1 步点胶囊筛出「所有录了语音的照片」或「所有写了悄悄话的照片」；打字支持「海边 2025」「猫 悄悄话」多词离线毫秒混搜，100% 本机运行不联网。
- **筛选胶囊**：有悄悄话 / 有留声 / 双方比心 / 实况 / 城市。

#### `F-05`【连接无感】已配对伴侣「同 Wi-Fi / 热点免扫码自动秒连」+ 顶栏可视化传输队列

- **怎么好用**：保留扫码 / 短码手动连线的同时，已经配对过的两台手机只要连上家里同一个 Wi-Fi 或一方开热点，打开 App 自动通过加密匿名信标静默握手同步，彻底省去每次重扫二维码的步骤。传大图期间点击顶栏同步状态胶囊，直接展开「传输明细队列（进度 18/40 · 网速 · 失败单张一键重传 · 断点续传）」，安心感拉满。

#### `F-07`【日常甜度】看图一键「投递到 TA 的手机桌面」（双人传情桌面相框）

- **怎么好用**：打通现有的 `WithYouAppWidgetProvider.kt` 桌面小组件与双人同步通道。在看图页点一下「投递到 TA 桌面」（可附一句 15 字内小纸条），伴侣手机同步后桌面小组件自动变成你刚投递的这张照片和留言，伴侣点桌面小组件直接进这张图背面给你回悄悄话。

#### `F-08`【换机刚需】旧机 → 新机「面对面局域网流式无损换机」（免双倍存储打包）

- **怎么好用**：生长在设置页「备份与换机」分区内。换新手机时不用先腾出几十 GB 空间打包巨型备份文件，新手机直接扫旧手机的换机码，局域网点对点加密流式直传全部相册、原图、实况图、悄悄话、留声、纪念日及隐私暗室分舱，传完自动逐项 SHA-256 校验，一键无缝接力。

---

## 五、底层工程治理（A-01 ~ A-05）

- **`A-01` Worktree 大收敛**：完整保留 5188 归档现场不破坏，从最新通过 1003 条测试的 `withyou-v118-couple-followup` 基线切出唯一权威的 `feat/v12.0` 主分支，终结 16 个旧 Worktree 散乱漂移。
- **`A-02` 模块化拆分万行「上帝文件」（对外接口 100% 兼容）**：将 `couple_space_store.dart`（13,611 行）、`couple_space_hub_page.dart`（8,750 行）、`couple_sync_merge_engine.dart`（7,428 行）、`couple_library_bridge.dart`（7,201 行）、`photo_viewer_page.dart`（6,818 行）以及原生 `LanSyncServerController.kt` / `CoupleSyncChannelController.kt` 按高内聚职责拆分为单文件 ≤ 1,500 行的清晰子模块，后续维护不再牵一发动全身。
- **`A-03` 双测试门禁 + R8 门禁**：Flutter 全量回归（1003+ 用例）+ 新增标准 Gradle JUnit 原生单测 + Release R8 混淆冒烟与 17 项权限清单锁死校验。
- **`A-04` 120Hz 性能与内存基准门禁**：量化验证 5,000+ 图库冷启耗时、快滑帧耗时 P95 与 25MB 原图流式同步内存峰值。
- **`A-05` 自动化溯源出包单**：构建脚本自动绑定 Git Commit、APK SHA-256、正式签名证书指纹与验收报告，彻底杜绝报告串版。

---

## 六、五阶段执行里程碑

1. **M1 · 止血与 Bug 清零底座** — 分支收敛 + 落地 `B-01`~`B-14` 全部 14 项代码缺陷、签名锁、异地 `sync://` 拼图入库修复、空 `catch` 治理与 Gradle 原生单测。**（已完成，见第七章）**
2. **M2 · 120Hz 流畅度与流式引擎升级** — 落地原生流式加密传图（`B-03` 已随 M1 完成）+ 同步后台 Isolate（`P-01`）+ 细粒度监听切片（`P-02`）+ 毛玻璃 / 动画休眠治理（`P-03`）+ 三级缩略图与 350ms 秒开（`P-04`~`P-09`）。
3. **M3 · 简洁度 × 易用性双全界面升级** — 在 100% 零功能缺失、高频操作步数只减不增的前提下，落地 `U-01`~`U-10` 全站去重降噪、向导化同步页、同页双模对比、带分组锚点的设置中心与万行 UI 拆分（`A-02`）。
4. **M4 · V12.0 高价值新功能落地** — 按定稿 5 项（`F-03`、`F-04`、`F-05`、`F-07`、`F-08`）逐项实装并补齐自动化回归测试。
5. **M5 · 体积压控与双机真机总验收出包** — 完成 `P-10` 包体瘦身（≤ 26MB）、R8 Release 打包与双机全场景验收。

---

## 七、M1 实际落地结果与复审整改闭环（已完成）

### 7.1 M1 十四项任务落地清单

| 任务 | 对应缺陷 | 状态 | 关键落点 |
|---|---|---|---|
| `m1-00` | `A-01` / `B-11` | ✅ | 切出 `D:/Codexapp/.wt/feat-v12.0`（`feat/v12.0`），同步 5188 复审后基线，原现场零触碰 |
| `m1-01` | `B-01` / `B-14` | ✅ | `build.gradle.kts` 正式签名防回退硬阻断 + `qaRelease` 变体 + Gradle JUnit `testDebugUnitTest` 套件 |
| `m1-02` | `B-06` | ✅ | `MainActivity.readDetailed` 补齐 `exists` 与真实错误分类；`AlbumLibraryStore` 引入 `StorageReadException` 契约 |
| `m1-03` | `B-02` | ✅ | `VaultStore` 转移日志落盘原子确认，未确认前不删源明文 |
| `m1-04` | `B-04` | ✅ | `EditorialCollageStudioPage` 双 `sync://` 伴侣照片拼图可写目录解析 |
| `m1-05` | `B-05` | ✅ | 后台导入 `flushChanges` 落盘失败告警 + 抑制 `heart_bloom` 误庆祝 |
| `m1-06` | `B-08` | ✅ | `HlcClock` 本机墙钟回拨重锚（`hasClockSkewDetected`）+ 远端 `+365d` 未来操作防 LWW 锁死 |
| `m1-07` | `B-07` | ✅ | VPN / Fake-IP（`198.18.0.0/15`）/ CGNAT 过滤 + `LanAddressGuard.rankCandidateHosts` 同 `/24` 优先 + 220ms 错峰并发竞速 |
| `m1-08` | `B-03` | ✅ | `CoupleSyncChannelController.kt` + `CoupleLibraryBridge` 原生单跳解密落盘快路径（`decryptAndPersistMediaBlob` + `registerSyncBlobFile`），消除明文跨通道往返 |
| `m1-09` | `B-09` | ✅ | `CoupleSpaceStore`（32 处）/ `CoupleLibraryBridge`（14 处）空 `catch` 治理，异常加载 fail-closed 阻断覆写 + 统一接入 `DiagnosticLogService` |
| `m1-10` | `B-10` | ✅ | 新增 `lib/utils/async_epoch_guard.dart`；`GlassToast` 忽略已卸载 context、构建期安全延迟、防过期 toast 误隐藏新 toast |
| `m1-11` | `B-12` | ✅ | `MemoryInteractionStore` 增量 Delta WAL（`appendMemoryDelta` / `readMemoryDeltas`）+ 阈值 Checkpoint 合并，100% 向后兼容旧 `memories_state.json` |
| `m1-12` | `B-13` | ✅ | `MotionPhotoParser.kt` + `MediaImportController.kt` 国产 Android 14–16 实况 XMP/Box 识别、省空间免重压、EXIF 方向归一化 |
| `m1-13` | 门禁 | ✅ | 全套门禁验证（见第八章） |
| `m1-14` | 交付 | ✅ | 桌面 `12.0/` 测试安装包交付（初版 3201，复审后重打 5202） |

### 7.2 Build 5201 复审整改闭环（R-01 ~ R-05）

外部复审清单 `WithYou-V12.0.0-M1-5201-Remediation.md` 共 5 项缺陷与专项复核，已全部 TDD 红→绿闭环：

| 编号 | 对应缺陷 | 级别 | 整改要点 |
|---|---|---|---|
| **R-01** | `B-12` 离线备份遗漏未合并 WAL 增量 | 发布阻塞 | `flush(forceFullCheckpoint:true)` 不再因 `_version == _persistedVersion` 短路；新增 `flushForBackupOrThrow()` fail-closed；`BackupArchiveEngine.mergeMemoriesDeltaFileIntoBytes` 归档时兜底合并残留 `memories_state.delta.ndjson` |
| **R-02** | `B-08` 同步快照 `filteredCheckpointV1` 未对嵌套时钟钳制 | 高优 | 漂移阈值 `+60s` 内正常放行；超限降级到确定性常值基线 `quarantinedFuturePhysicalMs = 1`（保证重投幂等且不随墙钟反压正常端）；`mergeFilteredSnapshot` 新增 `clampIncomingHlc` 覆盖全部嵌套字段时钟；新增 `rebasePoisonedFutureClocks` 与 `rebaseIfLocalClockRolledBack` |
| **R-03** | `B-03` 流式媒体 `encryptedFilePath` 缺统一校验 | 高优 | 来源限定 `cacheDir/sync_staging`（`canonicalFile` 防遍历 / 符号链接 / 暗室片段）；流式与字节分支共享 32 MiB 上限与 `thumb`/`voice` 魔数校验（64B 常量首部采集，O(1) 内存）；全部校验通过才原子替换目标文件，失败保留旧健康文件并清理临时文件 |
| **R-04** | `B-13` 普通国产静态照误命中厂商名被跳过省空间转码 | 中优 | 高召回 EOI 预检与省空间跳过判定解耦；`hasMotionPhotoHint` / `shouldSkipSpaceSaverTranscode` 仅认结构化实况证据（`MotionPhoto="1"`、正值视频偏移、含视频项的 `Container:Directory`）或严格实况厂商标记（`MotionPhoto_Data` / `OplusLivePhoto` / `MiLivePhoto` / `LIVE_<digits>`）；修正 `MotionPhoto="0"` 与静态 UltraHDR GainMap 误判 |
| **R-05** | `B-02` 暗室移出日志原子顺序 | 专项复核 | `_finalizeCommittedFromVaultTransfer` 与 `resumePendingTransfersIfUnlocked` 均改为先确认 `updateTransferJournal(phase:'completed')` 落盘成功，再回收 `.wyvm` 密文与暗室语音；失败保留密文并返回 `inProgress` 待幂等重放 |

---

## 八、交付物与门禁证据

### 8.1 Build 5202 测试安装包指纹

| 字段 | 实测值 |
|---|---|
| 路径 | `C:/Users/momo/Desktop/12.0/WithYou-V12.0.0-M1-5202-arm64-test.apk`（该目录仅此唯一 APK，零文档、零杂项） |
| 包名 | `com.withyou.couple_photo_prototype` |
| 版本 | `versionName = 12.0.0` / `versionCode = 5202` |
| 架构 | 单 `arm64-v8a`（`ZIP_ENTRIES = 436`，`HAS_DEX = True`） |
| 大小 | `28,943,069` 字节（`27.60 MB`） |
| SHA-256 | `61ca3cd9e668241cf3a9c71ca34a39e9e327ee84a7e7576d19661faaf6e7a5ae` |
| 签名 | APK Signature Scheme v2 验证通过（QA Debug 证书 SHA-256 `e14220148dfa1909a24075d5fd55865c742d001785484588062b83d0ce11355a`，与 5188 / 5201 QA 包同签名，支持原地覆盖升级） |
| SDK | `minSdk = 24` / `targetSdk = 36` / `compileSdk = 36` |
| 构建命令 | `WITHYOU_ALLOW_DEBUG_SIGNED_RELEASE=true flutter build apk --release --split-per-abi --target-platform android-arm64 --build-name=12.0.0 --build-number=3202` |

### 8.2 全量自动化门禁实测结果

| 门禁类别 | 命令 / 套件 | 结果 |
|---|---|---|
| Flutter 静态分析 | `flutter analyze` | **No issues found**（0 warning / 0 error） |
| Flutter M1 专项回归 | `flutter test test/v12_m1_bug_remediation_test.dart` | **15 / 15 PASS** |
| Flutter 全量回归 | `flutter test -j 2 -r compact` | **1018 / 1018 PASS** |
| Android Manifest 合并 | `./gradlew.bat :app:processReleaseMainManifest` | **BUILD SUCCESSFUL**（零越权权限、`allowBackup="false"`） |
| B-01 签名守卫 | `./gradlew.bat :app:verifyProductionReleaseSigning`（无 keystore） | **按预期拦截失败** |
| Android Gradle JUnit | `./gradlew.bat :app:testDebugUnitTest --rerun-tasks` | **13 / 13 PASS** |
| 原生 PS1 · 实况解析 | `test/native_motion_parser_test.ps1` | **29 / 29 PASS** |
| 原生 PS1 · 双人同步 | `test/native_v11_r1_couple_sync_test.ps1` | **54 / 54 PASS** |
| 原生 PS1 · V11 核心安全 / 加密 | `test/native_v11_core_test.ps1` | **64 / 64 PASS** |
| 原生 PS1 · 局域网 / WebDAV 传输 | `test/native_v11_transport_test.ps1` | **89 / 89 PASS** |
| 原生 PS1 · 离线备份归档 | `test/native_backup_archive_test.ps1` | **14 / 14 PASS** |
| 原生 PS1 · 暗室与事务引擎 | `test/native_v70_vault_and_tx_test.ps1` | **454 / 454 PASS** |

> 说明：QA 内测包使用 debug 签名属预期行为（B-01 门禁只在正式 `release` 缺密钥时硬阻断；内测通过 `WITHYOU_ALLOW_DEBUG_SIGNED_RELEASE=true` 显式放行）。

---

## 九、剩余待办与真机验收清单

### 9.1 待推进阶段

- **M2**（`P-01` ~ `P-10`，`B-03` 流式管线已随 M1 完成）— 未开始
- **M3**（`U-01` ~ `U-10` + `A-02` 拆分）— 未开始
- **M4**（`F-03`、`F-04`、`F-05`、`F-07`、`F-08`）— 未开始
- **M5**（`P-10` 瘦身 + R8 Release + 双机验收）— 未开始

### 9.2 M1 阶段真机 / 模拟器待验项（自动化层已全通过，设备侧待补证）

- **MuMu 首次冷启显示裁切专项复核**：5201 在 MuMu 实例 7 首次冷启观察到右侧裁切 / 下半屏黑（切后台返回后恢复），实例 8 覆盖升级正常。需在 MuMu 与真机实测首次冷启、横竖屏切换、切后台返回，并记录渲染后端与窗口尺寸。

| 真机编号 | 通过标准 |
|---|---|
| `T-01` | 5188 → 5202 同签名覆盖升级，旧相册、照片、暗室、悄悄话、点赞与纪念日完整保留 |
| `T-02` | 点赞和收藏后强杀再冷启数据正确；低于与跨过合并阈值的离线备份均可完整恢复 |
| `T-03` | 国产 Android 14–16 实况保留 LIVE、伴生视频及声音，竖拍方向正确；符合条件的普通静态图可正常转码 |
| `T-04` | 两张仅来自伴侣同步的照片可合成入库，重启后可见 |
| `T-05` | 同 Wi-Fi、至少一端启用 TUN 时可扫码或自动发现，1–2 秒完成握手并同步 |
| `T-06` | 双机传输 10–20 MB 原图时图库可操作，接收端原图可读且与发送端文件哈希一致，无崩溃 |
| `T-07` | 一端快一个月时正常端仍可编辑，校时重连后双方收敛 |
| `T-08` | 批量移入移出、连点提示及立即退页后，公开和暗室库一致，无残留或崩溃 |
| `T-09` | 真相机与相册二维码、真实 Cloud 凭据冷启与重连、HTTPS WebDAV 401 重授权与停止等待、双机热点配对与切换均完成 |

---

## 附：相关文档索引

| 文档 | 位置 | 用途 |
|---|---|---|
| 本方案 | `C:/Users/momo/Desktop/WithYou-V12.0.0-Overall-Plan.md` | V12.0 整体方案全量定稿 |
| 复审整改报告 | `C:/Users/momo/Desktop/WithYou-V12.0.0-M1-5202-Remediation-Report.md` | M1 复审逐项整改与门禁证据 |
| 复审输入清单 | `C:/Users/momo/Desktop/WithYou-V12.0.0-M1-5201-Remediation.md` | 外部 GPT 复审提出的 5 项缺陷 |
| V11.8 跟进修复规格 | `docs/V11_8_COUPLE_FOLLOWUP_REPAIR_SPEC.md` | 5188 阶段遗留修复规格 |
| V11 产品迭代方案 | `PRODUCT_ITERATION_V11.md` | 上一大版本设计基线 |
| 项目记忆 | `MEMORY.md` | 工程约定与历史教训 |
