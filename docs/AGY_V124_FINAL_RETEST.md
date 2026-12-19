# 与你同框 V12.4.0 独立复验记录

- **工作树与分支**：`D:\Codexapp\yunitongkuang\.wt\v124-codex`，分支 `feat/v12.4-codex`
- **起始与修复 SHA**：起始对照基线 `742a13a`；本轮发现问题与补测修复提交 `b3956b5`；版本号递进与终审记录提交（见本文件末次提交）
- **与 `742a13a` 差异**：生产代码 `+671/-131`（净 `+540` 行，修复 S01–S13 与 B3-02/B3-03/B3-05 实锤缺陷），测试代码 `+1219/-5`（净 `+1214` 行，新增 `V124FinalAcceptanceJvmTest.kt` 并扩充 5 份 Dart/Python 回归集）
- **运行环境**：`2026-12-19`，Windows 11（Windows PowerShell 5.1.26100.8115；本机未安装 `pwsh` 7，对无 BOM 含中文脚本 `native_v70_vault_and_tx_test.ps1` 采用不改仓库的 UTF-8 BOM 临时副本等效执行），JDK `21.0.12.1`，Flutter `3.50.1` / Dart `3.14.0`，Python `3.12.10`，Android SDK `build-tools 36.0.0`
- **测试设备 / API / ABI**：MuMu 专用隔离测试实例 7（`WithYou-5201-isolated-test`，`127.0.0.1:16608`，Android 12 / API 32 / `x86_64` 主机含 ARM 转译运行 `arm64-v8a` APK）
- **总体结论**：
  - **工程与模拟器验收：通过**（所有自动化测试、全量 1455 项 Flutter、90 项 Android JVM、15 项原生脚本、通道契约 8 项测试、独立 10k 25ms 基准、`verify_v12_release.ps1` 含 9 项反射签名级 DEX 实检、以及 MuMu 保留数据原地覆盖升级 `5228 -> 5231` 全部通过）。
  - **真机硬件缺口（单列，不冒充通过）**：物理双机 LAN/热点发现、真机 CameraX 快切 20 次 BufferQueue 内存、真机 ML Kit 离线 OCR/人脸新鲜样张推理、真机麦克风/音频焦点、真机温控/功耗/高刷帧率、以及用户历史 `> 600,000` PBKDF2 迭代数真实旧档样本均需实机补验。

---

## 逐项核验矩阵（S01–S14 & B3-01–B3-06）

