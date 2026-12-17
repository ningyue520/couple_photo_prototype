# 《与你同框》V12.1 更新方案（可讨论 · 可执行草案）

> **项目**：`couple_photo_prototype`（与你同框 / WithYou）  
> **方案拟定**：反重力（Antigravity · Gemini 4 Carbon）  
> **拟定日期**：2026-12-13  
> **权威工作树**：`D:\Codexapp\.wt\feat-v12.0`（分支 `feat/v12.0`，当前基线 `HEAD = 11860f8`）  
> **只读保护边界**：主仓 `D:\Codexapp\couple_photo_prototype` 与桌面历史交付目录 `C:\Users\momo\Desktop\12.0\` 全程零触碰；本轮仅产出方案文档，不改代码、不打包。  
> **核心定位**：在 V12.0 五大里程碑（M1–M5）全面落地的基础上，**先闭环真机验收悬念与核心链路摩擦点，再按需拔插双人纯局域网高甜度体验升级**，全程严守纯局域网、零外联、零新一级导航、包体 `≤ 26.00 MB`（`26,000,000 B`）与现有功能 100% 零删减零降级铁律。

---

## 目录

1. [现状基线与风险审计](#一现状基线与风险审计)
2. [V12.1 候选更新项（共 9 项 · 三大分类）](#二v121-候选更新项共-9-项--三大分类)
3. [打包组合方案与推荐决策](#三打包组合方案与推荐决策)
4. [版本号方案、研发流水线与验收门禁](#四版本号方案研发流水线与验收门禁)
5. [硬性禁止项（不可逾越红线）](#五硬性禁止项不可逾越红线)

---

## 一、现状基线与风险审计

### 1.1 V12.0 已交付基线总结

截至 `feat/v12.0`（`12.0.0+3203`，单 `arm64-v8a` Split APK `versionCode = 5203`），V12.0 已按 M1–M5 完成代码落地、复审整改与 R8 瘦身出包：

| 里程碑 | 核心交付成果 | 自动化门禁与产物实证 | 出处文档 |
|---|---|---|---|
| **M1 · 止血与 Bug 清零** | 闭环 `B-01~B-14` 及外部复审 `R-01~R-05`：正式签名防静默回退守卫、暗室转移日志原子顺序、原生单跳流式加密落盘（`B-03`）、双 `sync://` 伴侣照拼图入库、HLC 未来时钟隔离钳制与校时收敛、`MemoryInteractionStore` 增量 Delta WAL 与备份强制合并、国产 Android 14–16 实况结构化识别。 | `1018` Flutter 单测 + `13` JUnit + `704` 原生 PS1 全绿；交付 `5202` 测试包。 | `docs/V12_0_0_OVERALL_PLAN.md` §一/§七、`docs/V12_0_0_M1_5202_REMEDIATION_REPORT.md` §二/§三 |
| **M2 · 120Hz 流畅度与内存专项** | 落地 `P-01~P-09`：常驻 `SyncWorkerIsolate` 后台 JSON 编解码、Store 细粒度 `ValueListenable` 切片、快滑模糊抑制与 5s 静止动画休眠、`120px SCRUB` 三级微缩图与可取消并发解码闸门、`< 20KB` 首屏极速摘要（暗室硬隔离）、看图背面按需陀螺仪、万图 `O(1)` 虚拟索引、平板时钟 30/60Hz 低刷省电、滑动优先 I/O 避让。 | `1031` Flutter 单测 + `16` JUnit 全绿；新增 `M2PerformanceGateTest`。 | `docs/V12_0_0_M2_5203_TEST_AND_REVIEW_GUIDE.md` §二/§五 |
| **M3 · 极简易用重构与纯局域网化** | 落地 `U-01~U-10` 与 `A-02`：全站去除重复状态横幅、顶部单一灵动状态槽、同页双模图片对比、三种挑图统一真撤回、无日期老照片按真实拍摄日全选、看图/多选原生系统分享、`>= 44dp` 热区与小屏 6 入口首屏全可达；**彻底移除 UI 层与 `lib/main.dart` 全部网盘/云同步入口**；将 7 个万行巨型文件拆分为 64 个 `≤ 1500` 行高内聚模块（最大 1498 行）。 | `1050` Flutter 单测 + `704` 原生 PS1 全绿；UI 层网盘关键词命中为 `0`。 | `docs/V12_0_0_M3_TEST_AND_REVIEW_GUIDE.md` §一/§二/§三 |
| **M4 · 五大高价值新功能** | 落地定稿 5 项新功能（`F-06` 已永久移除）：`F-03` 离线智能出游/聚会一键成册建议卡、`F-04` 毫秒级离线多维快搜（交集过滤 + 防陈旧索引）、`F-05` 已配对同 Wi-Fi/热点免扫码秒连 + 6 位短码 + 顶栏传输队列与重试、`F-07` 看图一键「投递到 TA 手机桌面」（`≤ 15` 字小纸条 + 点击直达背面）、`F-08` 面对面局域网流式无损换机（免双倍打包、便携历史留声连播与只读交换日记迁移）。 | `1060` Flutter 单测 + `19` JUnit + `712` 原生 PS1 全绿。 | `docs/V12_0_0_M4_TECH_SPEC.md` §Implementation map / §Verification |
| **M5 · 体积压控与 R8 出包** | 落地 `P-10`：按 `tier1a_contours` 保守档剔除未启用高精度/轮廓人脸子模型（省 `2.25 MB`）、`WithYouMono` 三字重去 Hinting（省 `~14 KB`）、收敛 R8 `proguard-rules.pro` 与 `kotlin_builtins` 元数据；`arm64-v8a` R8 `qaRelease` 成包由 `27,775,137 B` 降至 **`25,460,010 B`（`25.46 MB` / `24.28 MiB`）**，稳守 `≤ 26.00 MB` 十进制硬红线。 | `1060` Flutter + `21` 离线 JUnit + `712` 原生 PS1 全绿；17 项权限白名单、`allowBackup=false`、58 核心类存活验证通过。 | `docs/V12_0_0_M5_PLAN.md` §一/§二、`docs/V12_0_0_M5_QA.md` §本机出包记录 |

---

### 1.2 已知剩余风险（附文档出处）

1. **`[P0 最高风险]` ML Kit 裁剪后真机离线人脸识图「静默降级」未消警**
   - **风险机理**：M5 移除了 `assets/models_bundled/` 下的 3 个 `ACCURATE` 模型与 `contours.tfl`。由于 `OfflineVisionIndexController.kt:268, 298-314` 对初始化与推理解析做了 `try-catch` 兜底降级，若 `libface_detector_v2_jni.so` C++ 层在部分真机 ROM 上做全量捆绑文件预开校验，App 不会崩溃，但会静默把 `mlKitSupported` 置为 `false`，导致人物裁剪焦点与人像聚类悄然失效。
   - **文档出处**：`docs/V12_0_0_M5_PLAN.md` §2.1 & §5.3 `R-M5-01`；`docs/V12_0_0_M5_QA.md` §测试内容 1 & L34；`MEMORY.md` L26。
