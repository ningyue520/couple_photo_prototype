# 《与你同框》V6 后端优化迭代方案说明书

> **基准版本**：`v1.0.1+2`（分支 `feat/v5-backend-reliability`，提交 `e275e45` 纯净正式版）  
> **审计范围**：Dart 端 `lib/services/*`、`lib/utils/*`、`lib/models/*` 与 Android 原生端 `MainActivity.kt`、`MediaImportController.kt`、`PostcardExportController.kt`。

---

## 1. 当前后端基线评估

经过 V3 → V5.1 多轮可靠性加固，当前后端已经具备较完善的离线存储与原生协同骨架：
- **原子持久化**：`MainActivity`（`couple_photo_prototype/storage`）采用单线程串行写入 + `fd.sync()` + `Os.rename` 原子替换；Dart 端在 `AppLifecycleListener.onHide` 时自动 flush 待写入快照，且读取失败时拒绝自动覆盖。
- **可恢复媒体导入**：`MediaImportController` 支持基于 UUID 日志（`media_imports/*.json`）的分片断点记录、进程被杀后的 `.photo` / `.capture.part.jpg` 恢复与显式 `acknowledgeImport` 确认。
- **安全批量删除**：`AlbumLibraryStore.deletePhotoBatch` 先写入含 `pendingFileDeletions` 的快照，再结合共享路径引用检查执行物理删除，失败可在重启后重试。
- **并发与解码治理**：`PostcardExportController` 使用独立后台线程导出；`PhotoImageProviders` 对竖图限高至 `width * 2`；`PhotoPaletteExtractor` 具备同路径请求去重与 LRU 缓存。

**V6 的优化目标**：围绕**「纯净版上线后真实用户大规模导入本地照片（100–2,000 张）」**暴露出的体验痛点、数据孤儿累积、内存峰值与原生 API 现代化进行系统升级。

---

## 2. P0 · 高优先级（直接影响真实用户数据准确度与可靠性）

### P0-1：导入照片读取真实 EXIF 拍摄时间与相机参数

- **现状与问题**：
  - 在 `MediaImportController.kt` 的 `recordForFile()`（`L190-208`）中，照片时间完全依赖拷贝后私有副本的 `file.lastModified()`，而刚刚复制进 `user_photos/` 的文件修改时间就是**导入当前时刻**。
  - 结果：用户一次导入过去一年拍的 20 张旅行照片，在「全部时光」时间流里会全部挤在今天同一个分钟下，`dateLabel` / `timeLabel` 全部失真，按时间分组与排序失效。
  - 同时，Dart 端 `AlbumLibraryStore.addPhotosToAlbum()`（`L742`）只能写入 `'${r.width}×${r.height} · Digital'`，丢失了相机焦段/机型信息。
- **优化方案**：
  1. 在 `MediaImportController.recordForFile()` 与 `importFile()` 中建立三级拍摄时间解析优先级：
     1. 优先读取 `ExifInterface.TAG_DATETIME_ORIGINAL`（结合 `TAG_OFFSET_TIME_ORIGINAL` 时区偏移，兼容 `yyyy:MM:dd HH:mm:ss`）；
     2. 其次在 `importFile` 读取 `uri` 时，通过 `ContentResolver.query(..., MediaStore.Images.Media.DATE_TAKEN)` 读取系统媒体库拍摄时间戳；
     3. 最后兜底回落 `file.lastModified()` / `System.currentTimeMillis()`。
  2. 额外提取轻量级 EXIF 元数据返回给 Dart（仅当存在时填充）：`exifTag`（如 `f/1.8 · 26mm` 或机型摘要）、`hasGps`（或可选城市逆编码开关/留空），保持 `ImportedPhotoRecord.fromMap` 向后兼容。
- **验收标准**：导入不同年份旧照片后，`dateLabel` 与 `timeLabel` 与相册原始拍摄时间一致，「全部时光」按真实拍摄日期自动分组排序。

### P0-2：删除照片/相册时联动清理 `MemoryInteractionStore` 孤儿互动数据

- **现状与问题**：
  - `AlbumLibraryStore.deleteAlbum()`（`L697-714`）与 `deletePhotoBatch()`（`L876-917`）只清理了相册引用与 `user_photos` 物理文件。
  - `MemoryInteractionStore`（`lib/services/memory_interaction_store.dart`）保存的 `_hearts`、`totalExtraHeartsNotifier` 与 `_userWhispers` 永远不会被移除，长期使用后 `memories_state.json` 会残留大量已删照片的心动计数与悄悄话。
  - 更隐蔽的问题：在 `AlbumLibraryStore.allPhotoEntries()` 或统计卡片中若引用总心动数，残留记录会导致计数漂移。