|ID|状态|复现输入或操作|预期与实际|命令及退出码|证据相对路径|修复 SHA 和再验|
|---|---|---|---|---|---|---|
|S01|PASS|投影第 1 个监听成功、第 2 个连续抛错 2 次后恢复；检查同批多信封投影失败停止继续解包合并|失败不确认游标与来源，不落盘未投影去重态，成功监听仅执行 1 次，同批后续信封不被提前合并|`flutter test test/v124_sync_acceptance_test.dart` (exit=0)|`build/acceptance/20261219-183353/focused_after_fixes_v5.log`|`b3956b5` (`couple_space_store_part_07.dart:556` `continue` -> `break`)，再验全绿|
|S02|PASS|同包业务更新 + 合法 `spaceUnbind` 且投影抛错、宿主 `onPersistRemoteProjections=false`；随后同空间重连并投递旧会话加密包|撤权/解绑优先于失败投影，`_pendingProjections` 与 `_remoteProjectionRevision` 同步清理使解绑快照成功落盘；同空间重连不重放过期闭包，旧会话包被拒|`flutter test test/v124_sync_acceptance_test.dart` (exit=0)|`build/acceptance/20261219-183353/focused_after_fixes_v5.log`|`b3956b5` 新增 `_clearPendingRemoteProjections()` 覆盖全部撤权/解绑/清锁/恢复/重连路径，再验全绿|
|S03|PASS|阻塞 `saveCoupleSpaceSnapshot(A)` 后改 B 再 `dispose()` 并释放 A；阻塞写盘期间调用 `beginExclusiveStorageFreeze()`；校验 `main.dart` dispose 顺序与 `_loadFailed`/冻结门控|最终持久化快照为 B；`beginExclusiveStorageFreeze()` 等待在途 `_flushInFlight` 完成后返回；`main.dart` 先销毁 `CoupleSpaceStore` 再销毁 `CoupleLibraryBridge` 保留桥接状态|`flutter test test/v124_sync_acceptance_test.dart test/v124_batch1_remediation_test.dart` (exit=0)|`build/acceptance/20261219-183353/focused_after_fixes_v5.log`|`b3956b5` (`couple_space_store_part_01.dart` & `lib/main.dart`)，再验全绿|
|S04|PASS|已有游标纯重放 `hasMore=true`；空信封 + `hasMore=true` + 游标未进；`partialFailure=true`；并发 `syncNow`|纯重放精确 2 轮退出（`pullCalls == 2`）；空信封停滞与 `partialFailure` 均报 `hasPendingRemoteWork == true` 不误报完成|`flutter test test/v124_sync_acceptance_test.dart` (exit=0)|`build/acceptance/20261219-183353/focused_after_fixes_v5.log`|`b3956b5` (`couple_space_store_part_07.dart:695-708`)，再验全绿|
|S05|PASS|未知归属哈希请求；阻塞下载后分别触发隐藏、软删撤回（`photoSoftTrash`）、解绑换空间；别名哈希授权、缓存命中后隐藏复核、`checkDisk:true` 磁盘复核、20 并发峰值 `<= 4`|未知归属 0 下载 0 写盘 0 注册；隐藏/撤回/换空间后拒绝写盘并异步清理残留（零同步 IO）；别名通过且隐藏后不复用缓存；同资源跨 `checkDisk` 共享 1 次下载，20 并发峰值 `<= 4`|`flutter test test/v124_blob_acceptance_test.dart test/v124_batch1_remediation_test.dart test/v12_1_stage2_migration_test.dart` (exit=0)|`build/acceptance/20261219-183353/focused_after_fixes_v5.log`|`b3956b5` (`couple_library_bridge_part_02/03/04.dart` & `couple_library_bridge.dart`)，再验全绿|
|S06|PASS|运行 `test/v12_1_stage3_motion_test.dart` 全组及 `couple_library_bridge_motion_ext.dart` 撤权后清理审计|私享原图恢复（保留 `saved == true` 断言），不另拉独立动态视频；`commitSyncedMotion` 后权限失效时异步清理残留动态文件|`flutter test test/v12_1_stage3_motion_test.dart` (exit=0)|`build/acceptance/20261219-183353/focused_after_fixes_v5.log`|`b3956b5` (`couple_library_bridge_motion_ext.dart`)，再验全绿|
|S07|PASS|JVM 测 `VoiceNoteSupport` 同名同内容幂等、同名异内容保护旧文件、超限、非法目录；修复 `activeRecordingTempName` 比对与 `resolvePublicVoiceFile` / `handlePruneOrphanVoiceFiles` 重定向目录及文件 symlink 防护|合法往返、冲突保旧、超限/非法目录拒收；`activeRecordingTempName` 按 `".$safeName.tmp"` 精准互斥；全局单例释放受保护。Windows 无符号链接权限限制单列|`gradlew.bat :app:testDebugUnitTest` + `native_v90_voice_note_vault_and_archive_test.ps1` (exit=0)|`build/acceptance/20261219-183353/android_jvm_after_fixes.log`|`b3956b5` (`VoiceNoteSupport.kt`, `VoiceNoteControllerFileExt.kt`, `V124FinalAcceptanceJvmTest.kt`)，再验全绿|
|S08|PASS|迟到 `startRecording` 在 `dispose()` 后成功返回；同实例迟到 `play` 被新播放覆盖；`handlePlay` 在 `ioExecutor` 解密暗室前先检 `disposed`/代次|迟到录音成功发带 `sessionId` 的 `cancelRecording` 释放麦克风而不误伤新会话；迟到播放发带 `sessionId` 的 `stop`；销毁/换代后不再提前解密暗室明文落盘。真实硬件麦克风需实机复验|`flutter test test/v124_voice_dispose_test.dart` + `gradlew.bat :app:testDebugUnitTest` (exit=0)|`build/acceptance/20261219-183353/focused_after_fixes_v5.log`|`b3956b5` (`VoiceNoteController.kt`, `voice_note_service.dart`, `v124_voice_dispose_test.dart`)，再验全绿|
|S09|PASS|核查 `LibraryStateDb.kt`、`V124Batch2WalAndLifecycleTest.kt`、`native_snapshot_read_test.ps1`（时间回拨、主备损坏、SQLite `-1` 判断、失效标志）|健康主文件始终优先（含时钟回拨）；SQLite `insertWithOnConflict == -1L` 拦截有效。说明：当前为 JVM/纯 Kotlin 仲裁与原生脚本验证，真实 Android SQLite 盘满写入故障需实机/仪器测试补验|`gradlew.bat :app:testDebugUnitTest` + `native_snapshot_read_test.ps1` (exit=0)|`build/acceptance/20261219-183353/android_jvm_after_fixes.log`|基线 `742a13a` 验证通过，JVM 90/90 全绿|
|S10|PASS|修复 `MediaImportController.finish()` 最终 `ready` journal 写盘失败静默报成功漏洞；修复 `v124_import_triage_sheet.dart` 冻结态重选先污染内存问题；跑 `v124_triage_acceptance_test.dart` 全组|写 `ready` journal 失败返回 `failure` + `journal_write_failed`；冻结态重选直接拦截至不改内存；确认报错重载真实态|`flutter test test/v124_triage_acceptance_test.dart` + `gradlew.bat :app:testDebugUnitTest` (exit=0)|`build/acceptance/20261219-183353/focused_after_fixes_v5.log`|`b3956b5` (`MediaImportController.kt`, `v124_import_triage_sheet.dart`)，再验全绿|
|S11|PASS|加固 `OverlayCameraController.kt`（`emitTransformEvent` 校验 `openGen`、`activeImageCapture` `@Volatile`、方向监听校验 `disposed`/`boundGen`）、`OfflineOcrTextController.kt`（`IdleOcrClient` `inFlightTasks` 延迟关闭防误关、`supported` `@Volatile` 与非致命异常不永久熔断）、`OfflineVisionIndexController.kt`（空闲关闭移至 `visionExecutor` 不阻塞搜索 DB、`analyzeSinglePhoto` 引用计数延迟回收位图）|JVM 单测验证 `IdleOcrClient` 在途晚完成任务不误关且 `close` 失败后重试生效；源码根除超时位图 UAF 与 5s DB 锁阻塞。真机 CameraX 快切 20 次与 ML Kit 实际推理内存/ANR 单列待实机复验|`gradlew.bat :app:testDebugUnitTest` (exit=0)|`build/acceptance/20261219-183353/android_jvm_after_fixes.log`|`b3956b5` (`OverlayCameraController.kt`, `OfflineOcrTextController.kt`, `OfflineVisionIndexController.kt`, `V124FinalAcceptanceJvmTest.kt`)，再验全绿|
|S12|PASS|修复 `memory_search_batch_dock.dart` 撤回/隐藏当帧多选计数与「去拼图」状态延迟一帧不一致问题；跑全量搜索/收藏/导入报告/极端视口回归测试|当帧可见选中数与按钮状态立即对齐；全量 1455 项测试含搜索/暗室隐藏过滤/导入报告失败原因/极端视口零溢出均通过|`flutter test --no-pub --concurrency=6` (exit=0)|`build/acceptance/20261219-183353/full_flutter_green.log`|`b3956b5` (`memory_search_batch_dock.dart`)，再验全绿|
|S13|PASS|修复 `PhotoShareSnapshot.stillAllowed` 漏检远端 `SyncPhotoRecord.isTrashed`；`choosePrivatePhotoShare` 支持撤权监听及确认前二次校验直接关闭；`MediaImportService.shareFile`/`shareFiles` 调用原生前先验 `canPublish()`；跑备份原生脚本|撤回后 `stillAllowed == false` 且原生分享 0 调用；备份矩阵 35 assertions + V80/V90 兼容脚本通过。注：当前 PBKDF2 迭代上限为 `600,000`，未提供历史 `> 600,000` 真实样本，不宣称超出该上限的历史样本兼容|`flutter test test/v124_batch3_remediation_test.dart test/v12_m3_ux_simplification_test.dart` + `native_backup_archive_test.ps1` (exit=0)|`build/acceptance/20261219-183353/focused_after_fixes_v5.log`|`b3956b5` (`private_photo_share_choice.dart`, `media_import_service.dart`, `v124_batch3_remediation_test.dart`)，再验全绿|
|S14|PASS|新增 100 条端到端同步 ops 批量回放测试；独立运行 10k 去重 25ms 基准（无并发 Gradle）；验证 20 并发峰值 `<= 4`；MuMu 实测三次冷启动|100 条同步全量入库且通知收敛；10k 去重 25ms 基准 11/11 全通过；MuMu 冷启动 925ms / 606ms / 582ms。真机功耗/高刷需实机补验|`flutter test test/v12_2_stage1_n33_duplicate_merge_test.dart` + `test/v124_sync_acceptance_test.dart` (exit=0)|`build/acceptance/20261219-183353/bench_n33_10k.log`|`b3956b5`，再验全绿|
|B3-01|PASS|逐项审计 `01f83b4..f5946d4` 生产与测试差异（`V124SharePreview*`、`AsyncEpochGuard`、`MockSyncRelayHub`/`MockDualDeviceTransport`、`GalleryThemePack` 枚举）|0 误删有效生产功能，6 套 `GalleryThemeId` 反序列化与渲染完整保留；`f5946d4` 夹带 `heart_bloom -> detentSnap` 防测试 pending timer 已确认无副作用|`git diff --numstat 01f83b4 f5946d4` (exit=0)|见本报告汇总|只读审计通过|
|B3-02|PASS|修复 `scripts/check_method_channels.py` 4 项解析漏洞（helper 混合动态参数漏检、Kotlin 嵌套块注释、常量拼接、Kotlin EventChannel 变量注册），扩充 `test_check_method_channels.py` 至 8 项正反单测|17 MethodChannels (260 methods) + 11 EventChannels、284 Dart calls、0 missing、0 unresolved；8/8 正反单测全通过|`python scripts/test_check_method_channels.py` (exit=0)|`build/acceptance/20261219-183353/channel_tests_final.log`|`b3956b5` (`scripts/check_method_channels.py`, `scripts/test_check_method_channels.py`)，再验全绿|
|B3-03|PASS|修复 P0 契约不匹配（Dart 检 `ok`/`deletedFiles` 而原生返回 `evictedCount`/`evictedFileNames`）、`main.dart` 动态重扫 + 共享别名/仪式引用 + `MediaReferenceGuard` 守卫、`ThumbPyramidCache.pruneOrphans` 保护 `inflightLocks`；JVM 实测临时目录 6 组真实缩略图|预算驱逐与孤儿清理独立记录、6 组中 5 组受保护文件 100% 留存、仅删孤儿并核对脱敏文件名摘要；5 种保护条件全部通过|`flutter test test/v124_batch3_remediation_test.dart` + `gradlew.bat :app:testDebugUnitTest` (exit=0)|`build/acceptance/20261219-183353/android_jvm_after_fixes.log`|`b3956b5` (`media_import_service.dart`, `main.dart`, `ThumbPyramidCache.kt`, `V124FinalAcceptanceJvmTest.kt`)，再验全绿|
|B3-04|PASS|核查 `storage` 独占冻结/内存档位/体检、`media` 独占 `backfillPhotoGpsBatch`、`getStorageEngineStats` 历史 0 调用|通道归属清晰、无 `MissingPluginException` 跨通道误路由；通道契约脚本 0 缺失|`python -I scripts/check_method_channels.py --root .` (exit=0)|`build/acceptance/20261219-183353/channels_final.log`|验证通过|
|B3-05|PASS|修复 `WithYouWidgetRenderer.evictThumbForSourcePath(Context, String)` 源码缺失漏洞；补齐 `proguard-rules.pro` 宿主 `@JvmStatic` 规则；升级 `verify_v12_release.ps1` 为字段/方法/构造器签名级 DEX 实检|最终 R8 `classes.dex` 实检 62 个必需类 + 9 项反射字段/方法/构造器精确签名 100% 存在，`WebDavSyncController=0`|`scripts/verify_v12_release.ps1 -Apk ... -BuildNumber 3231 -Version 12.4.0` (exit=0)|`build/acceptance/20261219-183353/verify_v12_release_5231.log`|`b3956b5` (`WithYouWidgetRenderer.kt`, `proguard-rules.pro`, `verify_v12_release.ps1`, `V124FinalAcceptanceJvmTest.kt`)，再验全绿|
|B3-06|PASS|比对 `6bc92d7..HEAD` 的 `AndroidManifest.xml`、`LibraryRelationalDb.kt`、清理面板预留分支、8 份 Kotlin WebDAV 黑名单；MuMu 单人冷启查 UID 10041 网络统计|全部红线 0 回退，`allowBackup=false`、`usesCleartextTraffic=false`、0 前台服务、0 遥测、单人未配对 `netstats` 为空（0 外联）|`verify_v12_release.ps1` + `adb shell dumpsys netstats` (exit=0)|`build/acceptance/20261219-183353/verify_v12_release_5231.log`|验证通过|