2. **`[P0 发版阻塞]` 正式生产签名证书未配置，且跨证书升级存在签名冲突断档风险**
   - **风险机理**：截至 M5 交付的全部历史包（`5188`、`5202`、M2–M5 `5203`）均使用 QA Debug 证书签名（SHA-256：`e1422014...1355a`），生产 `key.properties` 尚未注入；正式生产证书包无法直接 `adb install -r` 覆盖 QA 测试包（系统将报 `INSTALL_FAILED_UPDATE_INCOMPATIBLE`）。同时 M2–M5 连续四次交付共用同一 `versionCode = 5203`，尚未在实机执行递增版本码覆盖升级演练。
   - **文档出处**：`docs/V12_0_0_M5_PLAN.md` §3.2 & §5.3 `R-M5-02`；`docs/V12_0_0_M5_QA.md` §本机出包记录 L28。
3. **`[P1 体验风险]` 局域网断点续传状态仅驻留内存，杀后台或缓存逐出即归零重传**
   - **风险机理**：当前 `F-05` 部分传输分片缓冲为有界内存态（`lan_realtime_transport.dart:3660, 4741`）。传输数十张 20–30 MB 原图期间，一旦任一端息屏被国产系统杀后台、App 重启或超时逐出，已传分片丢失，必须从第 0 片完整重传。
   - **文档出处**：`docs/V12_0_0_M4_TECH_SPEC.md` §Acceptance boundaries L28；`MEMORY.md` L23。
4. **`[P1 体验风险]` 面对面换机（`F-08`）遇缺失伴侣原图硬阻断无前置引导，且传输期无确定进度与防息屏保护**
   - **风险机理**：旧机若含尚未下载到本地的伴侣共享原图（`sync://` 仅缩略图态）或不可读录音，`F-08` 会直接中止迁移，用户难以定位缺哪几张、也无法一键拉齐；同时 `_LanMigrationCodeDialog`（`lib/widgets/settings/settings_backup_dialogs.dart:42-67`）仅展示无限进度条、未挂载 `WakelockService`，几十 GB 大图库传输途中自动息屏极易导致 Socket 断流重来。
   - **文档出处**：`docs/V12_0_0_M4_TECH_SPEC.md` §Implementation map L24 & §Remediation self-review L55；`MEMORY.md` L24–L25。
5. **`[P1 显示风险]` 首次冷启偶发视口裁切 / 下半屏黑待真机复核**
   - **风险机理**：M1 Build `5201` 曾在 MuMu 实例 7 首次冷启出现右侧裁切/下半屏黑（切后台返回恢复），异形屏真机首次冷启、横竖屏旋转与 1.5x 系统大字号尚未完成实机闭环取证。
   - **文档出处**：`docs/V12_0_0_OVERALL_PLAN.md` §9.2；`docs/V12_0_0_M1_5202_REMEDIATION_REPORT.md` §五 L162。

---

### 1.3 未完成真机验收项清单（附文档出处）

因构建机无在线 ADB 物理设备，V12.0 自动化测试虽 100% 通过，但以下设备侧实测项仍全部处于**待执行**状态：

- **M5 双机十组全场景真机验收（`AC-01` ~ `AC-10`）**：
  1. `AC-01`：导入真实正脸/双人/宠物/海边照，实证 `OfflineVisionIndexController.analyzeBatch` 返回 `supported == true && faceCount >= 1`，核验 `WithYouMono` 排印与 8 个 `.ogg` 音效/海浪声；
  2. `AC-02`：同签名原位覆盖升级（旧相册/暗室/互动/配对态零丢失）与全站零网盘入口、未配对零广播核验；
  3. `AC-03`：同 Wi-Fi / 个人热点 1–3s 自动秒连、Clash/V2Ray TUN 代理抗干扰、6 位短码、30 张 15–25MB 原图断网 5s 续传与双端 SHA-256 一致；
  4. `AC-04`：`F-07` 三尺寸桌面小组件投递渲染（16 字拦截 / 15 字含 Emoji 放行）、点击直达照片背面、隐藏/入暗室即时撤下；
  5. `AC-05`：`F-08` 面对面换机 50% 断网不伤目标机原库、旧码失效、单图双留声顺序连播、交换日记只读无旧配对、暗室进出录音独立加密 ID 完好；
  6. `AC-06`：`F-03` 建议卡跨重启免打扰与默认私有建册、`F-04` 多维胶囊交集与删留言即时消隐；
  7. `AC-07`：5,000+ 图库 120Hz 快滑 `gfxinfo` 帧耗时 `P95 ≤ 8.33ms`、边收大图边滑零卡顿、10 轮进退重型页 `meminfo` 无泄漏；
  8. `AC-08`：5 轮强杀冷启 `am start -W` 首屏 `≤ 350ms`、零暗室闪出、横竖屏与 1.5x 大字号无裁切挤压；
  9. `AC-09`：看图正/背/退三态 `sensorservice` 陀螺仪订阅 `0 → 1 → 0`、静止 5s 动画休眠、平板时钟 30/60Hz 降刷、锁屏 30 分钟 `0 WAKE_LOCK`；
  10. `AC-10`：双 `sync://` 伴侣照拼图入库与分享、明信片导出 EXIF 方向、默契挑图末张/结果页真撤回、国产 Live 图省空间保原声、+30 天时差收敛、20 张暗室批进出一致性。
  - **文档出处**：`docs/V12_0_0_M5_PLAN.md` §4.2 `AC-01~AC-10`；`docs/V12_0_0_M5_QA.md` §测试内容 1–10 & L34；并覆盖 `docs/V12_0_0_OVERALL_PLAN.md` §9.2 `T-01~T-08` 及 `T-09` 纯局域网子集（原 `T-09` 中 Cloud/WebDAV 外部服务项已随 M3 去网盘决策废止，见 `docs/V12_0_0_M3_TEST_AND_REVIEW_GUIDE.md` §二.1）。

---

### 1.4 现存技术债（附文档出处与代码核验）

