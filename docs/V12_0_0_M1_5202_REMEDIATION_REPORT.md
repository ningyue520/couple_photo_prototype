# 《与你同框》V12.0.0 M1（Build 5202）复审整改完成与验收交接报告

**日期**：2026-12-10  
**工作树与分支**：`D:/Codexapp/.wt/feat-v12.0` · 分支 `feat/v12.0` · 基线 `HEAD = 3cadad9`（含本轮 M1 全部未提交改动；旧 V11.8-5188 工作树 `C:/Users/momo/.codex/worktrees/withyou-v118-couple-followup/couple_photo_prototype` 与主仓 `D:/Codexapp/couple_photo_prototype` 零触碰）  
**整改依据**：`C:/Users/momo/Desktop/WithYou-V12.0.0-M1-5201-Remediation.md`（Build 5201 复审清单全部 5 项缺陷与专项复核项）

---

## 一、交付物指纹与 APK 身份核验

| 字段 | 实测值 |
|---|---|
| 安装包路径 | `C:/Users/momo/Desktop/12.0/WithYou-V12.0.0-M1-5202-arm64-test.apk`（`Desktop/12.0/` 目录仅含此唯一 APK，零文档与杂项） |
| 包名 (`applicationId`) | `com.withyou.couple_photo_prototype` |
| 版本号 (`versionName` / `versionCode`) | `12.0.0` / `5202`（`pubspec.yaml = 12.0.0+3202`，`--split-per-abi` ARM64 偏移 `+2000` → 精确 `5202`，支持从 5188 / 5201 原地覆盖升级） |
| 架构 (`native-code`) | 单 `arm64-v8a`（`ZIP_ENTRIES = 436`，`HAS_DEX = True`） |
| 文件大小 | `28,943,069` 字节（`27.60 MB`） |
| SHA-256 | `61ca3cd9e668241cf3a9c71ca34a39e9e327ee84a7e7576d19661faaf6e7a5ae` |
| 签名校验 (`apksigner verify`) | APK Signature Scheme v2 验证通过（QA Debug 证书 SHA-256：`e14220148dfa1909a24075d5fd55865c742d001785484588062b83d0ce11355a`，与 5188 / 5201 QA 包同签名） |
| 目标 / 编译 SDK | `minSdk = 24` / `targetSdk = 36` / `compileSdk = 36` |
| 构建命令 | `WITHYOU_ALLOW_DEBUG_SIGNED_RELEASE=true flutter build apk --release --split-per-abi --target-platform android-arm64 --build-name=12.0.0 --build-number=3202` |

---

## 二、Build 5201 复审清单逐项整改明细（全部 TDD 红→绿闭环）

### 1. R-01（B-12 · 发布阻塞）离线备份遗漏未合并 WAL 增量互动记录

- **根因定位**：
  1. `MemoryInteractionStore.flush(forceFullCheckpoint: true)` 过去在 `_version == _persistedVersion` 时提前返回，导致“已落盘到 `memories_state.delta.ndjson`、尚未达合并阈值”的点心/收藏互动无法被强制刷入主快照 `memories_state.json`；
  2. 备份导出入口 `GallerySettingsSheet` 仅调用普通 `flush()`，且忽略写盘失败风险；
  3. 原生 `BackupArchiveEngine.kt` 仅打包主快照 `memories_state.json`，未兜底合并可能残留的 `memories_state.delta.ndjson`。
- **双层闭环修复**：
  - **Dart 层**：
    - `lib/services/memory_interaction_store.dart:1665-1765`：修正 `flush({bool forceFullCheckpoint = false})` 与 `_persistQueueLoop` 判断逻辑，同时覆盖“内存未写队列”与“已持久化但未合并的 WAL（`_uncompactedDeltaCount > 0` / `_requiresFullCheckpoint`）”，绝不再因 `_version == _persistedVersion` 提前短路；新增 `flushForBackupOrThrow()`（`1698`/`1714` 行）在强制主快照写入失败时 fail-closed 抛错并保留 WAL 数据可重试，仅在主快照原子提交确认成功后才清理对应增量。
    - `lib/widgets/gallery_settings_sheet.dart:360`：离线备份导出前改调 `await widget.interactionStore.flushForBackupOrThrow()`，失败时终止归档并向用户明确提示“保存当前相册快照失败，请稍后重试”，绝不给出虚假成功提示。
  - **Android 原生双保险层**：
    - `android/app/src/main/kotlin/com/withyou/couple_photo_prototype/BackupArchiveEngine.kt:52, 1223`：新增 `mergeMemoriesDeltaFileIntoBytes(baseBytes, deltaFile)`，归档打包 `memories_state.json` 时若磁盘上仍存在未清空的 `memories_state.delta.ndjson`（含多条 `heart`/`fav`/`flip` 增量），直接在归档字节流中按序重放合并并输出兼容既有格式的主快照，保持 100% 旧备份读取兼容。