---

## 结果汇总

### 1. 自动化测试门禁
- **`flutter analyze --no-pub`**：`No issues found!`（退出码 `0`，耗时 `4.4s`）
- **聚焦 Flutter 测试**（8 份核心验收文件）：`43/43` 全部通过（退出码 `0`）
- **全量 Flutter 测试**（`flutter test --no-pub --concurrency=6 -r expanded`）：
  - 基线 `742a13a`：`1446` 通过、`0` 失败、`0` 跳过（退出码 `0`）
  - 修复首轮全量暴露 3 项回归（`v70_redteam_perf_and_concurrency_test` 检出同步 `existsSync`/`deleteSync`、`v12_1_stage2_migration_test` 显式迁移预拉取被未知归属拦截、`v12_m3_ux_simplification_test` 撤权点分享弹窗未关闭），均当场源码修复。
  - 修复后最终全量（`b3956b5`）：**`1455` 通过、`0` 失败、`0` 跳过**（退出码 `0`，耗时 `2m04s`）
- **独立 10k 25ms 去重基准**（`test/v12_2_stage1_n33_duplicate_merge_test.dart`）：`11/11` 全部通过（退出码 `0`，`motionOnly first-screen render=40ms`）
- **通道契约审计与单测**：
  - `python -I scripts/check_method_channels.py --root .`：`17 MethodChannels (260 registered methods) + 11 EventChannels, 284 Dart calls (209 unique channel::method pairs), 0 missing, 0 unresolved`（退出码 `0`）
  - `python scripts/test_check_method_channels.py`：`Ran 8 tests in 11.760s — OK`（退出码 `0`）
