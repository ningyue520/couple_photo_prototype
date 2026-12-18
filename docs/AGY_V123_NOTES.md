# 与你同框 V12.3｜反重力 UI 线联调契约与交接备注（AGY_V123_NOTES）

本文件按任务书约定记录 UI 线依赖 Codex 底层对接的信号缺口、调用位置、安全降级策略、最小测试样例以及建议沉淀到 `MEMORY.md` 的候选经验。

---

## 1. 第四阶段（O-42 / O-43 / 同步结果回执）待 Codex 对接信号

### 缺口 1：对端确认送达回执（Peer Ack）与实况主图 + 动态组件联合确认
- **当前调用位置**：
  - `lib/widgets/sync_transfer_queue_sheet.dart`：`showSyncTransferQueueSheet(..., peerConfirmedItemKeys: ...)`、`SyncTransferQueuePresentation.summarizeReceipts(...)`、`SyncTransferQueuePresentation.itemStatusLabel(...)`。
  - `lib/pages/couple_sync_center_page.dart`：`_buildSimpleConnectionAndProgressCard()` 中的 `sync_center_queue_summary_strip`。
- **底层现状**：
  - `SyncTransferQueueItem`（`lib/services/sync/sync_transfer_queue_models.dart`）当前仅包含 `SyncTransferItemStatus`（`queued / transferring / completed / failed`），其中 `completed` 仅表示本机传输完成，尚无对端落盘确认字段（如 `peerAcknowledged: bool` / `peerAckAtMs: int?`）。
- **所需语义**：
  1. 对端实际接收、解密落盘并校验完整后回传确认的 `itemKey` 集合或条目级布尔字段 `peerAcknowledged`；
  2. 对端为旧版本不支持确认协议时，必须显式保持未确认态（`false`），绝不由本地写 socket 完成冒充；
  3. 实况照片的主图（`SyncBlobTier.original` / `thumbnail`）与动态视频组件（`SyncBlobTier.motion`）须分别确认，二者均确认时 UI 才计为 1 张“已送达”。
- **缺失时的安全降级（已实现）**：
  - 队列面板上传完成项统一显示 `本机发送完成 · 等待确认`，汇总标题严格使用 `个文件`（如 `本机发送完成 2/2 个文件`），绝不伪造 `已送达` 或把文件数推算为照片数；
  - 实况动态组件失败而主图完成时，汇总提示 `含实况动态组件未完成` 且不计为已送达；
  - 一旦 Codex 侧提供对端确认集合并透传给 `peerConfirmedItemKeys`（或扩展 `SyncTransferQueueItem`），UI 即可无缝激活精确的“已送达 X 张”文案。
- **最小测试样例**：
  - 详见 `test/v123_agy_phase4_sync_test.dart` 中的 `summarizeReceipts` 与 `showSyncTransferQueueSheet` 用例（覆盖旧端无确认、有对端确认、实况仅主图确认但动态组件失败、以及双组件均确认 4 种分支）。

### 缺口 2：真实局域网中断原因与后台/前台恢复信号
- **当前调用位置**：
  - `lib/widgets/sync_transfer_queue_sheet.dart` 与 `lib/pages/couple_sync_center_page.dart` 共同订阅 `store.transferQueueListenable` 与 `store.connectionStateListenable`。
- **安全降级（已实现）**：
  - 当 `!snapshot.autoConnectedViaLan && !conn.liveConnected` 且存在活跃/失败任务时，UI 展示 `网络已中断 · 等待同一局域网恢复，已有进度已保留，恢复连线并保持应用在前台即可继续`，不承诺锁屏常驻；
  - 断网 → 恢复连接并有活跃传输时，`SyncReconnectToastGate` 保证每次状态切换仅轻提示 1 次，屏蔽连续进度回调导致的重复弹窗。

---

## 2. 第五阶段（F-09 往年今日明信片与一句话寄语）待 Codex 对接信号

### 缺口 3：共享照片外发明信片实时授权校验与 F-02 元数据清理
- **当前调用位置**：
  - `lib/widgets/postcard_export_sheet.dart`：`_PostcardExportSheetBodyState._isShareBlockedByMissingAuth()`、`_handleSaveToGallery()`、`_handleShare()`。
- **底层现状与边界**：
  - UI 完整保留既有保存与分享回调（`MediaImportService.instance.savePostcardToGalleryDetailed` 与 `MediaImportService.instance.sharePostcard`），未实现第二条导出路径；F-02 外发副本及 EXIF/元数据清理归 Codex 侧处理。
  - 当设备处于配对态但 `coupleSpaceStore.isOutboundSyncBlocked == true`（授权未确认或已吊销），针对共享远端照片（`sync://blob/...`）UI 已暂停「分享给 TA」外发路径并给出提示；如 Codex 后续为本地已落盘共享副本提供细粒度照片级实时授权查询接口（例如 `coupleSpaceStore.canExportPhotoExternally(photoId)`），可直接替换 `_isShareBlockedByMissingAuth()` 的判断条件。
- **安全降级（已实现）**：
  - 编辑期间监听 `libraryStore` 与 `coupleSpaceStore`，照片被设为仅我隐藏、移入暗室、移入回收站、删除或伴侣撤回时，立即清除旧预览（替换为 `postcard_photo_invalidated_notice` 占位，避免旧图闪现）并禁用保存与分享按钮。
- **最小测试样例**：
  - 详见 `test/v123_agy_phase5_postcard_test.dart`（覆盖编辑期间移入回收站、伴侣撤回/删除、设为仅我隐藏、以及暗室路径拦截）。

---

## 3. 建议沉淀到 MEMORY.md 的候选条目（供 Codex 合并时择优合入）

- `TimelineFastScrubber` 的拖拽轨 `Positioned` 必须持有稳定 `Key` 且位于条件渲染的年月气泡之前，防止拖动首帧插入气泡时导致 `GestureDetector` 重建断触；未知日期分组在 `TimelineSectionOffsetIndex` 中保留独立锚点而非过滤删除，避免偏移漂移和伪造年月。
- `PhotoViewerPage` 的两处双击入口（外层 `GestureDetector` 与内层 `ExtendedImage.onDoubleTap`）统一透传全局坐标，不再做二次局部/全局换算；靠边点击仅做图片全局矩形夹紧，切页/双指/长按立即取消双击弹簧动画并递增代次，防止串页缩放。
- 实况图 `firstFrame` 事件在 `_onMotionPlayerEvent` 中除校验 `textureId` 外，还须校验当前照片 ID 与实时可播条件；切换前或迟到 `prepare`/`play` 返回时先 `pause` 再 `disposeTexture`，杜绝串音与闪黑。
