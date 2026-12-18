# 与你同框 V12.4 · 契约缺口记录与协作备忘（H1–H6 / A4 / 分享路径）

2026-12-18 · Antigravity → Codex 契约核对单（基于基线 `aef80b2`）

> 说明：当前共享契约 `docs/V12_4_CONTRACT.md` 尚未由 Codex 提交。本文档按任务书协作规则，基于 V12.3 合并基线（`aef80b2`）实查结果，逐项记录 **H1–H6 缺失的接口与状态**、**现有分享调用路径复核清单** 以及 **A4 生命周期排查基线**。接口未提供期间，前端不虚构正式运行数据，仅通过独立纯视图组件与固定样例测试推进 A0 静态验收。

---

## 1. H1–H6 契约缺口清单

### H1 · 同步传输与对端回执（对应 A1 / O-18 / O-12 / T01–T04、T07）
- **触发步骤**：配对双机在共享相册发送 100 张照片（含 8 张实况），展开同步中心查看批次汇总、相册 → 单张 → 原图/实况/留声组件状态，或在看图页打开单图详情（`ViewerExifDarkroomSheet`）。
- **现有值**：
  - `SyncTransferQueueItem`（`lib/services/sync/sync_transfer_queue_models.dart:16-45`）仅含 `itemKey / photoId / albumId / displayTitle / tier / direction / status(queued|transferring|completed|failed) / transferredBytes / totalBytes / resumedFromBytes / attemptCount / lastErrorMessage / updatedAtMs`。
  - `SyncTransferQueuePresentation.summarizeReceipts`（`lib/widgets/sync_transfer_queue_sheet.dart:159`）已预留 `peerConfirmedItemKeys`，但在无对端信号时仅降级显示「本机发送完成 · 等待确认」（文件维度）。
  - `ViewerExifDarkroomSheet`（`lib/widgets/viewer_exif_darkroom_sheet.dart:238`）尚无单图维度的本机原图状态、实况伴生状态、发送确认状态及未知大小安全占位。
- **期望值**：
  1. 批次与照片去重聚合契约：每批固定获授权照片列表与承诺交付组件集合（`original` / `motion` / `voiceNote`；只有静图时显式标明「仅发送静图」），重试不扩大分母。
  2. 组件级明确状态枚举：区分 `waitingPeerDownload`（等待对方下载原图）、`transferring`、`sentWaitingAck`（已发送，等待对方确认）、`peerUnsupported`（旧端版本无法确认保存）、`peerConfirmed`（对方已保存 + `confirmedAtMs`）、`peerDiskFull`（对方空间不足）、`localDiskFull`（本机空间不足）、`failed`（含结构化原因）、`revoked`（身份失效或共享已撤销）。
  3. 主动查询动作：支持对端已声明回执能力时暴露 `queryPeerReceipts(batchId / photoIds)`，以及缺失组件单独补传入口（如仅补传实况视频）。
  4. 单图同步状态查询接口：供看图页详情读取当前照片本机原图/实况可读状态、文件大小（未知返回 `null`，绝不返回 `0`）与最近确认状态及时间。
- **受阻操作**：A1 正式接入 `CoupleSyncCenterPage`、`SyncTransferQueueSheet` 与 `ViewerExifDarkroomSheet` 的真实回执汇总、按需拉取状态和单独补传按钮。

### H2 · 中断队列与一键继续（对应 A2 / O-20 / T05、T06、T18）
- **触发步骤**：发送或接收中途断网/强杀进程后重启应用，打开同步中心或传输队列弹层，点击「继续传输」或「取消传输」，或在队列存在期间解绑/撤销共享。
- **现有值**：
  - `LanPersistentResumeStore`（`lib/services/sync/lan_persistent_resume_store.dart:9`）仅提供底层分片 staging 读写与偏移查询；上层 `SyncTransferQueueTracker` 为纯内存态，重启后队列清空，无持久化恢复清单快照。