- **Android JVM 单元测试**：
  - `build/app/test-results/testDebugUnitTest/*.xml`：`20` 份 XML，合计 **`90` tests、`0` errors、`0` failures、`0` skipped**（较基线 `86` 新增 `V124FinalAcceptanceJvmTest` 4 项），`:app:assembleDebug` 成功。
- **全部 15 个原生脚本**（退出码均为 `0`）：
  1. `native_backup_archive_test.ps1` — `Backup archive matrix passed (35 assertions)`
  2. `native_motion_parser_test.ps1` — `Motion parser matrix passed (30 assertions)`
  3. `native_snapshot_read_test.ps1` — `Snapshot read matrix passed`
  4. `native_v10_fullstack_test.ps1` — `ALL 32 V10.0 FULLSTACK NATIVE TESTS PASSED`
  5. `native_v11_core_test.ps1` — `ALL 63 V11.7 CORE NATIVE TESTS PASSED`
  6. `native_v11_r1_couple_sync_test.ps1` — `ALL 51 V11.8 ROUND-1/2/3 COUPLE SYNC NATIVE TESTS PASSED`
  7. `native_v11_transport_test.ps1` — `ALL 98 V11.7 NATIVE TRANSPORT TESTS PASSED`
  8. `native_v62_audio_and_errors_test.ps1` — `V6.2 audio & error matrix passed (17 assertions)`
  9. `native_v70_vault_and_tx_test.ps1` — `V7.0 Vault, WYE1, Restore-Tx & Parser native matrix passed (493 assertions)`
  10. `native_v80_lunar_and_widget_test.ps1` — `V8.0 lunar & widget & backup compatibility matrix passed (27 assertions)`
  11. `native_v80_m2_compose_test.ps1` — `V8.0-M2 overlay compose & Sobel matrix passed (12 assertions)`
  12. `native_v80_m3_fts_and_vision_test.ps1` — `ALL 18 V8.0-M3 VISION & FTS TESTS PASSED`
  13. `native_v80_m4_wax_envelope_and_capsule_test.ps1` — `ALL 16 V8.0-M4 WAX ENVELOPE & CAPSULE TESTS PASSED`
  14. `native_v90_theme_schedule_and_widget_test.ps1` — `V9.0 theme schedule & widget renderer compatibility matrix passed (27 assertions)`
  15. `native_v90_voice_note_vault_and_archive_test.ps1` — `ALL 29 V9.0 VOICE/VAULT/ARCHIVE NATIVE TESTS PASSED`