- **优化方案**：
  1. 在 `MemoryInteractionStore` 新增 `purgeMissingPhotoIds(Set<String> activePhotoIds)`（或在批量删除持久确认成功后触发 `removePhotoInteractions(Iterable<String> photoIds)`）。
  2. 仅当照片不再被任何相册引用（共享路径/同 ID 校验）且相册快照持久化成功后，才批量清理对应 `photoId` 的 `_hearts`、`_userWhispers` 与 `_heartNotifiers`，并重算 `totalExtraHeartsNotifier`。
  3. 应用冷启动双 Store 加载完成后（`main.dart`），可执行一次低频的只读对账，清理历史遗留的孤儿互动 key（注意确保不会误删尚未完成恢复的 `pendingImports`）。
- **验收标准**：删除照片或整本相册并重启后，`memories_state.json` 中不再残留已删 `photoId` 的点赞与悄悄话。

### P0-3：状态存储 `.bak` 双备份、异常全捕获与相册 ID 防碰撞

- **现状与问题**：
  1. **读盘异常类型遗漏**：`MainActivity.kt`（`L173-183`）中 `"read"` 仅捕获了 `IOException`，若发生 `SecurityException`、字符解码异常或其它运行时异常，未回传 `READ_FAILED` 可能导致异常未按预期拦截。
  2. **缺少 `.bak` 容灾回滚**：`MainActivity.kt`（`L190-206`）写盘使用 `tmp -> rename` 单文件覆盖；若因极端断电/文件系统损坏导致主文件不可读或 JSON 截断，虽然 Dart 端拒绝了自动覆盖写，但用户会被卡在“暂时无法读取影集”无法自愈。
  3. **相册 ID 同毫秒碰撞**：`AlbumLibraryStore.createAlbum()`（`L638`）使用 `'album_$nowMs'` 生成 ID；测试脚本、快速连点或批量恢复时若同一毫秒创建两本相册，会出现重复 `albumId`，导致 `albumById` / 移动 / 删除异常。
  4. **缺乏 Schema 版本号**：`library_state.json` 与 `memories_state.json` 目前没有 `schemaVersion` 字段，后续结构迁移只能靠启发式字段猜测。
- **优化方案**：
  1. 在 `MainActivity.kt` 的 `"write"` 阶段，`Os.rename` 覆盖前先将已有的健康主文件备份为 `$fileName.bak`（或双槽位校验写入）；`"read"` 阶段捕获所有 `Exception` 并优先尝试读取主文件，若需容灾由存储层提供明确的降级恢复能力。
  2. `AlbumLibraryStore.createAlbum()` 引入自增序列或随机后缀（例如 `'album_${nowMs}_${_idSeq++}'`）确保同毫秒创建绝对唯一。
  3. 为两个 JSON 快照补齐 `schemaVersion` 字段（默认兼容无该字段的 V3–V5 旧档案）。
- **验收标准**：连续同毫秒调用 `createAlbum()` 10 次生成 10 个不同 ID；模拟主 JSON 损坏可验证备份读取或安全提示不丢数据。

### P0-4：清理被强杀遗留的 `awaiting` 日志与孤儿私有照片文件

- **现状与问题**：
  - `MediaImportController.pending()`（`L244-278`）只处理了 `state == "working"` 和 `"ready"` 的导入日志。
  - 如果用户在系统相机/相册界面停留时，App 进程被系统内存回收，并且用户随后直接切走不再返回结果，那么 `state == "awaiting"` 的日志（`L66`）以及预创建的 `$id.capture.part.jpg`（`L65`）会永远留在 `media_imports/` 与 `user_photos/` 中。
  - 同样，若某次文件删除或异常中断留下了未登记在 `library_state.json` 也未登记在任何有效导入日志里的 `.part` / `.tmp` 临时文件，目前没有过期清理机制。
- **优化方案**：
  1. 为导入日志增加 `createdAtMs` 字段；在 `pending()` 扫描时，对超过保守宽限期（如 24 小时）且非当前 `activeId` 的 `awaiting` 日志及其关联 `.part` / `.capture.part.jpg` 临时文件执行安全清理。
  2. 为 `AlbumLibraryStore` 增加受限的对账清理方法：仅清理 `media_imports/*.tmp`、`user_photos/*.part`、`user_photos/*.part.jpg` 等明显临时后缀文件（不随意扫描删除已提交的 `.photo` 文件，遵循 V5 安全原则）。
- **验收标准**：模拟遗留 48 小时前的 `awaiting` 日志与 `.part.jpg` 临时文件，调用 `listPendingImports()` 后临时残片被清理且不影响正常待恢复导入。

---

## 3. P1 · 中优先级（面向百图/千图图库的内存、帧率与原生现代性）

### P1-1：原生导入体积保护与低内存降采样取色