1. **底层 WebDAV / Cloud 历史代码与 R8 保活残留**：M3 已清空 UI 层与生产入口网盘逻辑，但为在 M5 发版前保持历史传输测试套件不动，底层仍保留 `WebDavSyncController.kt`、`CoupleSyncChannelWebDavAndEventsExt.kt`、`lib/services/sync/webdav_sync_transport.dart`、`cloud_sync_transport.dart`、`onConnectWebDav` 等可选参数，且 `android/app/proguard-rules.pro:92-95,106` 仍在保活上述类（出处：`docs/V12_0_0_M5_PLAN.md` §2.5 L196；`docs/V12_0_0_M3_TEST_AND_REVIEW_GUIDE.md` §四 L95）。
2. **少数设置/备份/分类弹窗尚未与画廊视觉规范完全归一（`U-10` 尾项）**：只读巡检 `lib/widgets/settings/settings_backup_dialogs.dart:42,149,463`、`lib/widgets/gallery_settings_sheet.dart:598,1171,1478`、`lib/widgets/category_manager_sheet.dart:147` 仍存在原生 `AlertDialog` / `TextButton` / `FilledButton`，尚未全部替换为温润统一的画廊卡片弹窗与 `GalleryModalActionRow`（对照 `docs/V12_0_0_OVERALL_PLAN.md` §三 `U-10`）。
3. **双人局域网共享相册尚未同步实况照片（Live Photo）动态轨**：代码核查 `CoupleSyncChannelSpec.kt:34`（仅 `thumb / original / voice`）与 `couple_library_bridge_part_02.dart:90-98` 证实，伴侣共享的实况照片在接收端落盘后未自动解包挂载内嵌动态视频轨，也未传输独立 `motionVideoPath`，在伴侣手机上退化为静态照片。
4. **细粒度切片 Notifier 长期惰性清理与 V12 专属出包脚本缺位**：`AlbumLibraryStore._albumRevisionNotifiers` 与 `CoupleSpaceStore._photoSyncBadgeNotifiers` 在高频增删后的回收审计项（出处：`docs/V12_0_0_M2_5203_TEST_AND_REVIEW_GUIDE.md` §三.2），以及 `scripts/` 目录下仅有 `verify_v10_release.ps1`、`verify_v11_release.ps1`，尚缺固化 M5 8 项二进制硬校验的 `verify_v12_release.ps1`（出处：`docs/V12_0_0_M5_PLAN.md` §3.4）。

---

## 二、V12.1 候选更新项（共 9 项 · 三大分类）

> **全局硬约束**：以下 9 项候选 **100% 不上云/网盘、不新增任何一级导航、不删减/不降级现有功能、0 新增 Android 权限（严守 17 项白名单）、0 新增第三方库依赖**；已永久移除的 `F-06`（有声回忆短片 MP4 合成）绝不纳入。

### 候选总览表

| 编号 | 分类 | 候选名称 | 工作量 | 风险 | 新增权限/依赖 |
|---|---|---|---|---|---|
| **`C-01`** | 现有功能修复与打磨 | 真机首轮验收排雷闭环：ML Kit 识图健康自检 + 冷启视口防裁切加固 | **低** | 低 | 否 |
| **`C-02`** | 现有功能修复与打磨 | 局域网大图跨重启持久化断点续传（`sync_staging` 磁盘分片暂存） | **中** | 低～中 | 否 |
| **`C-03`** | 现有功能修复与打磨 | 底层历史网盘死代码与 R8 保活清退 + 残余原生弹窗归一 + V12 门禁脚本 | **中** | 低 | 否 |
| **`C-04`** | 体验增强 | `F-08` 面对面换机「就绪预检 + 一键补齐伴侣原图 + 确定进度防息屏护航」 | **中** | 低 | 否 |
| **`C-05`** | 体验增强 | `F-03` 智能成册「选片微调预览 & 多建议横滑」+ `F-04` 搜索结果原地多选批处理 | **中** | 低 | 否 |
| **`C-06`** | 体验增强 | `F-07` 桌面传情升级：「传情纸条匣历史回看 + 明信片背面一键回投」 | **低** | 低 | 否 |
| **`C-07`** | 新功能 | 双人共享相册「实况照片（Live Photo）有声动态完整同步」 | **高** | 中 | 否 |
| **`C-08`** | 新功能 | 「声纹拍立得」留声明信片与相册多选批量 4×6 实体冲印卡导出 | **中** | 低～中 | 否 |
| **`C-09`** | 新功能 | 双人局域网同屏共赏（Co-View）「同步翻面共读悄悄话 & 同频共听留声」 | **中** | 低～中 | 否 |

---

### 2.1 第一类：现有功能修复与打磨（`C-01` ~ `C-03`）

#### `C-01` 真机首轮验收排雷闭环：ML Kit 识图健康自检 + 冷启视口防裁切加固

- **要解决的痛点 / 带来的价值**：直接消除 V12.0 最大的两项真机待验隐患——防止 M5 模型裁剪在部分国产 ROM 上触发 `OfflineVisionIndexController` `try-catch` 静默失灵而无人察觉；同时修复首次冷启在窗口 `MediaQuery` 尺寸尚未稳定帧偶发的右侧裁切/下半屏黑（MuMu 实例 7 现象），并顺手为细粒度切片 Notifier 补齐相册/照片删除后的惰性释放。
- **用户能看到的变化**：
  1. 首次安装冷启动、折叠屏/异形屏切后台返回及横竖屏旋转时，画廊首帧 100% 铺满无黑边、无跳动；
  2. 设置抽屉「存储空间」展开明细底部新增一行直白状态：**「本机离线智能识图：正常（已索引 X 张） · 重新扫描」**，若设备环境异常可一目了然并支持一键自愈重扫。
- **涉及模块与文件范围**：
  - Android 原生：`android/app/build.gradle.kts`（实机核定 `withyouSlimFaceModelsTier` 最优稳态档位）、`OfflineVisionIndexController.kt`、`MainActivity.kt`；
  - Flutter 层：`lib/main.dart`、`lib/widgets/app_responsive_stage.dart`、`lib/services/offline_vision_service.dart`、`lib/widgets/gallery_settings_sheet.dart`、`lib/services/album_library_store.dart`、`lib/services/sync/couple_space_store.dart`。
- **工作量**：**低**
- **风险与回退办法**：若真机 `AC-01` 发现 `tier1a_contours` 在特定 ROM 触发 `supported=false`，1 行构建参数切回保留 `contours.tfl`（配合 `C-03` 死代码瘦身仍稳控 `< 26.00 MB`）；视口尺寸兜底仅监听首帧零尺寸跳变，可独立 `git checkout` 单点回退。
- **是否新增权限或依赖**：**否**。

---

#### `C-02` 局域网大图跨重启持久化断点续传（`sync_staging` 磁盘分片暂存）