- **期望值**：
  1. 恢复队列状态机快照：`loading`、`resumable`（可续传有效前缀）、`restartRequired`（临时前缀丢失或重新加密，需从头发送该组件）、`sourceUnavailable`（本地文件已更换或不可读，需重新选择）、`manifestReadFailed`（读取恢复清单失败，保留原记录并允许重试，绝不当作空队列）、`cancelled`、`revoked`。
  2. 显示安全边界：恢复记录不持久化敏感标题/路径，由当前获准图库实时解析展示；若身份失效或共享撤销，立即返回 `revoked` 并清空缩略图与详情数据。
  3. 显式幂等操作：`resumeBatch(batchId)` 与 `cancelBatch(batchId)`（含进行中防连点状态、`inFlight` 互斥与取消结果反馈，确保取消后在途回调不再复活任务）。
- **受阻操作**：A2 正式接入持久化恢复条、区分「继续传输」与「重新发送」、以及带取消范围说明的真实队列终止动作。

### H3 · 存储分类与安全清理（对应 A3 / O-22 / T08）
- **触发步骤**：在设置页打开存储管理/空间瘦身，查看各存储分类占用与可释放估算，勾选允许清理的类别并执行清理。
- **现有值**：
  - `gallery_settings_sheet.dart:1320-1530` 使用 `StorageHealthAuditReport` 展示总占用与「一键清理残留文件」，但字节字段为非空 `int`（无法区分「0 字节」与「统计未知/不可读」），且仅返回 `reclaimedBytes`，未返回分类勾选、跳过数与占用跳过原因。
  - `SettingsStorageSlimSheet`（`lib/widgets/settings/settings_storage_slim_sheet.dart`）目前仅覆盖重复原图合并、相册占用与最大 50 文件。
- **期望值**：
  1. 明确双分组结构：
     - **可安全清理组**（仅含确定可重建缩略图、无任务引用的失效临时片段），每项带 `knownBytes: int?`（未知返回 `null`）、`canClean: bool`（底层无法证明安全时强制 `false` 并附限制说明）。
     - **受保护范围组**（本地原件与留声、已下载共享原图、固定保留文件、活动传输暂存、回收站、暗室、未知归属），只展示不提供清理勾选；回收站单独列示且移入回收站不计入可释放量。
  2. 清理执行结果契约：`actualReclaimedBytes`、`cleanedCount`、`skippedCount`、`failedCount` 以及结构化跳过原因列表（如“正在导出 / 传输占用 / 读取中”），支持统计失败时退出与重试，无有效统计时禁用清理按钮。
- **受阻操作**：A3 正式接入按类勾选清理、未知态禁用保护与清理结果差异解释。

### H4 · 导入报告、待整理与批量操作（对应 A5 / O-14、F-01、O-10 / T09、T10）
- **触发步骤**：用户选中 300 张旅行照片导入（中途可能中断或部分失败），完成后查看导入报告、单独重试失败项，点击「整理这次导入 / 继续整理这次导入」按拍摄日期分组整理、标记完成、归册（含共享相册影响预览）与批改日期。
- **现有值**：
  - `MediaImportService.maxImportBatchSize = 100`（`lib/services/media_import_service.dart:347`），`MediaImportResult` 仅含 `photos / failureCount / failureReasons`。
  - `BackgroundImportSummary`（`lib/services/background_import_coordinator.dart:23`）仅有 `totalRequested / succeededCount / failedCount / cancelled`，未区分「已跳过」与「重复候选待确认」，也无逐项失败原因、单批重试接口或跨重启的「待整理批次」持久化记录。
  - `HomeTimelineView` 的 `_TimelineDateSectionHeader`（`lib/pages/home/home_timeline_view.dart:2439`）尚无按天全选交互，而 `AlbumPage:5486` 已有相册内「全选当天」按钮。