- **回归证据**：
  - Dart 专项：`test/v12_m1_bug_remediation_test.dart` → `R-01 backup checkpoint compacts both in-memory and already-WAL-persisted deltas even when _version == _persistedVersion, fails closed on write error, and recovers identically`（PASS）
  - 原生 Gradle JUnit：`M1NativeGateTest.backupArchiveEngineMergesUncompactedMemoryDeltaWalIntoArchivedMemoriesJson`（PASS）
  - 原生备份归档矩阵：`test/native_backup_archive_test.ps1` 14/14 PASS

---

### 2. R-02（B-08 · 高优）同步快照 `filteredCheckpointV1` 未对未来时间戳应用漂移钳制与双机校时收敛

- **根因定位**：
  1. `CoupleSpaceStore._handleInboundEnvelope` 在接收 `checkpointCompacted`（`filteredCheckpointV1`）时未对外层 `op` 及快照内部各嵌套字段时钟做未来漂移钳制；
  2. 原先 `HlcClock.clampRemoteTimestamp` 将超前未来时间戳钳制到随本地墙钟前进的 `safeWall + maxFutureDriftMs`，在快照重投/离线补拉时会导致同一条旧未来记录随墙钟变大而反压正常端的实时编辑（破坏 CRDT 幂等性与单调性）；
  3. 当原本系统时钟超前（如 +30 天）的设备恢复正常时间后，其本地已写入合并引擎的未来字段时钟未被回落重锚，重连后双机无法自动收敛。
- **系统性修复**：
  - `lib/services/sync/couple_sync_protocol.dart:224-330, 619-650`：
    - 漂移容忍阈值（默认 `+60s`）内的正常时间戳原样放行，完整保持正常双机 LWW 冲突序；
    - 超出未来漂移上限的异常远端时间戳降级到**确定性常值隔离基线** `HlcClock.quarantinedFuturePhysicalMs = 1`（保留 `logicalCounter` 与 `deviceId`）：既保证空字段零丢数据、多次重投/离线拉取/快照重放 100% 幂等，又确保正常端任何实时编辑（`~1.76e12 > 1`）立即胜出且永不被延迟重投回滚；
    - 新增 `HlcClock.rebaseIfLocalClockRolledBack()`，并扩展 `SyncOp.withClampedHlc` 同步钳制 `diaryHighlightSet` 的 `payload['baseHlc']`。
  - `lib/services/sync/couple_sync_merge_engine.dart:566-665, 1923-2075, 2739, 2849, 2902, 2972, 3303`：
    - `mergeFilteredSnapshot` 新增 `clampIncomingHlc` 钩子，全量覆盖所有嵌套字段时钟解析（`albumClocks`、`albumRevealClocks`、`photoOriginClocks`、`photoFieldClocks`、`heartClocks`、`hideClocks`、`trashClocks`、`diaryHighlightClocks`、`diaryHighlightMemberSlots`、`pendingDiaryHighlights`、`pinNoteClocks`、`coTriageVoteClocks`、`bucketNoteClocks`、`memberDeviceClocks`、`revokedDeviceClocks`、`spaceMetaClock`、`spaceMetaFieldClocks`、`watermarkHlc` 及旧快照 `seedHlc`）；
    - 新增 `rebasePoisonedFutureClocks({required int maxAllowedPhysicalMs})`：对本地被未来系统时钟污染的字段时钟统一回落重锚至 `physicalMs = 1` 并清空 `_appliedOpIds`，确保校时重连后重新评估先前被错误 `staleIgnored` 的伴侣编辑。
  - `lib/services/sync/couple_space_store.dart:806-830, 2823, 7344, 8652, 10238, 11928, 12006-12022`：
    - 在 `filteredCheckpointV1` 入口接入 `op.withClampedHlc(_hlcClock)` 与 `clampIncomingHlc: _hlcClock.clampRemoteTimestamp`；
    - 在冷启恢复（`_hydrateFromPersistedJson` / `restoreFromCheckpoint`）、重连（`_connectTransportInternal`）、主动同步（`syncNow`）与入站处理（`_handleInboundEnvelope`）统一执行 `_rebaseLocalPoisonedClocksIfNeeded()`，若发生字段时钟重锚则重置拉取游标并记录脱敏诊断日志。
