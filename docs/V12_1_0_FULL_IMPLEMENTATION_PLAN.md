# 《与你同框》V12.1 全量实施规划（C-01 ~ C-09 全九项落地执行蓝图）

> **项目**：`couple_photo_prototype`（与你同框 / WithYou）  
> **规划拟定**：反重力（Antigravity · Gemini 4 Carbon）  
> **拟定日期**：2026-12-13  
> **前置依据**：`docs/V12_1_0_UPDATE_PLAN.md`（主人已拍板：**`C-01` 至 `C-09` 全部 9 项全量实施，不做取舍**）  
> **权威工作树**：`D:\Codexapp\.wt\feat-v12.0`（分支 `feat/v12.0`，基线 `HEAD = 11860f8`，实施前可原位推进或切出 `feat/v12.1`）  
> **只读保护现场**：主仓 `D:\Codexapp\couple_photo_prototype` 与历史桌面目录 `C:\Users\momo\Desktop\12.0\` 全程零触碰；本轮仅输出全量实施规划，不改代码、不打包。

---

## 目录

1. [总体实施顺序与四阶段划分](#一总体实施顺序与四阶段划分)
2. [九项全量任务卡（C-01 ~ C-09）](#二九项全量任务卡c-01--c-09)
3. [分阶段里程碑、门禁验证与出包策略](#三分阶段里程碑门禁验证与出包策略)
4. [总工期估计、关键路径与风险清单](#四总工期估计关键路径与风险清单)
5. [四级流水线分工、交付证据与主人参与清单](#五四级流水线分工交付证据与主人参与清单)
6. [全局不可逾越约束与红线](#六全局不可逾越约束与红线)

---

## 一、总体实施顺序与四阶段划分

### 1.1 四阶段实施拓扑总览

围绕**「先腾包体清地基 → 再固局域网续传与换机 → 继攻跨机实况与看图互动深水区 → 末收本地智能整理与声纹冲印」**的工程原则，将 `C-01 ~ C-09` 划分为 **4 个阶段（Stage 1 ~ Stage 4）**：

```mermaid
flowchart LR
  subgraph S1["Stage 1 · 清创底座与真机排雷 (2.0 人日)"]
    C03["C-03 网盘死代码清退\n弹窗归一 + V12门禁脚本"] --> C01["C-01 真机识图自检\n冷启防裁切 + 切片回收"]
  end

  subgraph S2["Stage 2 · 传输韧性与无损换机 (2.5 人日)"]
    C02["C-02 局域网大图\n跨重启磁盘断点续传"] --> C04["C-04 面对面换机预检\n一键拉齐原图 + 防息屏进度"]
  end

  subgraph S3["Stage 3 · 共享实况与双人互动 (4.25 人日)"]
    C07["C-07 共享相册实况照片\n有声动态完整同步"]
    C06["C-06 桌面传情纸条匣\n背面邮戳与一键回投"] --> C09["C-09 同屏共赏同步翻面\n共读悄悄话 & 同频共听留声"]
  end

  subgraph S4["Stage 4 · 本地提效、冲印与总验 (3.75 人日)"]
    C05["C-05 智能成册选片预览\n快搜结果原地多选批处理"]
    C08["C-08 声纹拍立得印章\n多图批量 4x6 实体冲印导出"]
    REL["R8 终包 (5212) +\n双机真机全场景总验收"]
    C05 --> REL
    C08 --> REL
  end

  S1 -->|"M1 早鸟包 5210\n(可选早验 AC-01)"| S2
  S2 --> S3
  C02 -.->|"复用 sync_staging 磁盘续传"| C07
  S3 -->|"M2 联调包 5211\n(双机实况/同屏预验)"| S4