- **期望值**：
  1. 导入批次报告契约：`batchId`、`selectedCount`、`importedCount`、`skippedCount`、`failedCount`、`duplicatePendingCount`、`cancelledCount`、`pendingCount`（严格守恒之和 = `selectedCount`），附失败项清单（`itemId / displayLabel / reasonCode(unreadable|diskFull|permissionChanged|unknown) / retryable / requiresReselect`）。
  2. 失败重试动作：`retryFailedItems(batchId, itemIds)`（重试前核对已成功记录防重复；源授权过期时返回需重选状态）。
  3. 待整理批次契约：仅收录 V12.4 上线后本机新导入且尚未确认整理完的照片；支持跨重启恢复进度、按拍摄日期分组、标记完成/撤销标记；区分目标相册已选（文案「继续整理这次导入」）vs 未整理。
  4. 归册影响预览契约：提供 `previewAlbumAssignment(photoIds, targetAlbumId)`，明确返回是否涉及共享相册、新增可见成员/对象、将新增共享张数；无法可靠判断共享范围时返回 `allowLocalOnly = true`。
  5. 可见性联动：照片移除、转入暗室或撤权时同步从批次列表、计数、封面失效。
- **受阻操作**：A5 正式接入导入报告逐项失败重试、跨重启待整理队列及共享归册影响预览。*（注：不依赖新契约的日期组全选/取消与隐藏选中提示视图交互可按既有 `AlbumLibraryStore` 提前验证。）*

### H5 · 我喜欢的 / 我们都喜欢（对应 A6 / F-02 / T11）
- **触发步骤**：在现有搜索与筛选页切换「我喜欢的」与「我们都喜欢」，查看列表、离线历史时间、空态或读取异常态，点进看图器或明信片制作页。
- **现有值**：
  - `PhotoSearchFilter`（`lib/services/library_query_selector.dart:247`）有 `onlyFeatured` 与 `onlyMutualHeart`，`MemorySearchSheet:567` 通过 `space.isPaired && space.dualHeartStateOf(photo.id).isMutual` 判定。
  - 现有筛选条 `lib/widgets/search/memory_search_catalog.dart:108` 仅有「双方比心」胶囊，没有独立的「我喜欢的 / 我们都喜欢」分段切换；且未暴露「最近同步时间」「共同数据不可用/读取失败」「双机是否具备区分双方心动的证据」状态字段。
- **期望值**：
  1. 明确区分「我喜欢的（个人心动）」与「我们都喜欢（当前共享范围内双方均心动同一照片）」的统一查询快照。
  2. 附带可用状态枚举：`available`、`unpaired`（未配对）、`empty`（已配对但尚无共同心动）、`offlineStale`（离线，附 `lastSyncedAtMs`）、`unsupportedOrUnverified`（无法可靠区分双方心动时降级保留个人精选）、`loadFailed`（读取失败，带重试入口）。
  3. 撤销心动、取消共享、转暗室、解绑时实时广播变更通知，UI 立即重算并刷新结果与制卡入口权限。
- **受阻操作**：A6 接入「最近同步时间」「读取失败/降级状态」与经双机核实的共同心动查询快照。

### H6 · 分享结果预览（对应 A7 / F-08 / T12）
- **触发步骤**：用户在相册多选、看图页「更多 → 分享」、搜索结果批量底栏点击分享，或进入明信片导出页。
- **现有值**：
  - `choosePrivatePhotoShare`（`lib/widgets/private_photo_share_choice.dart:8`）当前为无预检的 `AlertDialog`，无法提前告知所选照片中有多少张支持 JPEG/PNG 隐私副本、多少张因 HEIC / ICC / 损坏而不支持，也无法在确认页按批次动态禁用「隐私分享」并引导「返回重选」。
- **期望值**：
  1. 分享前格式预检契约：`analyzeShareSelection(List<PhotoItem> photos)` 返回 `totalCount`、`supportedPrivateCopyCount`、`unsupportedCount`、`hasMotionCompanionCount`、`unsupportedReasons`（如 HEIC / 含 ICC 色彩配置 / 损坏或不可读）与 `removedMetadataLabels`（如定位、设备型号、拍摄参数、附加动态片段）。
  2. 原图选择规则：原图选项由用户每次显式点选，绝不持久化记忆原图为默认选项；整批或混合批次存在不支持项时不允许直接隐式放行隐私副本，需明确提示并支持返回重选。
  3. 两次权限校验保持由既有链路执行，并在权限等待期间撤权/隐藏/进暗室时返回明确中止结果。