- **要解决的痛点 / 带来的价值**：解决 `docs/V12_0_0_M4_TECH_SPEC.md` 明确列出的内存态续传局限——当前接收端未完成的大图分片保存在内存里，批量传几十张 25 MB 原图时，只要手机锁屏被系统杀后台或重开 App，已传 80% 的大图就会作废从头再传。将已通过帧认证的连续密文分片持久化到 `cacheDir/sync_staging` 沙箱，使跨进程重启也能无缝接着传。
- **用户能看到的变化**：双机互传大批 48MP 原图期间，哪怕中途锁屏、切去回微信被杀后台甚至重启 App，重新回到同一 Wi-Fi 或热点后，顶栏「照片与声音传输队列」直接显示 `已续传 XX MB / YY MB` 并从断点秒级跑完，省时省电。
- **涉及模块与文件范围**：
  - Flutter 同步传输层：`lib/services/sync/lan_realtime_transport.dart`、`lib/services/sync/sync_transfer_queue_models.dart`、`lib/widgets/sync_transfer_queue_sheet.dart`、`lib/services/sync/library_bridge/couple_library_bridge_part_08.dart`；
  - Android 原生存储沙箱：`CoupleSyncChannelController.kt`、`CoupleSyncChannelSpec.kt`（复用 `SYNC_ENCRYPTED_STAGING_DIR_NAME = "sync_staging"` 与 `canonicalFile` 沙箱边界）。
- **工作量**：**中**
- **风险与回退办法**：风险点是孤儿暂存分片占空间或中断文件不一致；通过绑定 `spaceId + blobHash + totalBytes + contiguousPartCount` 元数据校验、设置暂存池硬上限（`≤ 128 MiB` LRU 驱逐 + 24 小时过期开机自动清扫）严格管控；任何校验不匹配自动退回既有从第 0 片重传路径，零死锁风险。
- **是否新增权限或依赖**：**否**。

---

#### `C-03` 底层历史网盘死代码与 R8 保活清退 + 残余原生弹窗归一 + V12 门禁脚本

- **要解决的痛点 / 带来的价值**：彻底偿还 M3/M5 留下的纯局域网架构技术债与 UI 一致性尾项——清退生产环境已永不调用的 `WebDavSyncController` / `WebDavSyncTransport` / `CloudSyncTransport` 及 `proguard-rules.pro` 对应 `-keep` 规则；将设置、备份、分类管理里残余的朴素 `AlertDialog` 升级为全站统一的高定画廊弹窗；同时把 M5 手工执行的 8 项二进制校验固化为 `scripts/verify_v12_release.ps1` 一键守门脚本。
- **用户能看到的变化**：
  1. APK 包体进一步净缩减约 **`150 ~ 300 KB`**（为后续功能腾出更大 26MB 缓冲空间），安装包内 100% 零网盘/云同步字节码残留；
  2. 设置页的面对面换机、接收确认、备份口令与相册分类弹窗视觉风格与全站毛玻璃圆角卡片、左右对称 `>= 44dp` 大按钮彻底浑然一体。
- **涉及模块与文件范围**：
  - 死代码与 R8 收敛：`lib/services/sync/webdav_sync_transport.dart`、`lib/services/sync/cloud_sync_transport.dart`、`lib/pages/couple_sync_center_page.dart`、`lib/pages/couple_co_manage_center_page.dart`、`lib/pages/home_shell_page.dart`、`WebDavSyncController.kt`、`CoupleSyncChannelWebDavAndEventsExt.kt`、`android/app/proguard-rules.pro` 及对应旧网盘测试归档瘦身；
  - 弹窗归一：`lib/widgets/settings/settings_backup_dialogs.dart`、`lib/widgets/gallery_settings_sheet.dart`、`lib/widgets/category_manager_sheet.dart`、`lib/widgets/gallery_modal_sheet.dart`；
  - 门禁脚本：新增 `scripts/verify_v12_release.ps1`。
- **工作量**：**中**
- **风险与回退办法**：风险在于部分 V11 遗留单测文件引用了 `WebDavSyncTransport` / `onConnectWebDav`；采取独立原子提交，先重构/剥离废弃网盘测试断言、保留全部纯局域网与加密核心断言全绿后再删实现类；任一步骤异常可整颗 commit 秒级回退。
- **是否新增权限或依赖**：**否**。

---

### 2.2 第二类：体验增强（`C-04` ~ `C-06`）

#### `C-04` `F-08` 面对面换机「就绪预检 + 一键补齐伴侣原图 + 确定进度防息屏护航」

- **要解决的痛点 / 带来的价值**：打通 `F-08` 大图库换机最容易卡壳的实战痛点——目前若旧机共享相册里有几张照片只同步了缩略图、未拉取伴侣原图，点生成换机码会直接报缺原图错误中止，用户不知道差哪几张；且传输中只有无限进度条、无速率/百分比、不防息屏，几千张照片传到一半手机自动锁屏会导致连接中断重来。
- **用户能看到的变化**：
  1. 在设置页点「旧机生成换机码」时，先弹出清爽的**换机就绪清单**（明确列出将迁移 `X 本相册 · Y 张原图 · Z 段留声 · 暗室已就绪`）；
  2. 若检测到 `N` 张伴侣共享照尚未缓存原图到本地，卡片直接提示缺口数量并提供**「同 Wi-Fi 一键拉齐伴侣原图」**按钮，拉齐后无缝进入生成换机码；
  3. 新旧两机流式传输期间自动保持屏幕常亮防断连（结束/取消即刻释放），并实时显示 **`已完成 1,240 / 3,800 项（32%）· 28.5 MB/s · 约剩 1 分 20 秒`** 确定进度条。
- **涉及模块与文件范围**：
  - Flutter 层：`lib/widgets/gallery_settings_sheet.dart`、`lib/widgets/settings/settings_backup_dialogs.dart`、`lib/services/backup_archive_service.dart`、`lib/services/wakelock_service.dart`、`lib/services/sync/couple_library_bridge.dart`；
  - Android 原生：`BackupArchiveController.kt`、`BackupArchiveEngine.kt`、`LanDeviceMigration.kt`。
- **工作量**：**中**
- **风险与回退办法**：高频进度上报若直刷 `setState` 会带来掉帧，需在原生侧按 `200ms` 节流并通过 `ValueNotifier` 局部刷新进度条；`WakelockService` 严格放入 `try / finally` 与页面 `dispose` 双重兜底，确保 `AC-09` 锁屏零残留 `WAKE_LOCK`；若对端为 12.0.0 老包仍 100% 兼容现有 `wym1:` 换机流协议。
- **是否新增权限或依赖**：**否**（复用白名单既有 `android.permission.WAKE_LOCK` 与 `WakelockService`）。

---

#### `C-05` `F-03` 智能成册「选片微调预览 & 多建议横滑」+ `F-04` 搜索结果原地多选批处理