- **现状与问题**：
  1. **原图无上限拷贝**：`MediaImportController.importFile()`（`L169`）将系统 URI 字节流原封不动写入私有目录。现代手机单张 50MP/200MP 照片或 RAW/HEIC 可能高达 15–40 MB，导入 50 张即占用 1 GB+ 私有空间，且显著拉长全屏解码耗时。
  2. **取色全量读入 Dart 堆**：`PhotoPaletteExtractor._extract()`（`L85`）直接调用 `await file.readAsBytes()` 将整张原图完整读入 Dart `Uint8List` 堆内存再交由 `ImmutableBuffer` 解码缩放。在千图库后台批量 `_hydratePalettes()` 时，每张 12MB 的原图都会触发频繁 GC 抖动，甚至在低内存 Android 机型上 OOM。
- **优化方案**：
  1. **原生可控规格化（可选原图/高清长边上限）**：在 `MediaImportController` 导入大图时，若像素尺寸超限（例如长边 `> 4096px` 或单文件超阈值），在原生 `worker` 线程按 EXIF 方向旋转归正后，以高质量 JPEG（如 Q92、长边上限 `3840px`）重编码写入私有副本，兼顾画质放大与体积可控。
  2. **原生缩略采样取色**：在 Android 原生 `MediaImportController`（导入时顺便计算或提供 `extractPaletteSample` 通道）用 `BitmapFactory.Options.inSampleSize` 直接解码出 `<= 64×64` 的微缩位图返回 RGBA 或在 Dart 端避免 `file.readAsBytes()`（或导入记录直接附带初始 `primaryAuraHex` / `secondaryAuraHex` / `highlightAuraHex` / `isLightTone`），彻底消除全量原图字节进 Dart 堆的峰值开销。
- **验收标准**：导入 20 张 4000×6000 以上高像素照片，Dart 堆内存峰值无剧烈锯齿，且后台取色不触发 UI 掉帧。

### P1-2：`_hydratePalettes()` 单飞队列、查询索引与序列化开销治理

- **现状与问题**：
  1. **并发重复触发**：`AlbumLibraryStore` 在 `load()`（`L325`）、`createAlbum()`（`L663`）和 `addPhotoItemsToAlbum()`（`L773`）都会 `unawaited(_hydratePalettes())`。连续批量导入或快速建册时，多个 `_hydratePalettes()` 协程会同时扫描 `_albums` 并并发通知。
  2. **线性检索**：`albumById()`（`L378`）与 `containsPhotoPath()`（`L385`）均为全表线性扫描；当相册达几十本、照片达 1,000+ 张时，导入去重 `containsPhotoPath` 在循环内调用会退化为 $O(N \cdot M)$。
  3. **主线程 `jsonEncode`**：`_writeSnapshot()`（`L995`）在主 Isolate 同步执行全库 `jsonEncode`，当照片数突破 1,000 张、悄悄话较长时，每次 350ms 防抖保存可能在滚动期间造成单帧掉帧。
- **优化方案**：
  1. 为 `_hydratePalettes()` 增加单飞重入标记（`_hydratingPalettes` + `_pendingHydration`），保证同一时间仅有一个取色队列顺序执行，并在新批次到来时续扫。
  2. 在 `_invalidateQueryCaches()` 旁维护 `Map<String, AlbumModel> _albumByIdCache` 与 `Set<String> _photoPathSetCache`（惰性构建），将 `albumById` 和 `containsPhotoPath` 降为 $O(1)$。
  3. 当 `_albums` 照片总数超过阈值（例如 `>= 150` 张）时，将 `jsonEncode(payload)` 移入 `Isolate.run` 执行后再通过 `MethodChannel` 下发原生写盘（同时保留版本号校验以防旧快照覆盖新修改）。
- **验收标准**：1,000 张照片夹具下连续导入与搜索、`jsonEncode` 持久化不阻塞 UI 线程（帧耗时 < 16ms）。

### P1-3：Android 音频焦点、`Vibrator` 现代 API 升级与 `SoundPool` 就绪态保护

- **现状与问题**：
  1. **已废弃音频焦点与震动 API**：`MainActivity.kt` 中 `requestAudioFocus`（`L335`）、`abandonAudioFocus`（`L387`）与 `getSystemService(Context.VIBRATOR_SERVICE)`（`L404`）均使用旧 API 并标注了 `@Suppress("DEPRECATION")`，在 Android 12–16 新设备上会有兼容告警或焦点行为不够精细。
  2. **`SoundPool` 异步加载未确认就绪**：`initSoundPool()`（`L302-310`）加载 `.ogg` 后未监听 `OnLoadCompleteListener`；虽然音效较小，但在极快冷启动后立即点击触发 `playSfx` 可能因尚未 decode 完成而静默丢失首次音效。
  3. **音频焦点丢失未回传 Flutter 剧场状态**：当来电或外部音乐 App 抢占音频焦点触发 `AUDIOFOCUS_LOSS` 时，原生端会暂停海浪氛围音，但剧场页面 `MemoryPlayerPage` 的 UI 静音/播放状态不会自动感知同步。