- **受阻操作**：A7 正式接入真实文件头格式预检（HEIC / ICC / 损坏判定）；确认弹层 UI 布局、文案、状态切换与两次授权封装可在不改动底层通道的前提下先完成静态验证。

---

## 2. 现有分享确认与明信片调用路径复核清单（交 Codex 复核）

按任务书要求，列出当前全部照片分享与明信片外发的权限校验调用路径，V12.4 改造 A7 时须 100% 保留：
1. **单图分享（看图页更多菜单）**：`lib/pages/viewer/viewer_more_menu_builder.dart:65-102`
   - 流程：`PhotoShareSnapshot(entry, libraryStore, coupleSpaceStore)` → `choosePrivatePhotoShare(context)` → 二次校验 `snapshot.stillAllowed` → `MediaImportService.instance.shareFile(rawPath, privacy: privacy, canPublish: () => context.mounted && snapshot.stillAllowed)`。
2. **相册多选分享**：`lib/pages/album_page.dart:5280-5320`
   - 流程：构建批次 `PhotoShareSnapshot` → `choosePrivatePhotoShare(context)` → 逐项复查 `stillAllowed` → 原生分享通道带 `canPublish` 回调。
3. **搜索结果批量分享**：`lib/widgets/search/memory_search_batch_dock.dart:260-300`
   - 流程：同上，经 `choosePrivatePhotoShare(context)` 与 `PhotoShareSnapshot` 校验后外发。
4. **明信片保存与分享**：`lib/widgets/postcard_export_sheet.dart:271, 549, 596, 621`
   - 流程：`_isShareBlockedByMissingAuth()` 校验活跃公开图库/非回收站/非暗室/非撤回，并在保存与 `sharePostcard` 期间通过原生 worker 回调二次校验；成品不自动附带原备注。

---

## 3. A4（O-08）7 页面生命周期资源审计基线

基于 `aef80b2` 静态扫描 `Timer` / `StreamSubscription` / `AnimationController` / `addListener` 命中密度，列为 M2（A4）重点 5 轮进出核查目标：

| 目标页面 | 核心文件 | 需核查资源点（计数为静态初筛） |
|---|---|---|
| 首页壳层 | `lib/pages/home_shell_page.dart`、`lib/pages/home/home_floating_dock.dart`、`lib/pages/home/home_moments_tab.dart` | 14 + 8 + 4 处监听/定时器/动画控制器；核查隐藏 Tab 切走后是否仍有非必要重建 |
| 时间流 | `lib/pages/home/home_timeline_view.dart` | 6 处监听/控制器；核查跨屏旋转、滚动定位与拖选控制器释放 |
| 相册页 | `lib/pages/album_page.dart`、`lib/pages/album/desk_album_layout.dart` | 7 + 2 处；核查 `_AlbumLazyThumbProviderMap` 与多选/批量编辑返回释放 |
| 看图器 | `lib/pages/photo_viewer_page.dart`、`photo_viewer_part_01/02/05.dart` | 19 + 14 处；在 V12.3 5 轮释放基础上联合验证实况纹理与单图状态订阅 |
| 拼图页 | `lib/pages/editorial_collage_studio_page.dart` | 3 处；核查画布导出与离场图片解码引用释放 |
| 日历/足迹页 | `lib/pages/footprint_and_annual_page.dart`、`lib/pages/love_milestones_page.dart` | 6 + 8 处；核查月份切换与滚动监听释放 |
| 相框页 | `lib/pages/tablet_clock_album_page.dart`、`lib/pages/clock_album/clock_backdrop_stage.dart`、`system_second_clock_controller.dart` | 7 + 2 处（含秒级时钟与 5 种表盘动画）；核查退出后时钟与撤权切换立即释放 |