- **回归证据**：
  - Dart 专项：`test/v12_m1_bug_remediation_test.dart` → `R-02 clamps future HLCs inside filteredCheckpointV1 snapshots and converges both peers after fast-clock peer restores real time and reconnects`（覆盖 +30d 快照投递 + 重复投递幂等 + 正常端实时覆盖 + 校时重连双机收敛 + 冷启重锚 + `+10s` 漂移范围内正常 LWW 排序，PASS）
  - 既有同步核心回归：`test/v11_couple_sync_core_test.dart` 27/27 PASS

---

### 3. R-03（B-03 · 高优）流式媒体 `encryptedFilePath` 分支补齐统一沙箱、大小与魔数强校验及原子发布

- **根因定位**：
  - `CoupleSyncChannelController.handleDecryptAndWriteSyncBlob` 的 `encryptedFilePath` 分支直接打开未做目录边界校验的 `File(rawEncFilePath)`，且 `CoupleCryptoEngine.decryptStreamedOrSingleFileToFile` 缺少与字节分支一致的明文大小上限（`32 MiB`）与 `thumb`/`voice` 文件头魔数校验，旧密钥降级与原子发布行为也不完全对称。
- **统一加固修复**：
  - `android/app/src/main/kotlin/com/withyou/couple_photo_prototype/CoupleSyncChannelController.kt:68-70, 525-607, 4016-4065, 4119`：
    - 明确定义授权同步暂存目录 `CoupleSyncChannelSpec.SYNC_ENCRYPTED_STAGING_DIR_NAME = "sync_staging"`（限定于 `appContext.cacheDir/sync_staging`）及密文上限 `MAX_ENCRYPTED_SYNC_BLOB_FILE_BYTES`（34 MiB）；
    - 新增 `resolveAuthorizedSyncStagingSourceFile(allowedStagingRoot, rawPath)`：使用 `canonicalFile` 校验严格目录归属（防御 `..` 路径穿越与符号链接逃逸），拒绝 NUL/控制字符、暗室/禁用片段及超限/不可读文件；
    - 将 `isValidSyncVoiceAudioMagic` 提升至 `CoupleSyncChannelSpec` 并抽出统一入口 `validateSyncBlobMagicHeader(normalizedTier, headerBytes)`，使字节分支与流式文件分支共享 100% 同一套 `thumb`（JPEG/PNG/WebP/GIF/HEIF）与 `voice`（M4A/MP4 `ftyp`/Ogg/WAV/MP3/ADTS）魔数规则；
    - 流式分支对齐 `GeneralSecurityException` 旧密钥回退认证策略（魔数/SHA-256/超限失败不误触发旧密钥重试）。
  - `android/app/src/main/kotlin/com/withyou/couple_photo_prototype/CoupleCryptoEngine.kt:761-958`：
    - `decryptStreamedOrSingleFileToFile` 增加 `maxPlaintextBytes`（流式逐块即时超限拦截 + 单信封读前/读后上限检查）与 `headerValidator` 回调；
    - 流式解密期间仅用常量 `64B` 栈缓冲采集明文首部并在 `finally` 清零，保持 10–32 MB 大原图 O(1) 内存占用；
    - 仅在 AEAD 认证、无截断/尾随脏字节、大小上限、SHA-256、文件头魔数**全部通过**且 `fd.sync()` 刷盘后才原子替换目标文件（覆盖重命名失败时先将旧文件移至 `.prev.tmp` 并在替换失败时自动还原），任何失败立即删除 `.dec.tmp.*` 临时文件且完好保留既有健康目标文件。