- **要解决的痛点 / 带来的价值**：消除 `F-03` 与 `F-04` 两大 V12 新功能的操作断头路——当前智能成册建议卡只能“全要”或“划掉”，旅行照里夹了 2 张付款截图没法建册前顺手剔除，多段出游也只露单卡；而在 `F-04` 搜索出“海边 2025”或“双方比心”的一组照片后，只能单张点开看，没法直接把搜出来的照片一键拼图、分享或汇总成新相册。
- **用户能看到的变化**：
  1. 首页智能成册建议卡保留「一键成册」1 步快操作，同时点击卡片缩略图可展开半屏**「预览微调」**（支持勾掉废片、修改相册标题、选择是否共享给 TA），多条近期聚会/出游建议支持左右轻滑切换；
  2. 在 🔍 搜索面板搜出结果后，**长按任意结果照片即可原地进入多选并浮出底部操作坞**（一键「制作同框拼图 / 收入指定相册 / 系统多图分享」），输入框下方支持展示最近 5 条本机搜索词胶囊（带一键清空）。
- **涉及模块与文件范围**：
  - `lib/services/smart_trip_cluster_service.dart`、`lib/widgets/smart_album_suggestion_card.dart`、`lib/pages/home_shell_page.dart`、`lib/widgets/memory_search_sheet.dart`、`lib/pages/editorial_collage_studio_page.dart`。
- **工作量**：**中**
- **风险与回退办法**：严守 `0 shrinkWrap: true` 红线，预览与搜索多选网格全部使用 `CustomScrollView` + `SliverGrid` 定高懒加载保证 120Hz 顺滑；最近搜索词仅存本机私有偏好，绝不记录暗室/隐藏状态词，支持一键回退至纯单点打开模式。
- **是否新增权限或依赖**：**否**。

---

#### `C-06` `F-07` 桌面传情升级：「传情纸条匣历史回看 + 明信片背面一键回投」

- **要解决的痛点 / 带来的价值**：放大 `F-07`「投递到 TA 桌面」的情感留存价值——目前新投递会直接覆盖伴侣桌面小组件上的旧照片与 15 字小纸条，伴侣忙碌未及时看桌面就会错过上一条传情；且点桌面小组件进入明信片背面看完后，缺少一键顺手回投给对方的互动闭环。
- **用户能看到的变化**：
  1. 点击桌面小组件直达照片明信片背面时，顶部展示温润的**专属传情邮戳卡**（含伴侣投递的小纸条与时刻），右侧附带**「回投一张给 TA」**快捷按钮，点一下即可挑图回礼；
  2. 在「拾光 → 桌面杂志小组件」工坊面板内新增**「传情纸条匣」**折叠时间线，自动汇总双方过往每一次投递过的桌面照片与小纸条（若某张照片后续被隐藏、删除或移入暗室，立即自动从纸条匣与桌面双端隐去）。
- **涉及模块与文件范围**：
  - `lib/pages/viewer/viewer_postcard_back.dart`、`lib/pages/viewer/viewer_more_menu_builder.dart`、`lib/widgets/widget_studio_sheet.dart`、`lib/services/rituals_store.dart`、`lib/services/sync/couple_space_store.dart`、`WidgetSnapshotSupport.kt`、`WithYouWidgetRenderer.kt`。
- **工作量**：**低**
- **风险与回退办法**：完全基于 M4 已落地的加密交换日记（exchange-diary）投递标记在本地派生聚合视图，**零同步协议变更**（12.1 与 12.0 双机互投 100% 互通）；严格复用公开可见性守卫，杜绝已隐藏/暗室照片露出；回退仅需关闭纸条匣 UI 入口。
- **是否新增权限或依赖**：**否**。

---

### 2.3 第三类：新功能（`C-07` ~ `C-09`，零新一级导航 · 纯本机/纯局域网）

#### `C-07` 双人共享相册「实况照片（Live Photo）有声动态完整同步」

- **要解决的痛点 / 带来的价值**：补齐双人共享相册最核心的鲜活记忆拼图——经代码核验（`CoupleSyncChannelSpec.kt:34` 仅允许 `thumb/original/voice`、`couple_library_bridge_part_02.dart:90-98` 落盘未解包动态轨），目前一方上传的小米/OPPO/vivo/荣耀 Live 实况照片同步到伴侣手机后，只能作为静态 JPEG 观看，丢失了按下快门前后 2–3 秒的动态表情与现场笑声。
- **用户能看到的变化**：在共享相册导入或拍摄的实况照片，经同 Wi-Fi / 热点自动同步到伴侣手机后，伴侣相册卡片左上角同样点亮 **`LIVE`** 徽标；伴侣点开或长按照片即可流畅播放高清动态画面与现场原声，且自动接入伴侣端 🔍「实况」筛选胶囊与拾光「实况瞬间」合集。
- **涉及模块与文件范围**：
  - Android 原生：`MotionPhotoParser.kt`、`CoupleSyncChannelSpec.kt`、`CoupleSyncChannelController.kt`、`CoupleSyncChannelDbAndMediaExt.kt`、`MotionVideoPlayerController.kt`；
  - Flutter 同步与播放层：`lib/services/sync/couple_library_bridge.dart`（及 `library_bridge/couple_library_bridge_part_01~03.dart`）、`lib/services/sync/couple_sync_protocol.dart`、`lib/services/motion_player_service.dart`、`lib/services/album_library_store.dart`。
- **工作量**：**高**
- **风险与回退办法**：
  - *技术路线与防风险设计*：分两层推进——① **零新 tier 优先层**：对原图 JPEG 本身内嵌 XMP/EOI MP4 的国产实况图，伴侣端 `original` 原图流式验签落盘后，后台自动调用 `MotionPhotoParser` 提取伴生动态轨至私有媒体缓存并激活 `LIVE` 态（零网络体积增量、与 12.0 完全兼容）；② **独立伴生轨层**：对源端已分离独立 `motionVideoPath` 的实况图，新增受 `32 MiB` 上限、`sync_staging` 沙箱及 MP4 `ftyp` 魔数强校验保护的 `motion_video` 附件流式传输，12.0 旧对端遇到未知附件自动忽略并安全降级为静态图。
  - *回退办法*：若跨品牌 ROM 独立伴生轨联调复杂，可先关闭 `motion_video` 独立层，仅保留第 ① 层内嵌实况接收端本地自动提取，即刻覆盖主流国产原片实况场景。
- **是否新增权限或依赖**：**否**。

---

#### `C-08` 「声纹拍立得」留声明信片与相册多选批量 4×6 实体冲印卡导出