### 2. 最终可覆盖安装 APK 签名、Manifest 与 DEX 验收
- **版本与构建号**：`pubspec.yaml` 与 `android/local.properties` 同步递增至 `12.4.0+3231`；非 split 参考 Manifest（`debug` / `release`）为 `3231`，`arm64-v8a` split 变体（`qaRelease`，R8 混淆与资源压缩全开，沿用与 5228/5230 相同的项目现有签名证书）最终 `versionCode = 5231`（严格大于桌面 `5230` 与设备 `5228`）。
- **包名 / ABI / SDK**：`com.withyou.couple_photo_prototype` / `arm64-v8a` / `minSdk=24` / `targetSdk=36`
- **签名验证**：APK Signature Scheme v2 `true`，Signer #1 SHA-256 `e14220148dfa1909a24075d5fd55865c742d001785484588062b83d0ce11355a`（与 5228、5230 完全一致）
- **Manifest 校验**：`debug` / `release` / `qaRelease` 均精确 17 权限、`allowBackup=false`、`fullBackupContent=false`、`usesCleartextTraffic=false`、`enableOnBackInvokedCallback=true`，零禁用遥测/前台服务组件。
- **DEX 与反射实检**：`DEX = 1`，总类数 `6590`，必需类 `62` 全存在，`WebDavSyncController = 0`，9 项精确反射签名全部在最终 R8 DEX 中命中（`WorkDatabase_Impl.<init>()V`、`WithYouWidgetRenderer.INSTANCE` + `evictThumbForSourcePath(Context,String)V`、`VaultSecurityController.Companion` + 宿主及 `$Companion.markCrossDeviceMigrationPending(Context)V`、`LibraryStateDb.Companion` + 宿主及 `$Companion.clearAllForContext(Context)V`）。
- **最终产物与交付路径**：
  - 工程产物：`build/app/outputs/apk/qaRelease/app-arm64-v8a-qaRelease.apk`
  - 桌面交付：`C:\Users\momo\Desktop\12.0\与你同框_V12.4.0_5231_arm64_终审修复验收版_20261219_1928.apk`（未覆盖旧包 `5230`）
  - 文件大小：`34,931,539 bytes`
  - SHA-256：`71e034858fff1dcfd91db099097c0be4ce2794bc8f6fa903a32a0b8714860689`