- **回归证据**：
  - 原生 Gradle JUnit：`M1NativeGateTest.streamedSyncBlobEnforcesStagingSandboxMagicSizeAndAtomicRollback`（覆盖越界路径/遍历/暗室名拒绝、合法 `thumb`/`voice`/多块 `original` 流式往返、伪造 HTML 冒充 `thumb`/`voice` 拒绝且保留原健康文件、超限拦截与零临时文件残留，PASS）
  - Dart 专项与原生同步测试：`test/v12_m1_bug_remediation_test.dart`（B-03 单跳用例 PASS）+ `native_v11_core_test.ps1` 64/64 PASS

---

### 4. R-04（B-13 · 中优）修复普通国产静态 JPEG 误命中厂商名被跳过省空间转码

- **根因定位**：
  1. `MotionPhotoParser.hasMotionPhotoHint` 直接复用了高召回的 `hasQuickMotionXmpOrOemHint`，其中 `QUICK_OEM_MARKERS` 包含大量普通静态照 EXIF 常见厂商/系统/相机名（`Honor`、`vivo`、`Oplus`、`ColorOS`、`HyperOS`、`MagicOS`、`OriginOS`、`Meizu`、`Flyme`、`MiCamera`、`OpCamera`、`HwCamera`），且尾部次级 `FF D8 FF`（普通 EXIF 内嵌缩略图）与 `Directory`（静态 UltraHDR GainMap）也会误触；
  2. `MOTION_PHOTO_FLAG_REGEX` 中 `(?:1|true|\d+)` 意外把 `GCamera:MotionPhoto="0"` / `LivePhoto="0"`（关闭实况拍摄的普通静态照）误匹配为实况。
- **精准修复**：
  - `android/app/src/main/kotlin/com/withyou/couple_photo_prototype/MotionPhotoParser.kt:97-143, 381-399, 587-637`：
    - 职责解耦：保留 `hasQuickMotionXmpOrOemHint` 仅供 `findEmbeddedVideoCandidates` 决定是否跳过 EOI 快捷路径去做深度 MP4 探测（确保既有 29 项 OEM 实况解析矩阵零回退）；
    - `hasMotionPhotoHint` / `shouldSkipSpaceSaverTranscode` 切换为严格结构化证据判定 `hasStructuredMotionPhotoEvidence`：
      - 修正 `MOTION_PHOTO_FLAG_REGEX`：布尔属性 `MotionPhoto|LivePhoto|IsLivePhoto` 仅接受 `1`/`true`（绝不匹配 `0`），`MotionPhotoPresentationTimestampUs` 仅接受正整数 `[1-9]\d*`；
      - `Container:Directory` 仅在包含 `MotionPhoto`/`MotionPhotoVideo`/`LivePhotoVideo` 或 `video/(mp4|hevc|x-m4v|quicktime)` 时判为实况（排除静态 UltraHDR GainMap）；
      - 新增 `STRICT_LIVE_OEM_MARKERS`（仅含实况专用标记如 `MotionPhoto_Data`、`MotionPhotoVideo`、`OplusLivePhoto`、`MiLivePhoto`、`HwLivePhoto`、`HonorLivePhoto`、`VivoLivePhoto` 及结构化尾标 `LIVE_(?:PHOTO|\d{4,})`），彻底剔除普通厂商名与 EXIF 缩略图误判。
- **回归证据**：
  - 原生 Gradle JUnit：`M1NativeGateTest.staticDomesticOemJpegsAreNotSkippedBySpaceSaverWhileRealLivePhotosAreProtected`（负样本：Honor/vivo/Xiaomi/OPPO/Huawei/Meizu 普通静态照 + 内嵌 EXIF 缩略图 + UltraHDR GainMap + `MotionPhoto="0"` 全部 `false`；正样本：XMP V2 `MotionPhoto="1"` / `OplusLivePhoto` / `MiLivePhoto` / `MotionPhoto_Data` / `LIVE_20261210` + 已有 Android 15 HEVC 实况原片与 EXIF 8 方向归一化全部 `true`，PASS）
  - 原生实况矩阵：`test/native_motion_parser_test.ps1` 29/29 PASS

---

### 5. R-05（B-02 · 专项复核）修正暗室移出 `_finalizeCommittedFromVaultTransfer` 密文清理顺序与多断点重放幂等

- **根因定位**：
  - `VaultStore._finalizeCommittedFromVaultTransfer` 先删暗室语音并尝试更新日志 `phase = 'completed'`，即使 `updateTransferJournal(phase: 'completed')` 写盘失败仍会继续调用 `_flushPendingVaultMediaDeletions` 删除原 `.wyvm` 密文；同时 `resumePendingTransfersIfUnlocked` 对残留 `fromVault` 日志及 Step 3 兜底冲刷缺少 `phase == 'completed'` 前置闸门。