- **要解决的痛点 / 带来的价值**：在坚决不恢复 `F-06`（视频合成）的前提下，满足情侣「把有声音的照片印成实体纪念卡放进相框/手账」与「去冲印店打印整本旅行相册」的高频需求——目前 `PostcardExportSheet` 仅支持单张导出，且录了珍贵语音留声的照片在导出拍立得/胶片明信片时无法体现声音印记。
- **用户能看到的变化**：
  1. 看图页点 `···` →「导出明信片」时，若该照片录有语音留声，面板新增**「印上声波纹印章」**开关，可根据这段录音的真实音量起伏生成精致的矢量声波纹、录音日期与时长铭牌印在拍立得留白处；
  2. 相册内页长按多选照片后，底栏支持**「批量导出冲印明信片」**（可选「经典拍立得」或「4×6 英寸 300DPI 标准冲印相纸版」），后台逐张流式渲染并实时提示 `正在冲印第 3/12 张`，可随时取消并自动释放大图纹理，零 OOM 存入系统相册。
- **涉及模块与文件范围**：
  - `lib/widgets/postcard_export_sheet.dart`、`lib/pages/album_page.dart`、`lib/pages/viewer/viewer_more_menu_builder.dart`、`PostcardExportController.kt`、`VoiceNoteController.kt`（离线采样提取 32~48 段归一化振幅数组）。
- **工作量**：**中**
- **风险与回退办法**：风险主要是批量导出多张高清图时的瞬时纹理内存占用；通过严格串行单张渲染、每张落盘后立即 `image.dispose()` 与调用 `PhotoImageProviders.releaseHighResViewerCache()` 将内存水位锁死在单张水平；声纹采样失败时优雅降级隐藏声纹开关，回退零副作用。
- **是否新增权限或依赖**：**否**（100% 纯静态图像渲染，零视频编解码器）。

---

#### `C-09` 双人局域网同屏共赏（Co-View）「同步翻面共读悄悄话 & 同频共听留声」

- **要解决的痛点 / 带来的价值**：深化双人面对面连同一 Wi-Fi / 热点时的「同屏看图」沉浸感——当前 `CoupleCoViewOverlay` 仅同步照片正面的切页、双指缩放与 3 枚轻词气泡（`['看这里', '超喜欢', '♥']`）；当一方把照片翻到明信片背面看悄悄话，或点播当年录下的语音留声时，另一方的屏幕仍停在正面无响应，缺少“两人一起翻开同一张老照片背面听同一段录音”的情感共鸣。
- **用户能看到的变化**：双人同屏共赏期间，主控方上滑翻至照片明信片背面，伴侣屏幕自动丝滑同步执行 3D 翻面，一起共读背面悄悄话与历史交换日记；主控方点击播放该图已同步的语音留声，伴侣手机同步亮起「正在同频共听留声」柔光声波条并同频起播（伴侣侧提供一键静音本机开关，靠在一起用一台手机外放时不产生回声叠音）。
- **涉及模块与文件范围**：
  - `lib/widgets/couple_co_view_overlay.dart`、`lib/pages/photo_viewer_page.dart`（及 `photo_viewer/photo_viewer_part_02~05.dart`）、`lib/pages/viewer/viewer_postcard_back.dart`、`lib/services/sync/lan_realtime_transport.dart`（复用既有端到端加密 `lan_co_view` 信令信封扩展 `flip_state` 与 `voice_cue` 事件）。
- **工作量**：**中**
- **风险与回退办法**：两机靠得很近同时外放会产生轻微声学回音；因此默认若检测到同屏双端同播，在顶部同屏细条提供显式「本机伴音开/关」一键切换（且仅触发本机已同步落盘的公开留声，未落盘仅弹轻提示不阻塞画面）；旧版对端忽略未知 `lan_co_view` 子事件，可独立开关回退。
- **是否新增权限或依赖**：**否**。

---

## 三、打包组合方案与推荐决策

围绕当前 V12.0「代码已全量合入但 10 组双机真机验收尚待首轮实测」的客观阶段特征，提供两套定位鲜明的打包组合供拍板：

### 3.1 两套打包组合对比

| 维度 | 组合一：「小而稳的修复打磨版」（稳健收口型） | 组合二：「双人实况与创作升级版」（体验跃升型） |
|---|---|---|
| **包含候选项** | **`C-01` + `C-02` + `C-03` + `C-04` + `C-06`**（共 **5 项**：3 项修复与打磨 + 2 项高频体验闭环） | **`C-01` + `C-02` + `C-03` + `C-04` + `C-05` + `C-06` + `C-07` + `C-08`**（共 **8 项**；`C-09` 可按需选配或顺延 12.2） |
| **核心解决什么** | 1. 跑通并清零 V12.0 `AC-01~AC-10` 真机验收隐患（ML Kit 识图健康自检 + 冷启防裁切）；<br>2. 补齐局域网大图**跨重启磁盘断点续传**；<br>3. 补齐面对面换机**缺图预检、一键拉齐伴侣原图与防息屏确定进度条**；<br>4. 补齐桌面传情**纸条匣回看与背面一键回投**；<br>5. 清退底层历史网盘死代码、统一残余弹窗并落地 `verify_v12_release.ps1`。 | 在组合一全部稳健底座之上，一次性解锁：<br>1. **双人共享相册 Live 实况照片有声动态同步**（伴侣端也能看会动有声的实况图）；<br>2. **智能成册选片微调预览** & **搜索结果长按原地多选批处理**；<br>3. **声纹拍立得留声明信片**与**多图批量 4×6 实体冲印导出**。 |
| **预计工作量与周期** | **中等偏轻 · 约 2～3 天（2 个迭代波次）**<br>- 波次 1：`C-01` + `C-03` + V12.0 真机基线排雷<br>- 波次 2：`C-02` + `C-04` + `C-06` + 双机总验收出包 | **中高 · 约 5～7 天（3～4 个迭代波次）**<br>- 波次 1：`C-01` + `C-03`（清底座腾包体）<br>- 波次 2：`C-02` + `C-04` + `C-05` + `C-06`<br>- 波次 3：`C-07` + `C-08`<br>- 波次 4：跨品牌真机实况互传与全量回归出包 |
| **协议与兼容性影响** | **零线协议破坏**：12.1.0 与 12.0.0 双机混连 100% 原生互通 | `C-07` 扩展媒体同步解析与可选伴生动态轨层，需严格做新旧版本双机兼容降级测试 |
| **预计最终 APK 体积** | **`~25.15 ~ 25.35 MB`**（较 12.0 M5 `25.46 MB` 净减 `150~300 KB`） | **`~25.35 ~ 25.65 MB`**（借 `C-03` 腾出的空间对冲新增逻辑，仍稳守 `≤ 26.00 MB`） |
| **整体风险等级** | **低** | **中**（主要集中在 `C-07` 多厂商 Android 14–16 实况格式跨机还原验证） |