### 3. 设备保留数据覆盖升级与冷启动实测（MuMu 实例 7）
- **升级前**：`12.2.0 / 5228`（`userId=10041`，`firstInstallTime=2026-12-10 19:55:10`，旧包证书 `e1422014...1355a`）
- **覆盖命令**：`adb -s 127.0.0.1:16608 install -r ...` -> `Performing Streamed Install | Success`（`exit=0`，未清数据/未卸载/未降级，`firstInstallTime` 与 `userId=10041` 保持不变）
- **升级后**：`12.4.0 / 5231`（`lastUpdateTime=2026-12-19 19:27:03`）
- **三次冷启动**：
  - Run 1：`TotalTime=925ms` / `WaitTime=930ms` (`Status: ok, LaunchState: COLD`)
  - Run 2：`TotalTime=606ms` / `WaitTime=608ms` (`Status: ok, LaunchState: COLD`)
  - Run 3：`TotalTime=582ms` / `WaitTime=585ms` (`Status: ok, LaunchState: COLD`)
- **稳定性与红线**：`PID=2934` 稳定存活，0 `FATAL EXCEPTION`、0 `ANR`、0 `NoSuchMethodError`、0 `FlutterError`/未捕获异常、`uiautomator` 正确呈现 20 个首页语义控件、`dumpsys netstats` 对 `uid=10041` 无任何出网记录。证据：`build/acceptance/20261219-183353/mumu_5231_home.png`、`mumu_5231_ui_dump.xml`、`mumu_5231_logcat.txt`。