- **原子顺序修复**：
  - `lib/services/vault_store.dart:1679-1759, 2064-2110`：
    - `_finalizeCommittedFromVaultTransfer` 改为严格先确认 `_tryMarkJournalPhasePersistently(opId: tx.opId, phase: 'completed')` 落盘成功；若失败立即返回 `inProgress` 且保留全部原 `.wyvm` 密文与暗室语音不动；
    - 仅在 `completed` 日志确认落盘后才删除暗室语音并执行 `_flushPendingVaultMediaDeletions`；
    - `resumePendingTransfersIfUnlocked` 残留 `fromVault` 分支与 Step 3 兜底冲刷同步加入 `entry.phase != 'completed'` 与 `hasAnyUnconfirmedFromVault` 守卫（与 `toVault` 事务对称）。
- **回归证据**：
  - Dart 专项：`test/v12_m1_bug_remediation_test.dart` → `R-05 restorePhotosFromVault does not delete .wyvm ciphertext before journal phase=completed is durable and replays idempotently across all restart points`（完整覆盖 4 个重启断点：journal `phase='completed'` 失败→重放仍失败不删密文→journal 恢复但 `.wyvm` 删除失败→`.wyvm` 删除成功但 `completeTransferJournal` 失败→最终全恢复收敛为公开库唯一 1 份照片 + 心动/悄悄话零重复 + 暗室 0 条目 + `.wyvm` 仅删 1 次 + 日志清空，PASS）
  - 安全红队与事务套件：`test/v70_redteam_security_privacy_test.dart` 26/26 PASS、`test/v70_backend_vault_triage_test.dart` 34/34 PASS、`test/native_v70_vault_and_tx_test.ps1` 454/454 PASS

---

## 三、全量自动化门禁复验实测结果（Build 5202）

| 门禁类别 | 命令 / 套件 | Build 5202 实测结果 |
|---|---|---|
| Flutter 静态分析 | `flutter analyze` | **No issues found! (0 warnings / 0 errors)** |
| Flutter M1 专项回归 | `flutter test test/v12_m1_bug_remediation_test.dart` | **15 / 15 PASS**（含 R-01、R-02、R-05 新增复审用例） |
| Flutter 全量回归 | `flutter test -j 2 -r compact` | **1018 / 1018 PASS（0 失败 / 0 跳过）**（较 5201 的 1015 新增 3 条复审回归用例） |
| Android Manifest 合并检查 | `./gradlew.bat :app:processReleaseMainManifest` | **BUILD SUCCESSFUL**（零越权权限、显式 `allowBackup="false"`） |
| B-01 正式签名拦截守卫 | `./gradlew.bat :app:verifyProductionReleaseSigning`（无 keystore） | **按预期拦截失败**（输出 `Production release signing config missing...`） |
| Android Gradle JUnit 原生套件 | `./gradlew.bat :app:testDebugUnitTest --rerun-tasks` | **13 / 13 PASS（0 失败 / 0 错误 / 0 跳过）**（较 5201 的 10 新增 R-01、R-03、R-04 原生单测） |
| 原生 PS1 · 实况解析矩阵 | `test/native_motion_parser_test.ps1` | **29 / 29 PASS** |
| 原生 PS1 · 双人同步 R1/2/3 | `test/native_v11_r1_couple_sync_test.ps1` | **54 / 54 PASS** |
| 原生 PS1 · V11 核心安全/加密 | `test/native_v11_core_test.ps1` | **64 / 64 PASS**（补齐 5201 未跑项） |
| 原生 PS1 · V11 局域网/WebDAV 传输 | `test/native_v11_transport_test.ps1` | **89 / 89 PASS**（补齐 5201 未跑项） |
| 原生 PS1 · 离线备份归档引擎 | `test/native_backup_archive_test.ps1` | **14 / 14 PASS** |
| 原生 PS1 · 暗室与事务引擎 | `test/native_v70_vault_and_tx_test.ps1` | **454 / 454 PASS** |

---

## 四、本轮变更文件清单（相对 Build 5201 的核心整改改动）