---

### 3.2 推荐方案及理由

> **推荐选择：组合一「小而稳的修复打磨版」（`C-01` + `C-02` + `C-03` + `C-04` + `C-06`）作为 V12.1.0 正式执行范围**，并将 `C-05`、`C-07`、`C-08`、`C-09` 作为紧随其后的 **V12.2.0 体验升级版** 储备（若主人特别希望尽早体验共享相册实况照片，可仅从 `C-07` 中拆出零协议变更的「内嵌实况原图接收端本地自动解析」轻量先行）。

**核心推荐理由（4 点）**：

1. **先消真机盲区，隔离变更变量**：V12.0 连续跨越了 64 文件拆分、120Hz 渲染管线改造与 3.3 MB 模型裁剪，但 `V12_0_0_M5_QA.md` 明确记录十组真机测试尚未跑完。若在真机尚未首轮摸底前同步叠加跨端新媒体层（`C-07`），一旦实机出现同步或内存异常，排查成本会成倍增加；组合一先锁定协议不变，把真机基线与核心摩擦点一次性打磨到满分。
2. **直击已上线新功能的“最后一公里”刚需**：`F-05` 杀后台丢大图续传进度、`F-08` 缺几张伴侣未缓存原图就整库换机报错且无进度条防息屏、`F-07` 伴侣投递的小纸条被下一张覆盖后无处回看，全部是真实高频使用立刻会遇到的痛点，修复后体感提升最直接。
3. **包体不涨反降，代码库彻底“纯局域网化”**：借助 `C-03` 清理底层 WebDAV/Cloud 死代码与 R8 冗余保活，不仅彻底兑现“零网盘代码残留”的安全承诺，还能再省出 `150~300 KB` 体积裕度，为后续 V12.2 装入 `C-07` 实况同步与 `C-08` 声纹冲印打下最宽裕的 `≤ 26.00 MB` 空间底座。
4. **交付节奏快、回退颗粒度极细**：5 项改动彼此正交，2～3 天即可完成开发、GPT 审查、低配模型独立复验与双机真机出包闭环。

---

## 四、版本号方案、研发流水线与验收门禁

### 4.1 版本号与构建号递增方案（终结同版本码混用）

针对 V12.0 M2–M5 连续四包共用 `12.0.0+3203`（`versionCode = 5203`）导致真机难以核验覆盖升级顺序的教训（见 `docs/V12_0_0_M5_QA.md` L28），V12.1 制定严格单调递增规则：

1. **版本映射公式（Flutter Split ABI 铁律）**：
   - `applicationId` 永远锁定 `com.withyou.couple_photo_prototype`（保障老实机原位覆盖，严禁更改）；
   - 开启 `-Psplit-per-abi=true -Ptarget-platform=android-arm64` 时，单 `arm64-v8a` APK 实际 `versionCode = pubspecBuildNumber + 2000`。
2. **V12.1 推荐起始版本号**：
   - `pubspec.yaml`：`version: 12.1.0+3210`（同步写入 `android/local.properties`：`flutter.versionName=12.1.0`、`flutter.versionCode=3210`）；
   - 产出的 `arm64-v8a` APK：`versionName = '12.1.0'`，**`versionCode = '5210'`**（严格大于 V11.8 `5188`、V12.0 M1 `5202` 与 M2–M5 `5203`）。
3. **重打必递增纪律**：
   - 12.1 周期内只要重新出包（如复审整改后出 M2 包、正式验收重打），`pubspec.yaml` 构建号必须严格 **`+1`**（`12.1.0+3211` → `5211`，`12.1.0+3212` → `5212`），绝不允许两份不同 SHA-256 的交付 APK 共用同一 `versionCode`。
4. **签名双轨策略（严守 `B-01`）**：
   - **QA 连续覆盖验证轨**：使用 `:app:assembleQaRelease` 打出与历史 `5188 / 5202 / 5203` 同证书（`e1422014...1355a`）的 R8 混淆包，专门实测老机 `adb install -r` 原位无损升级；
   - **正式生产发布轨**：配置持久化生产 `android/key.properties`（本地 `.gitignore` 保护，绝不入库）或 `WITHYOU_KEYSTORE_*` 环境变量，通过 `:app:assembleRelease` 触发 `:app:verifyProductionReleaseSigning` 指纹硬校验出正式包。老手机从 QA 签名首次切正式签名包前，标准流程为先走 **`F-08` 面对面流式换机** 或 **`.withyou` 加密整库备份** 迁移数据。

---

### 4.2 沿用现有四段式研发与测试流水线

全程在独立工作树（沿用 `D:\Codexapp\.wt\feat-v12.0` 或由协调器从 `11860f8` 切出 `feat/v12.1`）推进，严格执行四级职责分离：

1. **阶段一 · 反重力（Antigravity）TDD 开发与自检**：
   - 按选定组合拆分子任务，先写失败回归单测（`test/v12_1_*.dart` 与原生 JUnit），再写最小实现代码，本地跑通 `G-1 ~ G-5` 全部自动化门禁。
2. **阶段二 · GPT 高配模型独立红队审查与回归**：
   - 对照静态红线、异步生命周期（`AsyncEpochGuard`）、沙箱路径穿越（`canonicalFile`）、暗室零泄露边界、R8 保活匹配性逐行红队审计，独立复跑全套测试，输出 `P0 / P1 / P2` 审查单并由开发闭环清零。
3. **阶段三 · 低配模型独立黑盒复验（零改码权限铁律）**：
   - **严禁修改任何业务源码、严禁放宽或注释任何门禁断言**；独立复跑自动化门禁、核对 Debug/Release/qaRelease 合并 Manifest 17 项权限表与 APK 二进制压缩模式，任何失败保留完整日志直接退回开发。
4. **阶段四 · R8 出包溯源与双机真机总验收**：
   - 运行 `scripts/verify_v12_release.ps1` 出具 `A-05` 溯源单（绑定 Git HEAD、APK 字节数、SHA-256、证书指纹、9 大分类体积对照表），在两台 Android 14–16 高刷真机（+ 备用新机）完成全场景实测签收。

---

### 4.3 沿用并固化的六道自动化质量门禁（`G-1` ~ `G-6`）