### 4. 同条件体量与代码统计
- **APK & DEX 对比（同条件 `arm64-v8a` R8）**：
  - 旧 `5230`：`apk_bytes=35,536,051`，`dex_count=1`，`dex_raw=5,303,956`，`dex_comp=2,312,331`
  - 新 `5231`：`apk_bytes=34,931,539`（**-604,512 B / -590 KB**），`dex_count=1`，`dex_raw=4,988,748`（**-315,208 B**），`dex_comp=2,212,565`（**-99,766 B**）
- **代码净行数**：
  - 瘦身阶段 `01f83b4..f5946d4`：生产 `+1023/-1357`（净 `-334`），测试 `+1162/-144`（净 `+1018`），文档 `+298/-0`
  - 总改动 `6bc92d7..b3956b5`：生产 `+4141/-2059`（净 `+2082`），测试 `+4462/-148`（净 `+4314`），文档 `+367/-0`

### 5. 未决项与真机补验清单
- **P0/P1 工程阻塞**：0 项。
- **真机补验项（模拟器无法替代）**：
  1. 两台物理 Android 真机 LAN 配对、热点发现、跨机加密照片/实况/语音往返；
  2. 物理机 CameraX 快速切换与退出 20 次 BufferQueue 内存/帧率观察；
  3. 物理机 ML Kit 离线 OCR 与人脸检测对新鲜非空人像样本的实时推理（`supported=true, faceCount>=1`）；
  4. 物理机麦克风录制/焦点打断、Android 9 及以下存储权限弹窗等待、温控/功耗与 120Hz 高刷帧率；
  5. 若需验证 `> 600,000` PBKDF2 迭代数的极早期归档兼容，需提供真实历史归档样本；
  6. 生产签名正式上架需配置私有 `android/key.properties`（注意：切换正式 keystore 证书后不可直接覆盖当前 Debug/QA 证书 5228/5230/5231 内测包）。
- **文档与提交**：已同步更新 `MEMORY.md`，未进入 Batch 4，未触碰主目录与其他工作树，未推送远程。