1. `lib/services/memory_interaction_store.dart`（R-01：强制检查点合并条件修复 + `flushForBackupOrThrow()`）
2. `lib/widgets/gallery_settings_sheet.dart`（R-01：备份导出前改用 `flushForBackupOrThrow()` 与失败明确提示）
3. `android/app/src/main/kotlin/com/withyou/couple_photo_prototype/BackupArchiveEngine.kt`（R-01：归档打包时兜底合并残留 WAL 增量）
4. `lib/services/sync/couple_sync_protocol.dart`（R-02：确定性隔离基线 `quarantinedFuturePhysicalMs = 1`、`rebaseIfLocalClockRolledBack()`、`baseHlc` 钳制）
5. `lib/services/sync/couple_sync_merge_engine.dart`（R-02：`mergeFilteredSnapshot` 全嵌套时钟钳制 + `rebasePoisonedFutureClocks`）
6. `lib/services/sync/couple_space_store.dart`（R-02：`filteredCheckpointV1` 入站钳制 + 冷启/重连/同步自动重锚与游标复位）
7. `android/app/src/main/kotlin/com/withyou/couple_photo_prototype/CoupleSyncChannelController.kt`（R-03：`sync_staging` 规范化目录沙箱 + 统一 `thumb`/`voice` 魔数校验 + 旧密钥回退对齐）
8. `android/app/src/main/kotlin/com/withyou/couple_photo_prototype/CoupleCryptoEngine.kt`（R-03：流式解密增量明文上限 + 64B 首部魔数回调 + 安全原子发布回滚）
9. `android/app/src/main/kotlin/com/withyou/couple_photo_prototype/MotionPhotoParser.kt`（R-04：结构化实况证据与高召回 EOI 预检分离、`MotionPhoto="0"` 与 UltraHDR GainMap 误判修复）
10. `lib/services/vault_store.dart`（R-05：暗室移出 `phase='completed'` 确认后再删 `.wyvm` 密文及残留重放守卫）
11. `pubspec.yaml`（版本递增至 `12.0.0+3202`，生成单 ARM64 `versionCode = 5202`）
12. `test/v12_m1_bug_remediation_test.dart` & `android/app/src/test/kotlin/com/withyou/couple_photo_prototype/M1NativeGateTest.kt`（新增 R-01 ~ R-05 专项 TDD 回归用例）

---

## 五、未在自动化环境覆盖、需真机/模拟器实测验收项（如实保持待验）

以下条目受限于本机无在线实体真机及外部云/WebDAV 服务凭据，自动化层已全部通过，真机实测仍保持**待验**状态，请在复验阶段使用 `C:/Users/momo/Desktop/12.0/WithYou-V12.0.0-M1-5202-arm64-test.apk` 逐项验证：

- **MuMu 首次冷启偶发显示裁切专项复核**：Build 5201 在 MuMu 实例 7 首次冷启观察到右侧裁切/下半屏黑（切换后台返回后恢复），实例 8 覆盖升级正常；尚需在 MuMu 与真机上实测首次冷启、横竖屏切换、切后台返回并记录渲染后端与窗口尺寸。
- **T-01 ~ T-09 真机与外部服务验收**：
  - `T-01`：5188 → 5202 同签名覆盖升级（含真实照片、暗室、悄悄话、点赞、收藏、纪念日逐项保留校验）
  - `T-02`：低于与跨过合并阈值的点心/收藏强杀冷启恢复 + 真实整库 `.withyou` 导出与隔离环境恢复闭环
  - `T-03`：荣耀/vivo/小米/OPPO/华为真机实况（保留 LIVE/音轨/方向）与普通静态大图（省空间正常转码）交叉验证
  - `T-04`：双张伴侣 `sync://` 同步照片拼图入库与重启可见
  - `T-05`：开启 TUN/VPN 代理下同 Wi-Fi 扫码/发现 1–2 秒握手同步
  - `T-06`：10–20 MB 大原图双机传输流式同步（UI 可交互、接收端文件哈希一致、无 OOM/崩溃）
  - `T-07`：真机一端手动调快系统时间 +30 天后正常端编辑，再校时重连验证双端收敛
  - `T-08`：批量暗室移入移出 + 密集 Toast 连点立即退页（库一致、无残留、无崩溃）
  - `T-09`：真相机/相册二维码扫描、真实 Cloud 凭据冷启重连、HTTPS WebDAV 401 重授权与停止等待、双机热点配对与网络切换