| 门禁 | 校验内容与硬性通过标准 |
|---|---|
| **`G-1` 静态分析与代码红线** | `flutter analyze --no-pub` **0 issues**；`lib/` 与 `test/` 剥离注释后 `package:flutter/material.dart` **0 命中**；`lib/` 实际代码 `shrinkWrap: true`、裸 `MaterialPageRoute`、`showSnackBar`、`Directory.systemTemp` **0 命中**；`lib/pages/` 与 `lib/widgets/` 可见网盘/云端文案 **0 命中**；业务文件遵循 `A-02` 单文件行数边界。 |
| **`G-2` 定向与新增专项回归** | M1–M4 既有 17 套定向回归套件 + 新增 `test/v12_1_*.dart` 专项回归 **100% PASS**。 |
| **`G-3` 全量 Flutter 单元测试** | `flutter test --no-pub -j 2 -r expanded` 全量 **`1,060+` 用例 0 failed / 0 skipped**。 |
| **`G-4` 原生 6 套 `.ps1` 门禁** | 串行执行核心安全/加密、双人同步、LAN 传输、实况解析、备份归档、暗室与事务引擎 6 套原生套件（纯 LAN 收敛后核心断言 **100% PASS，0 failed**）。 |
| **`G-5` 离线 Gradle 与清单安全** | 无密钥下 `verifyProductionReleaseSigning` 按预期硬阻断；离线 `:app:testDebugUnitTest`（`21+` 用例）全绿；Debug / Release / qaRelease 合并 `AndroidManifest.xml` 严格匹配 **17 项权限白名单**、`allowBackup="false"`、`fullBackupContent="false"`、`usesCleartextTraffic="false"`、`0 FOREGROUND_SERVICE`、`0` 遥测/广告组件。 |
| **`G-6` APK 二进制与 R8 冒烟** | 单 `arm64-v8a` APK 精确大小 **`≤ 26,000,000 B`（`≤ 26.00 MB` 十进制硬红线）**；`resources.arsc`、`assets/flutter_assets/assets/audio/*.ogg`（8 个音频）、`assets/dexopt/baseline.prof*` 必须保持 `STORED` 未压缩；`dexdump` 核验核心原生/Manifest 类与 `WorkDatabase_Impl.<init>()V` 全部存活；`apksigner verify` v2 验签通过。 |

---

### 4.4 V12.1 真机验收四大核心要点

1. **双机局域网全场景必过（全程关蜂窝移动数据验证）**：
   - 首卡 `AC-01`：真机导入含正脸/双人照的非空批次，实证 `OfflineVisionIndexController.analyzeBatch` 返回 **`supported == true && faceCount >= 1`**（绝不以“不闪退”代替），8 项音效发声与 `WithYouMono` 字符对齐正常；
   - 同 Wi-Fi / 手机个人热点切换 **1–3 秒免扫码自动加密重连**，开启 Clash/V2Ray TUN 代理不误绑虚拟网卡，6 位短码精准连线；
   - 30 张 15–25 MB 原图互传途中**断网、退后台或重启 App 后从已落盘分片断点续传**（`C-02`），收发两端原图 SHA-256 100% 一致；
   - `F-07` 投递 2×2 / 4×2 / 4×4 桌面小组件渲染、点击直达照片背面、**纸条匣回看与一键回投**（`C-06`），照片隐藏/入暗室即时从桌面与纸条匣双端撤下；
   - `F-08` 面对面换机**缺伴侣原图预检提示与一键拉齐**、传输全程防息屏与确定进度显示（`C-04`）、50% 中断不伤目标机原库、完成后单图多条留声连播与暗室进出完好；若纳入 `C-07`，额外核验跨机同步后国产实况照 `LIVE` 播放与原声。
2. **100% 无云依赖与零外联**：
   - 关闭移动数据、拔卡或路由器断外网（仅局域网内网互通）下，配对、同步、投递、换机、快搜、智能成册、识图 100% 满血运行；未配对态零局域网广播；全站 UI 与底层代码零网盘/云端残留。
3. **包体硬上限锁死**：
   - 最终交付 APK 精确字节数 **`Length ≤ 26,000,000 B`**（十进制 `26.00 MB` / 二进制 `24.795 MiB` 以内，组合一目标落在 `25.15 ~ 25.35 MB`）。
4. **现有功能不删不降级与 120Hz 性能守门**：
   - 首页、双人共管 4 大板块、拾光 6 大仪式卡、看图暗房色票/留声/悄悄话、拼图工坊、同框相机、同页双模对比、三套挑图真撤回、隐私暗室、平板电子时钟 100% 完好且高频操作步数只减不增；
   - 5,000+ 图库冷启首屏 `≤ 350ms`（零暗室曝光）、120Hz 滑屏 `gfxinfo` `P95 ≤ 8.33ms`、看图陀螺仪 `0 → 1 → 0`、锁屏 30 分钟 `0 WAKE_LOCK`。

---

## 五、硬性禁止项（不可逾越红线）

在 V12.1 方案讨论、后续开发、测试与出包全周期内，以下 **6 条禁止项** 为一票否决红线：

1. **严禁上云 / 严禁引入或恢复任何网盘（只保留局域网）**：
   - 不接入任何公有云存储、不设账号注册登录、不建中继服务器、不恢复 WebDAV（坚果云 / 群晖 / Nextcloud / 自定义网盘）；所有双人同步与换机仅限同 Wi-Fi、手机个人热点、6 位短码与面对面一次性二维码局域网直连。
2. **严禁新增复杂一级导航**：
   - 不改动底部三 Tab 与 `+` 创作入口的清爽骨架，不新开顶层频道或侧边抽屉迷宫；一切能力必须自然融合在现有顺手路径中。
3. **严禁删减或降级任何现有功能**：
   - 现有全部相册管理、双人互动、6 大拾光仪式、个性化主题、暗房参数色票、加密 `.withyou` 文件备份/恢复、火漆时光信及隐私暗室能力一个不删、交互步数只减不增。
4. **严禁恢复 `F-06` 有声回忆短片（已永久移除）**：
   - `F-06`（相册合成导出 1080P 60fps MP4 有声视频短片）已在 V12.0 定稿中永久移除（见 `docs/V12_0_0_OVERALL_PLAN.md` §4.2 L224），V12.1 及后续版本均不作候选，严禁引入原生视频编码合成管线或 FFmpeg/MediaCodec 混流重依赖。
5. **严禁修改系统设置或突破 17 项权限白名单**：
   - 不运行任何修改开发机或用户手机系统设置的命令；不新增任何 Android 权限（严禁 `FOREGROUND_SERVICE*`、`SCHEDULE_EXACT_ALARM`、`MANAGE_EXTERNAL_STORAGE` 等），保持 `allowBackup="false"` 与 `usesCleartextTraffic="false"`。
6. **严禁向外发送任何数据 & 严守目录保护边界**：
   - 零遥测、零统计 SDK、零崩溃外发、零在线拉取模型或字体；全程不触碰主仓 `D:\Codexapp\couple_photo_prototype`，不触碰或污染 `C:\Users\momo\Desktop\12.0\`（桌面交付目录永远只放 `.apk`，不放任何 `.md`/`.txt` 文档）。