```

| 阶段 | 阶段主题 | 内部任务执行顺序 | 包含项分类构成 | 阶段核心目标 |
|---|---|---|---|---|
| **Stage 1** | **清创底座、包体腾挪与真机排雷** | `C-03`（`C-03a` 死代码/测试清退 ∥ `C-03b` 弹窗归一）→ `C-01` | 修复与打磨 × 2 | 先腾出 `~180–300 KB` 包体裕度、固化 `verify_v12_release.ps1` 一键门禁、统一残余弹窗基座，并尽早排清冷启裁切与 ML Kit 真机识图悬念。 |
| **Stage 2** | **局域网传输韧性与面对面换机闭环** | `C-02` → `C-04`（原生换机进度流可与 `C-02` 并行） | 修复与打磨 × 1 + 体验增强 × 1 | 建立 `cacheDir/sync_staging` 跨重启磁盘分片断点续传底座，并打通换机前「一键拉齐伴侣未缓存原图 + 防息屏确定进度条」。 |
| **Stage 3** | **双人共享实况同步与看图同屏互动** | 双线推进：线 A `C-07`；线 B `C-06` → `C-09` | 体验增强 × 1 + 新功能 × 2 | 攻克跨品牌实况照片（Live Photo）双人有声同步高复杂度任务，并在不突破单文件 1,500 行红线的前提下依次打通看图背面传情回投与同屏翻面共听。 |
| **Stage 4** | **本地智能整理、声纹冲印与总验收** | `C-05` ∥ `C-08`（100% 并行）→ 全量 R8 出包与双机总验 | 体验增强 × 1 + 新功能 × 1 | 完成纯本机智能成册选片预览、搜索多选批处理与声纹拍立得批量 4×6 冲印导出，收口全量自动化门禁与双机真机总签收。 |

---

### 1.2 为什么这样排？（前置依赖、共享代码冲突避让与并行性分析）

#### 1. 必须先做的硬性前置依赖

- **为什么 `C-03` 必须是全案第一棒？**
  1. **包体空间先行（为全量 9 项腾笼换鸟）**：V12.0 M5 当前 APK 为 `25,460,010 B`（`25.46 MB`），距 `26,000,000 B`（`26.00 MB`）十进制硬门禁仅余 **`539,990 B`（`0.54 MB`）**。本轮 9 项全做会带来可观的新增 Dart AOT 与 Kotlin DEX 代码；先做 `C-03` 清退 `WebDavSyncController.kt`、`CoupleSyncChannelWebDavAndEventsExt.kt`、`webdav_sync_transport.dart`、`cloud_sync_transport.dart` 及 `proguard-rules.pro` 保活规则，可先净省 `~180–300 KB`，将安全缓冲池扩大至 **`~0.75–0.84 MB`**。
  2. **门禁脚本先行**：`C-03` 产出的 `scripts/verify_v12_release.ps1` 把 17 项权限、体积 `≤ 26,000,000 B`、音频/资源表 `STORED` 模式、去 WebDAV 后的 R8 `dexdump` 存活清单一次性自动化，Stage 1～4 均可直接复用它守门。
  3. **UI 与同步层地基清理先行**：`C-03` 会触及 `couple_space_store`、`couple_sync_protocol.dart`、`gallery_settings_sheet.dart`、`settings_backup_dialogs.dart` 及 **15 个含 WebDAV 引用的历史测试文件**。在任何新同步/换机功能动工前先清干净，可做到后续阶段 **0 合并冲突**。
- **为什么 `C-01` 紧跟在 Stage 1？**
  - `C-01` 直接应对全案最大 P0 未知项（ML Kit 模型裁剪真机是否静默降级）。Stage 1 结束即可打出早鸟测试包供真机验证 `AC-01`；同时 `C-01` 在设置页存储卡片新增的「离线智能识图健康自检行」刚好落在 `C-03b` 刚整洁完的 `gallery_settings_sheet.dart` 上。
- **为什么 `C-02` 必须先于 `C-04` 和 `C-07`？**
  - `C-04` 的「换机前同 Wi-Fi 一键拉齐伴侣未下载原图」底层调用的就是局域网批量原图拉取；先完成 `C-02` 跨重启磁盘断点续传，拉齐上百张 48MP 原图时才不怕中途息屏断流。
  - `C-07` 中独立伴生动态视频轨（`motion_video`）同样经由局域网加密媒体分片通道传输，在 `C-02` 落盘续传底座完成后开发 `C-07`，动态视频轨可直接免费继承磁盘断点续传能力。
- **为什么 `C-06` 必须先于 `C-09`？**
  - 经代码只读实测，看图明信片背面文件 `lib/pages/viewer/viewer_postcard_back.dart` 当前已达 **`1,498` 行**，距离 `A-02` 模块化硬红线（单文件 `≤ 1,500` 行）**仅剩 2 行空间**！`C-06`（背面传情邮戳卡与一键回投）和 `C-09`（同屏共赏背面同步翻转与留声共听状态）均需挂载在明信片背面。先由 `C-06` 将背面子区块抽离瘦身至 `≤ 1,400` 行并预留顶部头部插槽，再由 `C-09` 接入同屏联动，可彻底规避大文件合并踩踏与行数破界。

#### 2. 共享代码热点与 `A-02`（`≤ 1,500` 行）防破界管控矩阵

| 热点共享文件 / 模块 | 当前行数 | 涉及任务 | 冲突避让顺序与拆分新增协作者约定 |
|---|---:|---|---|
| `lib/pages/viewer/viewer_postcard_back.dart` | **1,498 行**（临界） | `C-06` → `C-09` | **严禁原位堆砌代码**。`C-06` 先微拆既有辅助块并新增 `lib/pages/viewer/viewer_delivery_postmark_card.dart`；`C-09` 新增 `lib/widgets/co_view_voice_sync_bar.dart`，主文件仅保留 `<= 15` 行薄挂载。 |
| `lib/widgets/gallery_settings_sheet.dart` & `settings_backup_dialogs.dart` | 3,199 行 / 558 行 | `C-03` → `C-01` → `C-04` | Stage 1 `C-03` 先把既有 `AlertDialog` 归一为画廊弹窗，`C-01` 抽离 `lib/widgets/settings/settings_vision_health_tile.dart`；Stage 2 `C-04` 新增 `lib/widgets/settings/settings_lan_migration_sheet.dart` 承载预检与进度。 |
| `lib/services/sync/lan_realtime_transport.dart` | 6,166 行 | `C-02` → `C-09` | Stage 2 `C-02` 将磁盘分片元数据与暂存池管理拆入 `lib/services/sync/lan_persistent_resume_store.dart`；Stage 3 `C-09` 仅在既有 `lan_co_view` 分支扩展 `flip_state` / `voice_cue` 编解码协作者。 |
| `CoupleSyncChannelSpec.kt` / `Controller.kt` / `DbAndMediaExt.kt` | 798 / ~1,100 / 1,128 行 | `C-03` → `C-02` → `C-07` | Stage 1 `C-03` 移除 `CoupleSyncChannelWebDavAndEventsExt.kt` 中的 WebDAV 分支；Stage 2 `C-02` 扩展 `sync_staging` 分片续写接口；Stage 3 `C-07` 独立新增 `CoupleSyncChannelMotionExt.kt`，保证全部 `.kt` 文件稳居 `≤ 1,300` 行。 |
| `lib/services/sync/couple_library_bridge`（`part_01~08.dart`） | 单文件最大 1,180 行 | `C-02` → `C-04` → `C-07` | `C-02` 仅改 `part_08.dart` 进度透传；`C-04` 新增公开 `prefetchMissingPartnerOriginals()` 聚合调度；`C-07` 独立新增 `couple_library_bridge_motion_ext.dart` 处理实况解包与动态轨收发。 |
| `lib/widgets/memory_search_sheet.dart` | 2,647 行 | `C-05`（独占） | 新增 `lib/widgets/search/memory_search_batch_dock.dart` 承载搜索多选底栏与最近热词条，不在原文件继续膨胀。 |
| `lib/widgets/postcard_export_sheet.dart` | 1,003 行 | `C-08`（独占） | 新增 `lib/widgets/postcard_batch_print_sheet.dart` 与原生 `VoiceWaveformExtractor.kt`，保持单张导出与批量冲印职责分离。 |

#### 3. 可安全并行的任务组合

1. **Stage 1 内并行**：`C-03a`（网盘死代码与测试迁移）与 `C-01` 的「冷启视口防裁切 + `OfflineVisionIndexController` 诊断统计接口」文件零重叠，可并行编写。
2. **Stage 2 内并行**：`C-02`（同步媒体分片暂存）与 `C-04` 的原生侧（`BackupArchiveEngine.kt` / `LanDeviceMigration.kt` 换机字节进度统计与 `WakelockService` 护航）零重叠，可并行推进。
3. **Stage 3 内双线并行**：**`C-07`（共享相册实况同步）** 与 **`C-06`（桌面传情纸条匣与背面回投）** 触碰的文件集合 **100% 不相交**，可双线并行开发，待 `C-06` 合入后紧接 `C-09`。
4. **Stage 4 内完全并行**：**`C-05`（智能成册预览 & 搜索多选）** 与 **`C-08`（声纹拍立得 & 批量 4×6 冲印）** 文件与逻辑 **100% 零交集**，可满速并行收官。

---

## 二、九项全量任务卡（C-01 ~ C-09）

> 说明：以下工时评估均为**纯开发与单元测试编写工时**（1 标准人日 = 8 有效工时）；各阶段末统一的 GPT 红队审查整改与低配模型黑盒复验工时单列于第四章总表。全部 9 项均 **0 新增 Android 权限、0 新增第三方依赖**。

---

### 任务卡 `C-03` · 底层历史网盘死代码与 R8 保活清退 + 残余原生弹窗归一 + V12 门禁脚本

- **所属阶段与顺位**：`Stage 1` · 第 1 顺位（全案开工首棒）
- **工作量估计**：**`1.0 人日（8 小时）`**
- **前置依赖项**：无（直接基于 `feat/v12.0` `HEAD = 11860f8` 启动）
- **改动范围（模块 / 文件）**：
  - **移除/瘦身生产死代码**：移除 `lib/services/sync/webdav_sync_transport.dart`、`lib/services/sync/cloud_sync_transport.dart`、`android/app/src/main/kotlin/com/withyou/couple_photo_prototype/WebDavSyncController.kt`；清理 `CoupleSyncChannelWebDavAndEventsExt.kt`（保留纯 EventChannel 桥接并重命名或收拢）、`CoupleSyncChannelSpec.kt`（移除 `.withyou_webdav_seed.bin` 外多余云 URL 辅助）、`lib/pages/couple_sync_center_page.dart`、`lib/pages/couple_co_manage_center_page.dart`、`lib/pages/home_shell_page.dart`、`lib/services/sync/couple_space_store.dart`（及 `space_store/part_*.dart` 中 `onConnectWebDav` 等残留废弃钩子，注意**保留本地升级反序列化旧 `couple_space_state.json` 时遇到历史 `webdav/cloud` 枚举字段安全忽略归零的向后兼容读取**，防止老测试机覆盖升级解析报错！）；
  - **R8 规则与门禁同步更新**：移除 `android/app/proguard-rules.pro:92-95,106` 对 `WebDavSync*` 的保活；同步将 `M1NativeGateTest.kt:64` 中对 `WebDavSyncController` 的正向保活断言升级为**反向零网盘类残留守卫**；迁移 15 个引用 WebDAV/Cloud 的历史测试（保留纯同步协议/CRDT/LAN 用例，移除纯网盘协议测试如 `test/v11_8_cloud_followup_test.dart` 并增补纯 LAN 等效回归）；
  - **残余原生弹窗画廊化归一（`U-10` 收尾）**：改造 `lib/widgets/settings/settings_backup_dialogs.dart:42,149,463`、`lib/widgets/gallery_settings_sheet.dart:598,1171,1478`、`lib/widgets/category_manager_sheet.dart:147`，统一采用画廊圆角卡片、`OpticalSurfaceCard` 与 `GalleryModalActionRow`（双按钮热区 `>= 44×44dp`）；
  - **新增一键发布门禁脚本**：新增 `scripts/verify_v12_release.ps1`（集成 `≤ 26,000,000 B` 硬红线、17 项权限白名单、`allowBackup=false`、`0 FOREGROUND_SERVICE`、`STORED` 未压缩校验、去 `WebDavSyncController` 后的 R8 `dexdump` 57 核心类 + `WorkDatabase_Impl.<init>()V` 存活审计与 SHA-256 输出）。
- **风险与回退办法**：
  - *风险*：① 老机器本地 JSON 若曾保存过 `activeTransport: "webdav"`，粗暴删枚举解析可能导致冷启反序列化异常；② 15 套历史测试改动面广。
  - *回退与防护*：反序列化层一律对未知/历史通道名静默映射为 `lanOnly`（并补单测覆盖老 JSON 升级读取）；`C-03a`（死代码清退）与 `C-03b`（弹窗归一）分两颗独立原子 commit 提交，任一子项波动可单颗 `git revert`。
- **验收要点**：
  1. `classes.dex` 经 `dexdump` 扫描 `WebDavSyncController` 命中为 **`0`**，APK 较 `25,460,010 B` 净减 `150 KB+`；
  2. `lib/widgets/` 内裸 `AlertDialog(` 在业务设置/分类路径清零（或统一封装为画廊主题模态框），1.5x 大字号不挤压；
  3. 老版本含 `webdav/cloud` 历史配置字段的持久化 JSON 升级加载 100% 平滑自动收敛至纯局域网态，全量 Flutter/JUnit/PS1 门禁全绿。

---

### 任务卡 `C-01` · 真机首轮验收排雷闭环：ML Kit 识图健康自检 + 冷启视口防裁切加固

- **所属阶段与顺位**：`Stage 1` · 第 2 顺位
- **工作量估计**：**`0.5 人日（4 小时）`**
- **前置依赖项**：`C-03`（复用整洁后的设置弹窗/存储分区与 `verify_v12_release.ps1`）；真机最终定档依赖主人对 M1 早鸟包执行 `AC-01` 实测反馈。
- **改动范围（模块 / 文件）**：
  - Android 原生：`OfflineVisionIndexController.kt`（新增只读健康诊断快照查询 `getVisionHealthSnapshot`：返回 `mlKitSupported`、最近一次初始化/推理错误分类码、累计已索引张数与最近一次 `faceCount > 0` 实证标记）、`MainActivity.kt`（监听 `onConfigurationChanged` / 窗口 insets 首帧尺寸同步确认）、`android/app/build.gradle.kts`（保持 `withyouSlimFaceModelsTier` 参数化可调）；
  - Flutter 层：`lib/main.dart`、`lib/widgets/app_responsive_stage.dart`（守护冷启首帧 `MediaQuery.size == Size.zero` 或半屏瞬态时的布局重算监听，根治首次冷启右侧裁切/下半屏黑）、`lib/services/offline_vision_service.dart`、新增 `lib/widgets/settings/settings_vision_health_tile.dart` 并挂载至 `lib/widgets/gallery_settings_sheet.dart` 存储明细底部；
  - 内存卫生顺手加固：`lib/services/album_library_store.dart` 与 `lib/services/sync/couple_space_store.dart` 在相册/照片移除时惰性清理孤儿 `_albumRevisionNotifiers` / `_photoSyncBadgeNotifiers`。
- **风险与回退办法**：
  - *风险*：真机 `AC-01` 若在某国产 ROM 上因缺少 `contours.tfl` 报 `mlKitSupported == false`。
  - *回退办法*：无需改业务代码，构建时切 `-PwithyouSlimFaceModelsTier=none`（或仅删 `Tier-1A` 3 个 `ACCURATE` 文件省 `1.23 MB`，配合 `C-03` 死代码清理与 `S-02/Tier-1C` 组合调整，成包依然稳锁 `≤ 26.00 MB`）；视口守护与 Notifier 清理可独立文件回退。
- **验收要点**：
  1. 模拟首帧 `Size.zero → 390×844` → 横竖屏旋转 → 后台恢复的 Widget 单测 100% 铺满零溢出、零黑块；
  2. 设置「存储空间」展开后直白显示「本机离线智能识图：正常（已索引 X 张）」及「重新扫描」按钮（`>= 44dp`）；
  3. 真机实测导入含正脸照片批次，`analyzeBatch` 与健康自检均明确显示 `supported == true` 且检出人像。

---

### 任务卡 `C-02` · 局域网大图跨重启持久化断点续传（`sync_staging` 磁盘分片暂存）

- **所属阶段与顺位**：`Stage 2` · 第 1 顺位
- **工作量估计**：**`1.0 人日（8 小时）`**
- **前置依赖项**：`Stage 1` 封板
- **改动范围（模块 / 文件）**：
  - 新增高内聚协作者：`lib/services/sync/lan_persistent_resume_store.dart`（管理已验证连续分片的本地索引、恢复偏移计算与过期淘汰）；
  - 修改同步传输与通道：`lib/services/sync/lan_realtime_transport.dart`（对接 `blob_resume_query` / `blob_resume_reply`，接收端每收到连续加密分片即流式追加至 `cacheDir/sync_staging/<spaceHash>_<blobHash>_<tier>.part` 并更新校验头，不再在内存堆叠整图分片列表）、`lib/services/sync/sync_transfer_queue_models.dart`、`lib/widgets/sync_transfer_queue_sheet.dart`（清晰展示「已跨会话续传 X.X MB / Y.Y MB」）、`lib/services/sync/library_bridge/couple_library_bridge_part_08.dart`；
  - Android 原生沙箱：`CoupleSyncChannelController.kt`、`CoupleSyncChannelSpec.kt`（新增 `appendSyncStagingChunk` / `querySyncStagingContiguousBytes` / `pruneExpiredSyncStaging`，严格复用 `resolveAuthorizedSyncStagingSourceFile` `canonicalFile` 沙箱防路径穿越、严拒一切暗室关键字，总暂存池硬上限 **`128 MiB`** + **`24 小时 TTL`** 冷启自动清扫）。
- **风险与回退办法**：
  - *风险*：强杀瞬间尾部分片半写导致续传拼合后整文件 AEAD / SHA-256 验签失败。
  - *回退与自愈办法*：按固定分片边界对齐截断（尾块不满一片或分片帧摘要不符时自动回退至上一个已确认完整分片边界）；若最终 `decryptAndPersistMediaBlob` 整包 AEAD/SHA-256 校验失败，自动删除该 `.part` 暂存文件并无感降级为从 `offset = 0` 重传一遍，绝不卡死队列；可通过常量开关一键切回纯内存态续传。
- **验收要点**：
  1. 单元与集成测试：发送 24 MB 原图（分 16 片），传完前 9 片后**彻底销毁并重建接收端 Transport / 模拟进程重启**，重连后发送端仅传输第 10～16 片即完成解密落盘，且最终原图 SHA-256 100% 一致；
  2. 沙箱安全测试：构造 `../`、符号链接、含 `vault` / `.wyvm` 路径或超 `128 MiB` 配额写入全部被 fail-closed 拦截并触发 LRU 清扫；
  3. 12.1 新端与 12.0 老端混连时，若对端不支持磁盘续传查询，自动从第 0 片正常传输零报错。

---

### 任务卡 `C-04` · `F-08` 面对面换机「就绪预检 + 一键补齐伴侣原图 + 确定进度防息屏护航」

- **所属阶段与顺位**：`Stage 2` · 第 2 顺位
- **工作量估计**：**`1.0 人日（8 小时）`**
- **前置依赖项**：`C-03`（画廊化弹窗基座）、`C-02`（拉齐大批量伴侣原图时享受持久化断点续传保护）
- **改动范围（模块 / 文件）**：
  - 新增换机面板组件：`lib/widgets/settings/settings_lan_migration_sheet.dart`（高定画廊风预检卡片、缺口拉齐进度条、二维码倒计时与流式传输实时速率仪表）；
  - 修改 Flutter 服务与设置入口：`lib/widgets/gallery_settings_sheet.dart`、`lib/widgets/settings/settings_backup_dialogs.dart`、`lib/services/backup_archive_service.dart`、`lib/services/wakelock_service.dart`、`lib/services/sync/couple_library_bridge.dart`（新增 `inspectMissingPartnerOriginalsForMigration()` 与 `prefetchMissingPartnerOriginals()`）；
  - 修改 Android 原生换机引擎：`BackupArchiveController.kt`、`BackupArchiveEngine.kt`、`LanDeviceMigration.kt`（新增只读预检方法 `preflightLanMigration` 统计相册/原图/实况/留声/暗室条目与总字节数；在流式发送与接收循环按 `200ms` 节流上报 `transferredFiles / totalFiles`、`transferredBytes / totalBytes` 与瞬时速率 `bytesPerSec`）。
- **风险与回退办法**：
  - *风险*：① 换机异常中断或用户直接划退页面导致 `WakelockService` 唤醒锁残留耗电；② 进度上报频率过高拖慢流式吞吐。
  - *回退与防护*：唤醒锁使用引用计数作用域守卫（`try / finally` + `State.dispose()` 双重释放），并新增单测断言成功/失败/取消三路径退出后 `wakelockActive == false`；原生侧用 `SystemClock.elapsedRealtime()` 严格节流 `>= 200ms` 才发一次状态快照，线协议 `wym1:` 保持 100% 不变（支持 12.1 与 12.0 跨小版本换机）。
- **验收要点**：
  1. 旧机存在 `N` 张仅缩略图的伴侣共享照时，点击面对面换机不再冷冰冰报错退出，而是清晰展示「还有 N 张伴侣共享原图未下载到本机」并提供「同 Wi-Fi 一键拉齐原图」按钮，拉齐后立即可生成换机码；
  2. 传输过程新旧双机均实时显示确定百分比、`已传 X / Y 项`、实时 `MB/s` 与预计剩余时间，屏幕保持常亮不息屏；
  3. 传输完成、中途断网或手动点取消后立即校验唤醒锁状态，确保 **`0` 残留 `WAKE_LOCK`**。

---

### 任务卡 `C-07` · 双人共享相册「实况照片（Live Photo）有声动态完整同步」

- **所属阶段与顺位**：`Stage 3` · 线 A 第 1 顺位（关键路径核心攻坚项）
- **工作量估计**：**`2.0 人日（16 小时）`**
- **前置依赖项**：`C-02`（复用 `sync_staging` 流式分块与持久化断点续传管道）
- **改动范围（模块 / 文件）**：
  - 新增原生与桥接扩展（严守 `A-02 <= 1,500` 行）：`android/app/src/main/kotlin/com/withyou/couple_photo_prototype/CoupleSyncChannelMotionExt.kt`、`lib/services/sync/library_bridge/couple_library_bridge_motion_ext.dart`；
  - 修改原生媒体与解析层：`MotionPhotoParser.kt`（提取已落盘同步原图内嵌 MP4 至应用私有 `sync_blobs/<spaceId>/motion/` 目录并返回视频轨元数据）、`CoupleSyncChannelSpec.kt`（在 `ALLOWED_SYNC_BLOB_TIERS` 扩充 `"motion"` / `"motion_video"` 层级，纳入 `32 MiB` 单文件上限、暗室路径硬拦截与 ISO-BMFF/MP4 `ftyp` 64B 首部魔数强校验）、`CoupleSyncChannelController.kt`、`MotionVideoPlayerController.kt`；
  - 修改 Flutter 同步协议与模型：`lib/services/sync/couple_sync_protocol.dart`（照片同步载荷增加可选向后兼容字段 `isMotionPhoto`、`motionBlobHash`、`motionDurationMs`）、`lib/services/sync/couple_library_bridge.dart`（及 `part_01~03.dart`）、`lib/services/motion_player_service.dart`、`lib/services/album_library_store.dart`、`lib/services/offline_vision_service.dart`（同步完成后触发快搜 `is_motion` 索引刷新）。
- **双层渐进架构、风险与回退办法**：
  - *第一层（零协议膨胀快路径）*：小米 / OPPO / vivo / 荣耀原片实况 JPEG 本身内嵌尾挂 MP4；发送端原图 `original` 同步到伴侣机落盘后，接收端原生层立即执行 `MotionPhotoParser` 本地无损提取伴生视频轨并点亮 `LIVE`（零额外网络字节，甚至与 V12.0 发送端天然兼容！）。
  - *第二层（独立伴生轨补齐路径）*：针对导入时动态轨已独立存储于 `motionVideoPath`（原 JPEG 不再内嵌视频流）的实况照，通过新增 `motion` tier 走流式分块 AEAD 加密传输与 SHA-256 校验落盘；V12.0 旧对端遇到未知字段/tier 自动忽略，安全降级展示静态原图。
  - *回退办法*：若第二层在个别极端机型联调超时，可通过特性开关先关闭独立 `motion` tier 外发、100% 保留第一层内嵌实况落盘自动提取，零协议风险保底交付主流国产实况体验。
- **验收要点**：
  1. 共享相册上传小米/OPPO/vivo/荣耀 Android 14–16 实况照后，伴侣机同 Wi-Fi/热点同步完成即显示 `LIVE` 角标，点开/长按流畅播放动态画面与现场原声，竖拍 EXIF 方向端正；
  2. 伴侣机顶栏 🔍 点「实况」胶囊以及进入「拾光 → 实况瞬间」均能立即检出该同步实况照；
  3. 安全红队单测：伪造非 MP4 文件冒充 `motion` tier、超 `32 MiB` 载荷、私享相册或暗室实况路径请求，100% 被魔数与隔离层守卫硬拦截；`F-08` 面对面换机也能将该同步实况连同动态轨完整迁移至新机。

---

### 任务卡 `C-06` · `F-07` 桌面传情升级：「传情纸条匣历史回看 + 明信片背面一键回投」

- **所属阶段与顺位**：`Stage 3` · 线 B 第 1 顺位（可与 `C-07` 并行，且必须在 `C-09` 前完成背面文件瘦身）
- **工作量估计**：**`0.5 人日（4 小时）`**
- **前置依赖项**：`Stage 1` 封板
- **改动范围（模块 / 文件）**：
  - 新增拆分组件（解除 `viewer_postcard_back.dart` `1,498` 行告警）：`lib/pages/viewer/viewer_delivery_postmark_card.dart`（明信片背面顶部传情邮戳卡 +「回投一张给 TA」按钮）、`lib/widgets/widget_delivery_history_section.dart`（小组件工坊内的「传情纸条匣」时间线列表）；
  - 修改既有文件：`lib/pages/viewer/viewer_postcard_back.dart`（顺手抽离内部独立小组件使其总行数降至 `≤ 1,400` 行，并接入邮戳卡插槽）、`lib/pages/viewer/viewer_more_menu_builder.dart`、`lib/widgets/widget_studio_sheet.dart`、`lib/services/rituals_store.dart`、`lib/services/sync/couple_space_store.dart`。
- **风险与回退办法**：
  - *风险*：曾经投递过的照片后续被用户设为隐藏、移入回收站或移入隐私暗室时，若纸条匣缓存未实时过滤会造成隐私残影。
  - *回退与防护*：纸条匣列表**不另存冗余图片副本**，每次渲染实时联表过滤 `libraryStore` 当前公开可见照片集合（与桌面小组件同级可见性门控：照片一旦隐藏/删除/入暗室，桌面与纸条匣 0ms 同步消失）；底层完全复用 M4 既有 `exchange-diary` 投递标记，零网络协议改动，回退仅需隐藏 UI 区块。
- **验收要点**：
  1. A 机连续投递 3 张不同共享照与 15 字小纸条给 B 机，B 机桌面显示最新第 3 张，打开「拾光 → 桌面杂志小组件 → 传情纸条匣」可完整回看全部 3 次传情照片、纸条与时间；
  2. 点击桌面小组件或纸条匣条目直达照片明信片背面，顶部显示专属传情邮戳与 `>= 44dp` 的「回投一张给 TA」按钮，一键可打开选图/回投；
  3. 将其中任意一张投递照隐藏或移入暗室，纸条匣中该记录立即消失，零暗室/隐藏泄露；`viewer_postcard_back.dart` 行数严格 `≤ 1,450` 行。

---

### 任务卡 `C-09` · 双人局域网同屏共赏（Co-View）「同步翻面共读悄悄话 & 同频共听留声」

- **所属阶段与顺位**：`Stage 3` · 线 B 第 2 顺位（紧随 `C-06`）
- **工作量估计**：**`1.0 人日（8 小时）`**
- **前置依赖项**：`C-06`（`viewer_postcard_back.dart` 已完成瘦身与头部状态插槽整理）
- **改动范围（模块 / 文件）**：
  - 新增组件与信令协作者：`lib/widgets/co_view_voice_sync_bar.dart`（同屏共听柔光声波状态条与「本机伴音开/关」防回声开关）、`lib/services/sync/lan_coview_back_cue_codec.dart`；
  - 修改同屏与看图页：`lib/widgets/couple_co_view_overlay.dart`、`lib/pages/photo_viewer_page.dart`（及 `photo_viewer/photo_viewer_part_02~05.dart` 中翻面状态通知与外部驱动翻面钩子）、`lib/pages/viewer/viewer_postcard_back.dart`、`lib/services/sync/lan_realtime_transport.dart`（在既有端到端 AEAD 加密 `EncryptedCoViewEnvelope` 内新增 `flip_face` `{photoId, isBack}` 与 `voice_cue` `{photoId, voiceId, action: play|pause|stop, positionMs}` 子载荷，严格校验 TTL 与防重放 `signalId`）。
- **风险与回退办法**：
  - *风险*：① 两台手机紧挨着同屏时双机扬声器同时外放有几十毫秒声学延迟产生回音；② 远端信令驱动翻面时触发看图页陀螺仪订阅计数不对称（破坏 `AC-09` `0 → 1 → 0` 门禁）。
  - *回退与防护*：① 顶部同屏状态条显式提供一键「静音本机伴音（仅看声波）」胶囊，记忆当次同屏偏好；② 远端驱动翻面统一走 `PhotoViewerPage` 既有 `_setFlippedState` 单一入口，确保 `_syncBackTiltSensorSubscription()` 在正/背/退页三态陀螺仪计数 100% 严格对称；V12.0 旧对端自动忽略新增子事件不报错。
- **验收要点**：
  1. 双机开启同屏共赏后，主控方上滑翻至明信片背面及翻回正面，伴侣端在局域网内 `< 150ms` 同步丝滑执行 3D 翻面动画，双方共读背面悄悄话；
  2. 主控方点播/暂停该图已同步的语音留声，伴侣端自动同频起播/暂停并展示声波指示，点一下「本机静音」可消除双机外放叠音；
  3. 同屏翻面再翻回正面或退出同屏看图后，`TiltSensorService` 活跃订阅数严格回归 **`0`**。

---

### 任务卡 `C-05` · `F-03` 智能成册「选片微调预览 & 多建议横滑」+ `F-04` 搜索结果原地多选批处理

- **所属阶段与顺位**：`Stage 4` · 并行线 1（与 `C-08` 100% 并行）
- **工作量估计**：**`1.0 人日（8 小时）`**
- **前置依赖项**：`Stage 3` 封板（此时同步过来的伴侣实况照片也已可被 `F-04` 搜索多选覆盖）
- **改动范围（模块 / 文件）**：
  - 新增拆分组件：`lib/widgets/smart_album_preview_sheet.dart`（半屏定高 SliverGrid 选片微调、标题编辑与「共享给 TA」可选开关）、`lib/widgets/search/memory_search_batch_dock.dart`（搜索结果底部浮动多选操作坞 + 最近 5 条本机搜索热词胶囊条）；
  - 修改既有文件：`lib/services/smart_trip_cluster_service.dart`（放开返回 Top 3 近期独立候选簇并支持按单簇 `clusterKey` 独立持久化忽略）、`lib/widgets/smart_album_suggestion_card.dart`（多条建议支持轻量 `PageView` 横滑指示点 +「预览选片」与「一键建册」双触点）、`lib/pages/home_shell_page.dart`、`lib/widgets/memory_search_sheet.dart`。
- **风险与回退办法**：
  - *风险*：半屏预览或搜索网格若误用 `shrinkWrap: true` 会违反 `G-1` 工程红线并在百张候选簇下掉帧；最近搜索词若误记删除/暗室操作后残留的敏感词会影响隐私感。
  - *回退与防护*：全部列表/网格强制采用 `CustomScrollView` + `SliverFixedExtentList` / `SliverGrid`（`0 shrinkWrap`）；最近搜索词仅保存用户主动提交的非空最多 5 个词组于应用私有偏好，提供一键「× 清空」，且应用进入暗室或清除缓存时支持联动清零。
- **验收要点**：
  1. 存在 2 段以上不同周末/城市聚类照片时，首页建议卡可左右横滑切换；点单张划走跨重启不再复现，点「预览选片」取消勾选 2 张截图并改名后建册，新相册精确只含勾选照片且默认私有（主动勾共享才同步）；
  2. 在 🔍 搜索“海边 2025”或点「双方比心 / 实况」胶囊得出结果后，长按任一结果图即刻浮出多选坞，支持一键「全选结果 / 收入相册 / 去拼图（选 2 张时激活）/ 系统分享」；
  3. 静态门禁扫描 `shrinkWrap: true` 实际代码命中保持 **`0`**。

---

### 任务卡 `C-08` · 「声纹拍立得」留声明信片与相册多选批量 4×6 实体冲印卡导出

- **所属阶段与顺位**：`Stage 4` · 并行线 2（与 `C-05` 100% 并行）
- **工作量估计**：**`1.0 人日（8 小时）`**
- **前置依赖项**：`Stage 3` 封板
- **改动范围（模块 / 文件）**：
  - 新增拆分组件与原生采样器：`lib/widgets/postcard_batch_print_sheet.dart`（批量冲印版式预览：经典拍立得留白版 / `4×6` 英寸 `1200×1800` 标准相纸冲印版、串行进度条与随时取消控制）、`android/app/src/main/kotlin/com/withyou/couple_photo_prototype/VoiceWaveformExtractor.kt`（纯离线利用 `MediaExtractor` / 轻量帧能量采样提取 36 段 `[0.12..1.0]` 归一化振幅包络，对 `.m4a/.aac/.ogg/.wav` 设 2 秒超时保护与确定性降级包络）；
  - 修改既有文件：`lib/widgets/postcard_export_sheet.dart`（当照片含本地或已同步留声时展示「印上真实声波纹与时长铭牌」`PureSwitch` 与矢量声波绘制器 `VoiceWaveformStampPainter`）、`lib/pages/album_page.dart`（多选底栏接入「批量冲印卡」入口）、`lib/pages/viewer/viewer_more_menu_builder.dart`、`VoiceNoteController.kt`、`PostcardExportController.kt`。
- **风险与回退办法**：
  - *风险*：用户一次多选 30~50 张 48MP 大图批量渲染 `4×6` 高清冲印卡时，若并发渲染会瞬间撑爆 GPU/Bitmap 内存导致 OOM。
  - *回退与防护*：强制采用**单张严格串行流水线**（单次上限 50 张，超出温和提示分批冲印）：解码第 `i` 张 → 离屏绘制导出落盘系统相册 → 立即 `ui.Image.dispose()` 并每 5 张调用 `PhotoImageProviders.releaseHighResViewerCache()` → 再解码第 `i+1` 张；途中点「停止」即刻干净中断，已导出张数完好保留在系统相册。**全程 100% 静态图像渲染，严禁触碰任何视频合成（`F-06` 永久禁止）**。
- **验收要点**：
  1. 含留声的照片打开「导出明信片」，开启「声波纹印章」后拍立得/胶片卡留白处渲染出细腻的矢量声波条、录音日期与 `00:14` 时长铭牌，无留声照片不显示多余空开关；
  2. 相册长按多选 15 张照片（混合横竖拍与伴侣 `sync://` 已同步照片）执行「批量导出 4×6 冲印卡」，进度平稳推进、支持中途取消，导出的 PNG/JPEG 比例精确为 `2:3`（4×6 英寸）、EXIF 方向端正、内存曲线平稳无阶梯上涨。

---

## 三、分阶段里程碑、门禁验证与出包策略

### 3.1 每阶段标准闭环检查清单（Stage Gate）

**每一个 Stage（Stage 1 ~ Stage 4）代码合入后，必须严格按序通过以下 4 步才能放行进入下一 Stage**：

1. **反重力自检全绿**：跑通 `G-1`（`flutter analyze --no-pub` 0 issues、0 `material.dart`、0 `shrinkWrap: true`、0 UI 网盘字样、`A-02` 拆分文件 `≤ 1,500` 行）+ `G-2`（17 套历史定向回归 + 当前 Stage 新增 `test/v12_1_stageN_*.dart`）+ `G-3`（全量 `1,060+` Flutter 单测 0 失败 0 跳过）+ `G-4`（6 套原生 `.ps1` 串行全绿）+ `G-5`（离线 `:app:testDebugUnitTest` + 双变体 Manifest 17 项权限白名单）。
2. **GPT 高配模型红队审查**：针对本 Stage 变更集做专项代码红队审计，所有 `P0 / P1 / P2` 问题原阶段清零，绝不带病流转到下一阶段。
3. **低配模型黑盒独立复验**：零改码权限独立重跑 `G-1 ~ G-5`（若本阶段出包则加跑 `G-6` 二进制包体与 Manifest 抽检），提交原始退出码证据。
4. **Git 阶段洁净归档**：在工作树按 Stage 形成清晰可回滚的模块化提交锚点，主仓 `D:\Codexapp\couple_photo_prototype` 核验零改动。

---

### 3.2 中间测试包策略与最终 12.1.0 出包时机

为兼顾**「早排真机大雷」**与**「不频繁刷包打扰主人」**，全周期采用 **「2 次关键节点中间包 + 1 次最终正式验收包」** 策略（Stage 2 纯自动化封板不出中间包）：

| 出包节点 | 时机 | `pubspec.yaml` 版本 | `arm64-v8a` Split `versionCode` | 签名变体 | 出包必要性与真机检查重点 |
|---|---|---|---|---|---|
| **M1 早鸟排雷包**（强烈建议） | **Stage 1 结束**（`C-03` + `C-01` 完成） | `12.1.0+3210` | **`5210`**（`> 5203`） | `qaRelease`（同 QA 证书） | **必检 2 项（仅需 5–10 分钟）**：① 验证从 V12.0 `5203` 原位 `adb install -r` 覆盖升级至 `5210` 数据零丢失；② 真机跑 `AC-01` 确认人脸识图 `supported == true && faceCount >= 1` 与首次冷启零裁切，彻底锁定模型裁剪档位并实证 `C-03` 减重后包体 `~25.2 MB`。 |
| *Stage 2 封板* | *Stage 2 结束*（`C-02` + `C-04` 完成） | *保持代码门禁态* | *不出桌面包* | — | 全套自动化门禁 + GPT 红队审查 + 低配模型测试全绿即进入 Stage 3，免去重复装机。 |
| **M2 双人深水区联调包**（按需/推荐） | **Stage 3 结束**（`C-07` + `C-06` + `C-09` 完成） | `12.1.0+3211` | **`5211`** | `qaRelease`（同 QA 证书） | 此时**全部跨机局域网特性（跨重启续传、换机预检防息屏、共享相册 Live 实况有声同步、桌面传情纸条匣、同屏翻面共听）均已完工**。可在 Stage 4 开发本地功能的同时，提前在双机真机预验跨品牌实况互传与同屏音效。 |
| **V12.1.0 最终全量交付包** | **Stage 4 结束**（`C-01 ~ C-09` 全 9 项完成且 `G-1~G-6` 全绿） | `12.1.0+3212` | **`5212`** | `qaRelease`（默认连续覆盖轨）/ `release`（配置正式证书后） | 执行 `scripts/verify_v12_release.ps1` 全套 8 项二进制硬校验与 `A-05` SHA-256 溯源，交付双机真机全场景总验收。 |

### 3.3 版本号与构建号递增硬规则（严防同码混包）

1. **Split ABI 偏移公式锁死**：单 `arm64-v8a` APK 实际 `versionCode = pubspecBuildNumber + 2000`（如 `+3210 → 5210`、`+3211 → 5211`、`+3212 → 5212`）；每次修改 `pubspec.yaml` 必须同步更新 `android/local.properties` 中的 `flutter.versionName` 与 `flutter.versionCode`。
2. **一包一码、严格单调递增**：吸取 V12.0 M2–M5 共用 `5203` 的教训，**任何一次重新构建对外交付的 APK（包括终验发现真机微调重打），构建号必须严格 `+1`（`+3213 → 5213`、`+3214 → 5214`）**，确保手机系统设置与诊断日志一眼能唯一对应具体构建产物。
3. **桌面目录隔离纪律**：全程**严禁修改、删除或写入 `C:\Users\momo\Desktop\12.0\`**；12.1 新产出的安装包统一放入新建独立目录（建议 `C:\Users\momo\Desktop\12.1\`，用中文大白话命名 `.apk`，目录内严禁生成任何 `.md` / `.txt` 文档）。

---

## 四、总工期估计、关键路径与风险清单

### 4.1 分阶段工时与总工期估算表

| 阶段 | 包含任务 | 反重力开发（含 TDD 单测） | GPT 红队审查 + 整改 + 低配模型复验 | 出包与真机验收缓冲 | 阶段小计（人日 / 小时） |
|---|---|---:|---:|---:|---:|
| **Stage 1** | `C-03` (8h) + `C-01` (4h) | 1.5 人日 (12h) | 0.5 人日 (4h) | 0.25 人日 (2h，M1 `5210` 早验) | **2.25 人日（18h）** |
| **Stage 2** | `C-02` (8h) + `C-04` (8h) | 2.0 人日 (16h) | 0.5 人日 (4h) | —（自动化封板） | **2.50 人日（20h）** |
| **Stage 3** | `C-07` (16h) + `C-06` (4h) + `C-09` (8h) | 3.5 人日 (28h) | 0.75 人日 (6h) | 0.25 人日 (2h，M2 `5211` 预验) | **4.50 人日（36h）** |
| **Stage 4** | `C-05` (8h) + `C-08` (8h) + 总集成收口 | 2.0 人日 (16h) | 0.75 人日 (6h) | 1.00 人日 (8h，`5212` 双机总验) | **3.75 人日（30h）** |
| **全量合计** | **`C-01 ~ C-09` 全 9 项** | **9.0 人日（72h）** | **2.5 人日（20h）** | **1.5 人日（12h）** | **`13.0 人日（104 有效工时）`** |

- **日历交付周期折算**：
  - **单工作树串行稳态模式**：约 **6 ～ 8 个自然日**（多智能体流水线紧凑衔接）；
  - **正交双线并行加速模式**（在 Stage 3 并行跑 `C-07 ∥ C-06`，在 Stage 4 并行跑 `C-05 ∥ C-08` 后合入主工作树统一跑门禁）：可净压缩关键路径约 **1.5 ～ 2.0 人日**，总周期缩短至 **约 11.0 人日（5 ～ 6 个自然日）**。

---

### 4.2 关键路径（Critical Path）

全案最长决定性链路（任一环节延误将直接顺延终包时间）：

> **`C-03`（清退网盘死代码腾包体 + 建立 `verify_v12_release.ps1`）** $\longrightarrow$ **`C-01` + 主人真机 `AC-01` 首验（锁定 ML Kit 人脸模型裁剪档位）** $\longrightarrow$ **`C-02`（`sync_staging` 跨重启磁盘分片续传底座）** $\longrightarrow$ **`C-07`（双人共享相册 Live 实况照片有声动态同步与多厂商格式兼容）** $\longrightarrow$ **Stage 4 全量 R8 出包（`5212`）与主人双机全场景真机总验收**。

*非关键路径浮动任务*：`C-04`（可与 `C-02` 部分并行）、`C-06 → C-09`（在 Stage 3 与 `C-07` 16h 长任务并行，拥有约 4h 浮动余量）、`C-05` 与 `C-08`（在 Stage 4 相互零耦合可并行）。

---

### 4.3 全量风险清单与预置应对预案

| 风险编号 | 级别 | 风险描述 | 触发阶段 | 预置缓解与秒级回退方案 |
|---|---|---|---|---|
| **`R-01`** | **P0** | **ML Kit 人脸识图待真机验证 & `C-01` 排雷依赖主人真机反馈**：M5 删除 `contours.tfl` 后尚未在物理真机实证 `analyzeBatch` 返回 `supported == true && faceCount >= 1`；若主人暂未介入 Stage 1 早验，风险会延续到终验才暴露。 | Stage 1 / Stage 4 | Stage 1 打出 `5210` 早鸟包请主人优先花 5 分钟测 1 张正脸照；若特定 ROM 触发静默降级，切回保留 `contours.tfl`（`+1.02 MB`），同时在 `build.gradle.kts` 启用 `Tier-1C` 裁剪 `LMprec_600.emd`（`-0.80 MB`）或叠回 `C-03` 减重（`-0.25 MB`），成包仍稳控 **`< 25.7 MB`**。 |
| **`R-02`** | **P0** | **生产正式签名未配置与老机覆盖冲突**：当前无生产 `key.properties`，全部历史包均为 QA Debug 证书签名；若终包切正式生产证书，现有测试机直接覆盖安装会报 `INSTALL_FAILED_UPDATE_INCOMPATIBLE`。 | Stage 1 / Stage 4 | 出包前由主人明确签名轨道：① 保持 `qaRelease` 同证书连续覆盖升级；② 若正式启用生产 Keystore，先在老机用 Stage 2 强化后的 **`F-08` 面对面换机** 将整库+暗室无损迁至新签名环境。 |
| **`R-03`** | **P1** | **9 项全量叠加后的 `26,000,000 B`（`26.00 MB`）包体红线挤压**：9 项新增业务代码预计增加 `libapp.so` 与 `classes.dex` 压缩体积约 `120 ~ 220 KB`。 | 全周期（G-6 守门） | Stage 1 先行执行 `C-03` 清退网盘死代码与 R8 保活（预计先减 `180 ~ 300 KB`），实现「增减相抵后净体积持平或略降（`~25.3 ~ 25.6 MB`）」；每次 Stage 出包均由 `verify_v12_release.ps1` 硬卡字节数。 |
| **`R-04`** | **P1** | **`C-03` 清退网盘类炸毁 `M1NativeGateTest` 与 15 套历史回归套件**：`M1NativeGateTest.kt:64`、`verify_v11_release.ps1:985` 及 15 套 V11 测试直接断言了 `WebDavSyncController` / `WebDavSyncTransport`。 | Stage 1 | 在 `C-03` 任务卡内将「门禁契约从保活 WebDAV 切换为反向禁止 WebDAV 字节码残留」列为正式设计变更，逐个重构 15 套测试中的通用协议用例至内存/LAN Transport，禁止粗暴删减非网盘核心断言。 |
| **`R-05`** | **P1** | **`C-07` 跨品牌国产 Android 14–16 实况格式差异与大文件边界**：小米/OPPO/vivo/荣耀实况尾挂偏移与音轨编码各异，且部分已编辑实况可能分离为独立视频轨。 | Stage 3 | 采取「内嵌原图落盘自动复用 `MotionPhotoParser`（已有 29 项 OEM 实况矩阵守护）+ 独立 `motion` tier 32 MiB 沙箱流式传输」双保险；任一品牌独立轨异常可降级回纯内嵌解析而不影响原图同步。 |
| **`R-06`** | **P1** | **共享大文件突破 `A-02`（`≤ 1,500` 行）红线**：`viewer_postcard_back.dart` 已达 `1,498` 行，`CoupleSyncChannelDbAndMediaExt.kt` 已达 `1,128` 行。 | Stage 3 | 严格执行 1.2 节拆分约定：所有新增 UI 块与原生扩展一律建独立新文件（`viewer_delivery_postmark_card.dart`、`CoupleSyncChannelMotionExt.kt` 等），并在 `G-1` 门禁脚本中加入拆分家族行数自动巡检。 |
| **`R-07`** | **P2** | **`C-08` 批量 4×6 高清冲印峰值内存、`C-04` 换机唤醒锁残留与 `C-09` 近场双机外放回音**。 | Stage 2 / 3 / 4 | `C-08` 强制单张串行渲染 + 逐张释放纹理；`C-04` 用 `try/finally` + `dispose` 双重释放 `WakelockService`；`C-09` 顶栏标配一键「本机伴音静音」胶囊。 |

---

## 五、四级流水线分工、交付证据与主人参与清单

### 5.1 流水线角色职责与模型分工（严格遵循项目规范）

1. **开发执行方 · 反重力（Antigravity · Gemini 4 Carbon）**
   - 负责在权威工作树内按 Stage 1 → Stage 4 顺序执行 TDD 红→绿开发、模块化拆分子文件、保持 `0` 越界改动，并在提测前本地跑绿 `G-1 ~ G-5` 全套自动化校验。
2. **代码审查与红队测试方 · GPT 高配审查模型（按项目既有规则选用 Codex / `GPT-6.3-Astra`）**
   - 负责每阶段独立静态红线扫描、并发/异步竞态（`AsyncEpochGuard`）、原生文件沙箱（`canonicalFile`）、暗室与隐藏照零泄露边界、R8 保活匹配性红队代码审查，独立复跑测试并输出分级（`P0/P1/P2`）审查报告，直至复审清零。
3. **黑盒独立复验方 · 低配模型（低智能度测试 Worker）**
   - **铁律约束**：**零业务源码修改权限、零测试断言删改/放宽权限**。负责在洁净状态下黑盒复跑 `G-1 ~ G-5` 全套命令、逐条核对 Debug/Release/qaRelease 合并 `AndroidManifest.xml` 17 项权限白名单、抽检 APK 字节数与 `STORED` 未压缩条目；任何报错附原始终端日志直接打回开发方。
4. **出包签收与真机验收方 · 出包脚本 + 主人（人工参与）**
   - 开发/构建方通过 `scripts/verify_v12_release.ps1` 产出 R8 APK 与 `A-05` 溯源单；**主人**负责关键决策拍板及双机物理真机实测验收。

---

### 5.2 各阶段验收责任人与必交硬证据矩阵

| 阶段 | 代码红队签收 | 黑盒门禁签收 | 真机签收 | 阶段必交硬证据清单 |
|---|---|---|---|---|
| **Stage 1**（`C-03, C-01`） | GPT 审查模型 | 低配测试模型 | **主人**（建议早验 `5210` 包 `AC-01`） | 1. `git status/diff --stat`（证主仓与 `Desktop\12.0` 零触碰）；<br>2. `dexdump` 证明 `WebDavSyncController` 为 `0` 且 57 核心类存活；<br>3. `G-1~G-5` 全绿终端日志；<br>4. M1 包 `5210` 体积（`≤ 25.35 MB`）、SHA-256 及真机 `AC-01` 识图 `supported=true` 截图/记录。 |
| **Stage 2**（`C-02, C-04`） | GPT 审查模型 | 低配测试模型 | 免真机（自动化封板） | 1. 进程重启后仅续传剩余分片且 SHA-256 一致的自动化回归日志；<br>2. 换机缺伴侣原图预检拦截、一键拉齐与 `Wakelock` 三态零残留单测证据；<br>3. `G-1~G-5` 全绿独立复跑报告。 |
| **Stage 3**（`C-07, C-06, C-09`） | GPT 审查模型 | 低配测试模型 | **主人**（可选预验 `5211` 跨机实况/同屏） | 1. `A-02` 行数核验单（证 `viewer_postcard_back.dart` 等全部拆分家族 `≤ 1,500` 行）；<br>2. 实况内嵌解包 + 独立 `motion` tier 魔数/沙箱红队单测日志；<br>3. 纸条匣暗室/隐藏即时消隐与同屏翻面陀螺仪 `0→1→0` 单测日志；<br>4. M2 包 `5211` 二进制冒烟报告。 |
| **Stage 4**（`C-05, C-08` + 总出包） | GPT 审查模型（全量终审） | 低配测试模型（全量黑盒） | **主人**（`5212` 双机全场景总签收） | 1. `G-1~G-6` 全套门禁一次性全绿汇总（`1,080+` Flutter 单测、6 套 PS1、JUnit 全绿）；<br>2. 9 大分类 APK 压缩字节对照表（证 `Length ≤ 26,000,000 B`）；<br>3. `aapt2` 17 项权限、`apksigner` 证书指纹与 `A-05` 双端 `SHA-256 MATCH=True` 溯源单；<br>4. 主人双机真机 12 项验收通过确认。 |

---

### 5.3 主人需要人工参与的点（3 项前置拍板 + 12 项双机真机验收清单）

#### A. 开工与出包前需主人拍板的 3 个事项

1. **签名轨道决策**：V12.1.0 最终包是继续使用与 V12.0 同证书的 **R8 `qaRelease` 测试签名**（老测试机可直接覆盖升级保留全部现有相册与暗室），还是本次注入正式生产 Keystore 切换为**正式生产签名**（老测试机先用 `F-08` 面对面换机迁出数据后再装正式版）？
2. **12.1 桌面放包目录确认**：在绝对不动 `C:\Users\momo\Desktop\12.0\` 的前提下，12.1 产出的测试/正式安装包是否统一存放在新建的 **`C:\Users\momo\Desktop\12.1\`** 目录（仅放中文大白话命名的 `.apk`，零文档）？
3. **中间早鸟真机验证节奏**：是否方便在 **Stage 1 完成后（M1 包 `5210`）** 先花 5 分钟在真机装包看一眼「离线识图自检是否显示正常 + 冷启有无黑边裁切」，以便最早锁定模型裁剪档位？（若主人希望只测一次，也可全部留待 Stage 4 最终包 `5212` 一次性总验）。

#### B. 主人双机真机验收清单（全场景 12 项，全程可关移动数据纯局域网实测）

- **准备设备**：主力真机 A、伴侣真机 B（Android 14–16，支持 120Hz，含国产实况照片样本与 5,000+ 图库），以及 1 台可清空数据的备用新机 C（专测面对面换机，保护主力机图库）。

| 序号 | 验收项（对应任务/基线） | 真机操作简述与通过标准 |
|---:|---|---|
| **1** | **离线识图健康、字体与音效首验**（`C-01` / `AC-01`） | 导入 10 张含正脸、双人、猫、海边新照片；进设置 → 存储空间展开，核对**「本机离线智能识图：正常（已索引 X 张）」**且人像裁剪焦点正常（测试员同步核对 `analyzeBatch` `supported=true, faceCount>=1`）；检查纪念日数、6 位码等宽对齐，试听快门/翻面/火漆/海浪 8 项声音正常。 |
| **2** | **同签名覆盖升级与冷启零裁切**（`C-01, C-03` / `AC-02, AC-08`） | 在装有 `5203` 的手机直接覆盖安装 `12.1.0`（`5210/5212`），旧相册、暗室、悄悄话、留声、红心、纪念日、配对 100% 完好；强杀冷启 5 次（≤350ms、零暗室闪出），测横竖屏切换与 1.5x 大字号无黑边、无裁切挤压；全站无任何网盘字样，设置/换机弹窗视觉统一好按。 |
| **3** | **同 Wi-Fi/热点秒连与跨重启大图断点续传**（`C-02` / `AC-03`） | A/B 同连 Wi-Fi（及切个人热点、开 TUN 代理、试 6 位短码）1–3s 免扫码连线；A 发 30 张 15–25MB 原图，**传到一半直接强杀退掉 B 机 App 再重开**，观察顶栏传输队列从已落盘 MB 处**接着断点续传跑完**，收发原图清晰一致（哈希相同），边传边滑相册零卡顿。 |
| **4** | **共享相册实况照片（Live Photo）有声同步**（`C-07`） | A 机向共享相册导入小米/OPPO/vivo/荣耀实况照片，B 机同步完成后照片左上角自动亮起 **`LIVE`** 标；在 B 机点开/长按可流畅播放动态画面与现场原声，且 B 机顶栏 🔍 点「实况」胶囊能搜出该图。 |
| **5** | **投递到 TA 桌面、纸条匣回看与背面回投**（`C-06` / `AC-04`） | B 机放 2×2/4×2/4×4 小组件；A 连续投递 2 张不同共享照与 ≤15 字小纸条（含表情，试 16 字被拦）；B 点桌面小组件直达照片背面，顶部显示**传情邮戳与「回投一张给 TA」按钮**；打开小组件工坊**「传情纸条匣」**能回看前一条被覆盖的传情；将该图隐藏或移入暗室后，桌面与纸条匣双端立刻消失。 |
| **6** | **双人同屏共赏：同步翻面与同频共听留声**（`C-09`） | A/B 同网开启同屏看图，主控方上滑翻到明信片背面，伴侣机同步 3D 翻面共读悄悄话；主控方点播该图留声，伴侣机同频起播并显示声波条，点「本机静音」可消除双机外放回音。 |
| **7** | **面对面换机：缺图预检拉齐与防息屏进度**（`C-04` / `AC-05`） | 旧机 A（含未下载原图的伴侣共享照、单图双留声、交换日记、实况、暗室）点面对面换机 → 弹出**预检清单并提示一键拉齐缺失伴侣原图**；拉齐后用备用机 C 扫码传输（确认**全程屏幕常亮不息屏、显示确定百分比与 MB/s 速率**；先测 50% 断网不伤 C 原有相册，再重扫完整传完，核对双留声连播、实况可播、日记只读、暗室进出正常）。 |
| **8** | **智能成册选片预览与多建议横滑**（`C-05` / `AC-06`） | 导入两段周末聚会/出游照片，首页顶部建议卡可左右横滑；点「预览选片」勾掉 2 张废片并改名后建册，核对成册照片精确无误、默认私有，划掉的建议卡重启不再出现。 |
| **9** | **毫秒快搜与结果长按原地多选批处理**（`C-05` / `AC-06`） | 点顶栏 🔍 测「海边 2025」「双方比心」（单方比心不误中）与最近搜索词胶囊；在搜索结果中**长按多选照片**，底栏一键测试「收入相册 / 去拼图 / 系统多图分享」顺畅生效。 |
| **10** | **声纹拍立得与相册多选批量 4×6 冲印导出**（`C-08`） | 选一张带留声的照片点「导出明信片」，开启**「声波纹印章」**导出检查声波与时长铭牌；回相册长按多选 10+ 张照片点**「批量导出 4×6 冲印卡」**，测试中途取消与完整导出，去系统相册核对画面清晰、方向端正、无闪退。 |
| **11** | **120Hz 万图流畅度与省电护栏**（`AC-07, AC-09`） | 5,000+ 图库连续快滑 15s、反复进退大图/拼图/放映室 10 轮不掉帧不涨内存；看图正/背/退陀螺仪按需断电（`0→1→0`）；平板时钟静态降 30/60Hz；退后台锁屏 30 分钟核验无残留唤醒锁（含跑完 `C-04` 换机后）。 |
| **12** | **经典核心边界总回归**（`AC-10`） | 双 `sync://` 伴侣照拼图保存、默契挑图末张与揭晓页真撤回重投、无日期老照片「全选当天」不跨天、+30 天异常时间隔离与校时重连收敛、20 张照片批量进出暗室无残留无崩溃。 |

---

## 六、全局不可逾越约束与红线

本规划及后续 Stage 1 ～ Stage 4 实施全过程，严格锁定以下硬约束不变：

1. **纯局域网铁律（不上云 / 不做网盘）**：只保留局域网（同 Wi-Fi / 手机个人热点 / 6 位短码 / 面对面一次性换机码），严禁引入或恢复任何公有云、自建账号、中继服务器或 WebDAV 网盘，并由 `C-03` 彻底清退底层历史残留代码。
2. **零新增复杂一级导航**：严守底部三 Tab + `+` 创作入口既有骨架，`C-01 ~ C-09` 全部自然生长在现有设置、传输队列、看图背面、小组件工坊、搜索抽屉与明信片面板内。
3. **现有功能 100% 不删不降级**：6 大拾光仪式、4 大双人共管板块、暗房参数色票、全套主题与隐私暗室、加密 `.withyou` 文件备份/恢复、火漆时光信全部完好保留，高频操作步数只减不增。
4. **`F-06` 永久移除，绝不触碰**：`F-06`（有声回忆短片 MP4 视频合成）已永久移除，不做任何视频编码混流功能或引入相关原生编解码依赖（`C-08` 声纹拍立得为 100% 纯静态图像渲染）。
5. **不改系统设置、不扩权、不外发数据**：严禁运行任何修改开发机或手机系统设置的命令；锁死 17 项 Android 权限白名单（0 新增权限、0 `FOREGROUND_SERVICE`、`allowBackup=false`、`usesCleartextTraffic=false`）；0 遥测、0 统计 SDK、0 在线下载模型或资源，未配对态 0 局域网广播。
6. **现场与桌面目录零污染**：不修改源码主仓 `D:\Codexapp\couple_photo_prototype`；不动 `C:\Users\momo\Desktop\12.0\` 任何现有文件；后续桌面出包目录仅允许存放 `.apk` 安装包，严禁写入任何 `.md` / `.txt` 文档。