- **优化方案**：
  1. 在 `Build.VERSION.SDK_INT >= Build.VERSION_CODES.O` 分支使用 `AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN)`；在 `SDK_INT >= Build.VERSION_CODES.S` 分支使用 `VibratorManager.defaultVibrator`。
  2. 为 `SoundPool` 添加 `setOnLoadCompleteListener` 维护 `loadedSampleIds` 集合，确保仅播放已就绪音效。
  3. 可选增加音频事件回调或静音状态同步，使来电抢占焦点时与前端播放状态一致。
- **验收标准**：`compileSdk 36` 下零新增废弃 API 告警，真机来电打断后剧场氛围音行为符合系统规范。

---

## 4. P2 · 远期演进（离线私密相册核心生态与工程清理）

### P2-1：100% 离线整库备份与换机恢复（流式 `.zip` 归档）

- **业务需求**：作为 100% 离线、不依赖云服务器的私密情侣画廊，用户换手机或重装系统时存在强烈的全量迁移诉求。
- **方案要点**：
  - 原生新增后台导出任务（独立于存储线程），流式打包 `library_state.json`、`memories_state.json` 与 `user_photos/*.photo`（不整体读入内存）并通过 SAF `ACTION_CREATE_DOCUMENT` 导出为 `.withyou` / `.zip` 归档包。
  - 导入恢复时先解压到临时沙盒，校验 JSON Schema、文件路径映射及每张图可读性后，再原子切换生效，失败自动回滚。

### P2-2：错误码细化与结构化诊断日志

- **现状与问题**：当前 `MainActivity.kt`（`L200`）、`MediaImportController.kt`（`L183`）、`PostcardExportController.kt`（`L114, L137`）在部分分支 `catch (_: Exception)` 后统一返回泛化的 `false` 或 `"save_failed"`，不区分磁盘空间不足（`ENOSPC`）、权限拒绝、文件损坏与 IO 冲突，前端无法给出针对性中文提示。
- **方案要点**：
  - 对存储写入、媒体导入与明信片导出细化稳定错误码（如 `disk_full`、`decode_failed`、`permission_denied`、`io_error`），同时严格不向 UI 泄露私有目录绝对路径。
  - 提供轻量级循环缓冲诊断日志（仅内存中保留最近 N 条脱敏事件），方便真机 QA 定位问题。

### P2-3：剧场自定义本地配乐 & 历史遗留代码整理

- **自定义剧场 BGM**：支持用户为单本影集导入本地 `.mp3` / `.m4a` / `.ogg` 音频（同样拷贝至私有 `user_audio/` 并校验时长/大小），在 `MainActivity.prepareAmbient()` 中支持传入自定义路径（默认仍回落内置 `seaside_ambient.ogg`）。
- **清理生产不再使用的仓库类边界**：当前纯净版已不再加载 `assets/data/album_seaside.json`，[album_repository.dart](file:///d:/Codexapp/couple_photo_prototype/lib/services/album_repository.dart) 仅服务于测试夹具；可在合适版本中将其移至测试支持层或改为通用本地 Manifest 导入解析器。

---

## 5. 推荐落地排期与验收矩阵

| 迭代阶段 | 包含项 | 核心收益 | 必须覆盖的自动化与真机测试 |
| --- | --- | --- | --- |
| **V6.0（可靠性与真实时间）** | `P0-1`、`P0-2`、`P0-3`、`P0-4` | 修复导入老照片时间全部挤在当天、杜绝孤儿互动累积、补齐损坏自愈与残留临时文件回收 | 模拟跨年份 EXIF 照片导入测试；删相册联动清理测试；`awaiting` 过期回收测试；同毫秒建册 ID 唯一性测试 |
| **V6.1（千图性能与内存）** | `P1-1`、`P1-2`、`P1-3` | 解决高像素原图导入爆内存、取色全量读入 Dart 堆与千图序列化卡顿，升级 Android 现代音频/震动 API | 1,000 张模拟图库搜索与增量保存耗时压测；Android 8–16 真机/模拟器焦点抢占与高像素照片导入实测 |
| **V6.2（换机备份与扩展）** | `P2-1`、`P2-2`、`P2-3` | 补全 100% 离线换机迁移闭环、精准错误提示与专属回忆配乐 | 整库导出→清空→恢复事务一致性测试；损坏归档包拦截回滚测试 |
