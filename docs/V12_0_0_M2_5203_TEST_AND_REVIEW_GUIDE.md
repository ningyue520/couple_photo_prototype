# 与你同框（WithYou）V12.0 M2（5203）Codex 审查与测试指南

> **用途**：供 Codex 进行静态红线审计、代码红队审查、全量自动化回归复跑，以及真机测试验收对齐。  
> **工作边界**：所有审查与复测均在工作树 `D:\Codexapp\.wt\feat-v12.0`（分支 `feat/v12.0`）进行；**严禁修改**主工作区 `D:\Codexapp\couple_photo_prototype`。  
> **桌面目录红线**：`C:\Users\momo\Desktop\12.0\` 仅允许放置 `.apk` 安装包，严禁在该桌面目录写入 `.md`、`.txt` 或任何辅助文档。

---

## 一、审查上下文与测试包指纹

| 项目 | 数值 / 路径 |
| :--- | :--- |
| 代码工作树 | `D:\Codexapp\.wt\feat-v12.0`（分支 `feat/v12.0`） |
| Flutter / Dart 工具链 | `D:\Android\Flutter\bin`（Flutter `3.50.1` / Dart `3.14.0`） |
| Android SDK | `D:\Android\Sdk`（`build-tools/36.0.0`、`targetSdkVersion = 36`、`minSdkVersion = 24`） |
| 应用包名 (`applicationId`) | `com.withyou.couple_photo_prototype` |
| `pubspec.yaml` 版本 | `12.0.0+3203` |
| `android/local.properties` | `flutter.versionCode=3203` |
| Split `arm64-v8a` 版本信息 | `versionName = 12.0.0` · `versionCode = 5203` |
| 桌面测试包路径 | `C:\Users\momo\Desktop\12.0\与你同框_V12.0_M2_5203_120Hz流畅度与内存省电优化测试包.apk` |
| 安装包精确大小 | `28,970,573` 字节（约 `27.6 MB`） |
| 安装包 SHA-256 | `FB72A81E16C726653225141667C0C1A826D84B7A225355DBD744A5553E9DDE48` |
| QA 签名证书 SHA-256 | `e14220148dfa1909a24075d5fd55865c742d001785484588062b83d0ce11355a`（与 M1 `5202` 测试签名一致，支持原位覆盖升级） |

---

## 二、M2（`P-01` ~ `P-09`）改动范围与核心文件索引

### 1. P-01：常驻 `SyncWorkerIsolate` 后台 JSON / Base64URL 编解码
- **新增文件**：`lib/utils/sync_worker_isolate.dart`（`SyncWorkerIsolate.instance`、60s 空闲自回收、`canUseBackgroundIsolate()` `FakeAsync`/Web 回退、`encodeJson`、`decodeJson`、`encodeBase64UrlJson`、`decodeBase64UrlJson`）
- **改动文件**：
  - `lib/utils/background_json_codec.dart`
  - `lib/services/sync/couple_space_store.dart`
  - `lib/services/sync/couple_sync_protocol.dart`（`encodeOpsListAsync`、`decodeOpsListAsync`）
  - `lib/services/sync/lan_realtime_transport.dart`
  - `lib/services/sync/webdav_sync_transport.dart`
  - `lib/services/sync/cloud_sync_transport.dart`

### 2. P-02：Store 细粒度 `ValueListenable` 局部刷新切片
- **改动文件**：
  - `lib/services/album_library_store.dart`：`libraryRevisionListenable`、`preferencesRevisionListenable`、`albumRevisionListenable(String albumId)`、`_computeAlbumRevisionSignature()`、`dispose()` 统一清理切片 notifier。
  - `lib/services/sync/couple_space_store.dart`：`CoupleSyncProgressSnapshot`、`CoupleConnectionBadgeSnapshot`、`lanNetworkRevisionListenable`、`syncProgressListenable`、`connectionStateListenable`、`photoSyncBadgeListenable(String photoId)`、`updateSyncTransferProgress(...)`、`_emitFineGrainedSignals()`、`dispose()` 清理。

### 3. P-03：模糊抑制、`.repeat()` 循环动画休眠守卫与片元着色器预热
- **新增文件**：
  - `lib/utils/render_perf_governor.dart`（`RenderPerfGovernor.instance`、`suppressHeavyBlurListenable`、`beginTransition()`、`endTransition()`、`isAppInForegroundListenable`、`setAppInForeground()`）
  - `lib/utils/ambient_repeat_guard.dart`（`AmbientRepeatGuard`：后台/非当前/禁用 `TickerMode`/`reduceMotion`/5s 空闲暂停 `.repeat()`，支持 `poke()` 唤醒）
  - `lib/utils/shader_warmup_service.dart`（`ShaderWarmupService`：预热 3 支 `.frag` 着色器、并发去重、失败缓存安全降级）
- **改动文件**：
  - `lib/widgets/liquid_glass.dart`（`LiquidGlassContainer` 模糊抑制 + `ShimmerSweep` 循环休眠）
  - `lib/widgets/co_view_danmaku_stage.dart`
  - `lib/widgets/silk_shader_canvas.dart`
  - `lib/widgets/ink_spread_photo_frame.dart`
  - `lib/widgets/fluted_glass_veil_background.dart`
  - `lib/pages/viewer/viewer_overlay_chrome.dart`
  - `lib/widgets/couple_co_view_overlay.dart`
  - `lib/pages/love_bucket_list_page.dart`
  - `lib/widgets/wax_envelope_reveal_dialog.dart`

### 4. P-04：三级微缩图（`120px SCRUB`）与可取消并发解码闸门
- **改动文件**：
  - `android/app/src/main/kotlin/com/withyou/couple_photo_prototype/ThumbPyramidCache.kt`（新增 `SCRUB_EDGE_PX = 120`、`SCRUB_WEBP_QUALITY = 72`、`ThumbTier.SCRUB`、文件匹配 `(120|256|720)`、`CacheStats.scrubCount`、暗室路径硬拦截）
  - `lib/utils/image_providers.dart`（`PhotoDecodeTier.scrubMicro`、`scrubMicroTile(...)`、`_DecodeCancellationToken`、`_PhotoDecodeGate`：快滑并发 `2` / 常规并发 `4`、幂等 `releaseOnce` 绑定 `token.onCancel`、`_GuardedOneFrameImageStreamCompleter`、`_CancellableMultiFrameImageStreamCompleter`）
  - `lib/services/photo_warmup_service.dart`（同步调用 `PhotoImageProviders.setFastFlingDecodeLimit(...)`）
  - `lib/pages/home/home_timeline_view.dart`（`_scrubMicroTierNotifier` 快滑切换 `scrubMicroTile`，停稳 `120ms` 恢复 `sharedGridTile`，保留 `sharedGridTile` 作为 Hero 载体）

### 5. P-05：`< 20KB` 首屏极速启动摘要与暗室硬隔离
- **新增文件**：`lib/services/startup_digest_service.dart`（`StartupDigestAlbumCard`、`StartupHomeDigest`、`encodeBoundedJson` 强制 `<= 20480` UTF-8 字节与暗室片段/密文后缀硬拦截、`save`/`load`）
- **改动文件**：
  - `lib/services/album_library_store.dart`（`buildStartupDigest()`）
  - `lib/main.dart`（冷启动异步预填首屏公开摘要卡片与主题、`ShaderWarmupService.warmupAll()`、前后台切换联动与防抖写盘更新）

### 6. P-06：看图页零 `setState` 翻面跟手与背面专属陀螺仪
- **改动文件**：`lib/pages/photo_viewer_page.dart`（`_isDraggingFlipUpNotifier`、`_isDraggingFlipDownNotifier`、`_dragOrPullHideListenable`、`_flipDragListenable`、`_syncBackTiltSensorSubscription()` 仅在 `!wideSpread && _isFlipped && resumed && !hiding && !reduceMotion` 时挂载 `TiltSensorService`，切回正面/退后台/销毁即断电）

### 7. P-07：`O(1)` 万图时间流虚拟索引与退出重型页释放大图缓存
- **新增文件**：`lib/utils/timeline_virtual_index.dart`（`TimelineSectionSpec`、`TimelineSectionOffsetIndex`）
- **改动文件**：
  - `lib/pages/home/home_timeline_view.dart`
  - `lib/services/photo_warmup_service.dart`（新增 `ultra` 高配内存档位）
  - `lib/utils/image_providers.dart`（`PhotoImageProviders.releaseHighResViewerCache()` 精确驱逐 `width >= 720` 高清大图纹理并保留网格缩略图）
  - `lib/pages/photo_viewer_page.dart`、`lib/pages/editorial_collage_studio_page.dart`、`lib/pages/memory_player_page.dart`（`dispose()` 时调用 `releaseHighResViewerCache()`）

### 8. P-08：平板桌面时钟动态高/低刷新率协商
- **新增文件**：`android/app/src/main/kotlin/com/withyou/couple_photo_prototype/DisplayRefreshModeSelector.kt`
- **改动文件**：
  - `android/app/src/main/kotlin/com/withyou/couple_photo_prototype/MainActivity.kt`（`setDisplayRefreshMode` 通道处理 + `applyPreferredHighRefreshRate()`）
  - `lib/pages/viewer/viewer_display_controller.dart`（`setDisplayRefreshMode({required bool lowPowerAmbient})`、`isLowPowerAmbientRefresh`）
  - `lib/pages/tablet_clock_album_page.dart`（`_syncDisplayRefreshRate()`：控台隐藏且关秒数切 `ambient_low_power`，展控台/开秒数/退页面立即恢复 `high`）

### 9. P-09：滑动优先 I/O 避让调度器
- **新增文件**：`lib/utils/scroll_aware_io_scheduler.dart`（`ScrollAwareIoScheduler.instance`：滚动/交互忙碌期按 `key` 合并延后低优 I/O，停稳 `400ms` 后执行，支持 `flushPendingNow()` 立即落盘）
- **改动文件**：
  - `lib/main.dart`（小组件与离线识图同步接入，退后台 `paused`/`inactive` 触发 `flushPendingNow()`）
  - `lib/services/album_library_store.dart`（防抖落盘时若正在滑动则延后）

---

## 三、重点红队代码审查点（建议 Codex 逐项审计）

1. **P-01 常驻 Isolate 健壮性**：
   - 检查 `SyncWorkerIsolate` 在 60s 空闲回收与外部并发请求到达的竞态窗口，确认不会向已关闭 `SendPort` 发送消息或丢失 `Completer`。
   - 检查异常消息/解码异常时单个任务报错是否不影响常驻 Worker 存活或触发干净重建。
2. **P-02 切片 Notifier 生命周期与内存**：
   - 核查 `AlbumLibraryStore` 按 `albumId` 创建的 `_albumRevisionNotifiers` 与 `CoupleSpaceStore` 按 `photoId` 创建的 `_photoSyncBadgeNotifiers` 是否存在无限增长或测试/相册删除后未回收风险，并确认 `dispose()` 全量释放。
3. **P-03 租约泄漏与模糊闪烁边界**：
   - 核查 `RenderPerfGovernor.instance.beginTransition()` 返回的释放回调在所有路由关闭/异常路径是否保证成对调用且幂等，防止 `_transitionLeaseCount` 卡在 `> 0` 导致全站模糊永久关闭。
   - 核查 `AmbientRepeatGuard` 在 `reduceMotion`、页面 `TickerMode.valuesOf(context)` 切后台及 `didUpdateWidget` 切换 `enabled` 时的状态机闭环与 `Timer` 取消。
4. **P-04 并发解码闸门 `_PhotoDecodeGate`**：
   - 重点审计 `_grantSlot(_DecodeCancellationToken)` 与 `token.onCancel(releaseOnce)`：确认无论是 `waiter` 排队中被取消、正在解码中被滑出屏幕取消（`ImageStreamCompleter.onDisposed`），还是正常/异常结束触发 `finally { releaseGate?.call(); }`，都不会出现重复释放（`released` 布尔防重）或并发槽位永久泄露。
   - 核查 `ThumbPyramidCache.kt` 正则与前缀拦截，确保任何 `.wyv` / `.wyvm` / `private_vault` / `vault_staging` / `decoy` 绝不生成 120px 明文微缩图。
5. **P-05 `< 20KB` 启动摘要与暗室隔离**：
   - 审查 `StartupDigestService.encodeBoundedJson` 对极长相册名/情侣署名在 UTF-8 多字节字符截断下的行为及最终长度上界（`<= 20480` 字节）。
   - 审查 `_forbiddenVaultFragments` 对大小写/路径分隔符的过滤完整性，以及 `CouplePhotoApp` 与单独实例化 `AlbumLibraryStore` 之间的存储隔离。
6. **P-06 看图页陀螺仪与翻面拖拽**：
   - 核查宽屏对开态（`wideSpread`）、单图翻面途中退后台、滑至下一页或关闭看图页时 `TiltSensorService` `attach`/`detach` 计数是否严格对称，避免传感器残留耗电。
7. **P-07 释压范围与 Hero 返场**：
   - 核查 `PhotoImageProviders.releaseHighResViewerCache()`（`width >= 720`）是否只驱逐高清大图而完整保留 `microGrid`/`scrubMicro` 网格缩略图，避免退出看图页返回时间线时触发 Hero 闪白或重解码。
8. **P-08 刷新率选择器边界**：
   - 审查 `DisplayRefreshModeSelector.kt`：同分辨率多刷新率候选时不得意外切换分辨率；不支持高刷或仅单模式设备优雅降级；退出时钟页或销毁前必须还原 `high`。
9. **P-09 滑动避让与数据防丢失**：
   - 审查 `ScrollAwareIoScheduler` 在 `beginBusyInteraction()` / 滚动期间挂载任务后，若应用立即切后台（`AppLifecycleState.inactive` / `paused`）或调用 `flushChanges()`，能否确保挂起任务零丢失立即落盘且不留野 `Timer`。
10. **全局红线与工程约定**：
    - `lib/` 禁止 `package:flutter/material.dart` 与实际 `shrinkWrap: true`；
    - 严守 17 项权限白名单、`allowBackup="false"`、`0` `FOREGROUND_SERVICE`、单人 0 外联与 0 遥测。

---

## 四、M2 收尾阶段自测发现并修复的 3 处回归问题

1. **`test/backend_services_test.dart` 解码档位列表同步**：因 `PhotoDecodeTier` 在首位新增 `scrubMicro (120px)`，原 `limits` 数组未更新导致断言 `120 != 480`；已同步更新为 `[120, 480, 1080, 960, 1440, 1600, 2600]`。
2. **`ScrollAwareIoScheduler` 空闲定时器与摘要写入时机收敛**：
   - 原实现在非滚动（`!isBusy`）状态下也通过 `scheduleDeferred` 创建 250ms/400ms 延迟 `Timer`，并在 `AlbumLibraryStore._writeSnapshot()` 每次落盘时触发写入 `StartupDigestService`，导致 7 个老测试在 `postTest` 时触发 `!timersPending` 且导致 `test/v5_profile_save_test.dart` 对 `_storage` 通道 `writes == 2` 的断言变成 `3`。
   - 已改为仅在 `isBusy` 时延后调度，其余直接异步落盘，并将 `StartupDigestService.save` 收敛至 `lib/main.dart` 的 `_CouplePhotoAppState` 同步钩子。
3. **`_PhotoDecodeGate` 取消时并发槽位回收**：
   - `test/v61_motion_photos_test.dart` 整文件执行时 Group 6 销毁未解码完成的 `FirstFrameImageProvider` 流后并发槽位未能即时退还，导致后续 Group 7 `PostcardExportSheet` 的 `precacheImage` 永久排队（`savedCount` 为 0）。
   - 已将 `acquire()` 改造为返回幂等一次性 `VoidCallback?` 释放句柄并绑定 `token.onCancel(releaseOnce)`，流销毁即归还并发名额。

---

## 五、全量自动化验证命令与实测结果（Windows PowerShell 5.1 可复现）

以下所有命令均在最后一次代码改动后于 `D:\Codexapp\.wt\feat-v12.0` 实际跑通：

```powershell
# 1. 配置工具链（当前会话有效）
$env:PATH = "D:\Android\Flutter\bin;$env:PATH"
Set-Location "D:\Codexapp\.wt\feat-v12.0"

# 2. 静态分析（实测：0 issues）
flutter analyze --no-pub

# 3. 工程红线扫描（实测：0 命中；shrinkWrap 仅注释提及，0 实际代码）
Select-String -Path (Get-ChildItem lib -Recurse -Filter *.dart).FullName -Pattern "package:flutter/material\.dart"
Select-String -Path (Get-ChildItem lib -Recurse -Filter *.dart).FullName -Pattern "shrinkWrap:\s*true"

# 4. M2 专项 Dart 测试（实测：13/13 PASS，0 失败）
flutter test --no-pub test/v12_m2_fluidity_and_memory_test.dart --timeout 30s -r expanded

# 5. 全量 Flutter 测试（实测：1031/1031 PASS，耗时 2m53s，0 失败 0 跳过）
flutter test --no-pub -j 2 -r compact

# 6. Android 原生 JUnit 与合并 Release Manifest 校验
# 实测：M1NativeGateTest (13/13) + M2PerformanceGateTest (3/3) = 16/16 PASS；
# 合并清单 build\app\intermediates\merged_manifest\release\processReleaseMainManifest\AndroidManifest.xml：
# allowBackup="false"、0 FOREGROUND_SERVICE、17 项权限白名单
Set-Location "D:\Codexapp\.wt\feat-v12.0\android"
.\gradlew.bat :app:testDebugUnitTest :app:processReleaseMainManifest --rerun-tasks --no-daemon "-Pkotlin.incremental=false" "-Dkotlin.compiler.execution.strategy=in-process"

# 7. 原生 6 组 PowerShell 逻辑套件（实测：6/6 PASS，合计 704 项断言）
Set-Location "D:\Codexapp\.wt\feat-v12.0"
powershell -NoProfile -ExecutionPolicy Bypass -File test/native_v11_core_test.ps1          # 64/64
powershell -NoProfile -ExecutionPolicy Bypass -File test/native_v11_r1_couple_sync_test.ps1 # 54/54
powershell -NoProfile -ExecutionPolicy Bypass -File test/native_v11_transport_test.ps1     # 89/89
powershell -NoProfile -ExecutionPolicy Bypass -File test/native_motion_parser_test.ps1     # 29/29
powershell -NoProfile -ExecutionPolicy Bypass -File test/native_backup_archive_test.ps1    # 14/14
powershell -NoProfile -ExecutionPolicy Bypass -File test/native_v70_vault_and_tx_test.ps1  # 454/454

# 8. APK 产物体积 / Badging / 签名 / 哈希核验
$apk = "C:\Users\momo\Desktop\12.0\与你同框_V12.0_M2_5203_120Hz流畅度与内存省电优化测试包.apk"
(Get-FileHash -Path $apk -Algorithm SHA256).Hash
& "D:\Android\Sdk\build-tools\36.0.0\aapt2.exe" dump badging $apk | Select-String -Pattern "^(package:|native-code:|targetSdkVersion:)"
& "D:\Android\Sdk\build-tools\36.0.0\apksigner.bat" verify --print-certs $apk
```

### M2 专项测试用例覆盖列表
- **Dart (`test/v12_m2_fluidity_and_memory_test.dart`, 13/13)**：
  - `P-01`：常驻 `SyncWorkerIsolate` 复用、大 JSON 与 Base64URL 编解码及 `FakeAsync` 回退
  - `P-02`：`AlbumLibraryStore.albumRevisionListenable` 相册局部隔离通知；`CoupleSpaceStore.updateSyncTransferProgress` 局部刷新不触发全局重建
  - `P-03`：`LiquidGlassContainer` 快滑/转场期模糊抑制与恢复；`AmbientRepeatGuard` 空闲 5s/后台休眠与 `poke` 唤醒；`ShaderWarmupService` 3 着色器预热缓存与失败降级
  - `P-04`：`scrubMicro` 120px 桶与 `fastFling` 并发闸门限流
  - `P-05`：`StartupDigestService` `<= 20KB` 裁剪、暗室路径硬拦截与损坏状态兜底
  - `P-06`：`PhotoViewerPage` 正面零陀螺仪订阅、仅翻至背面开启及切回/销毁断电
  - `P-07`：`TimelineSectionOffsetIndex` 10,000+ 张图 `O(1)`/`O(log N)` 查找（`< 10ms`）；`PhotoImageProviders.releaseHighResViewerCache()` 仅清理 `>= 720px` 大图并保留网格缩略图
  - `P-08`：`TabletClockAlbumPage` 隐藏控台且关秒数切入 `ambient_low_power`，退出恢复 `high`
  - `P-09`：`ScrollAwareIoScheduler` 滑动期合并延后、停稳 400ms 执行、`flushPendingNow` 立即落盘
- **Kotlin (`android/app/src/test/kotlin/com/withyou/couple_photo_prototype/M2PerformanceGateTest.kt`, 3/3)**：
  - `displayRefreshModeSelectorPicksHighestForHighAndLowPowerForAmbient`
  - `displayRefreshModeSelectorFallsBackToLowestRateWhenOnly90And120Supported`
  - `thumbPyramidSpecSupports120PxScrubTierAlongside256And720AndBlocksVault`

---

## 六、真机手工验收清单（需实机环境复测）

1. **原位覆盖升级**：在已安装 M1 (`5202`) 的实机上直接安装 `5203`，确认旧相册、纪念日、双人配对状态、隐私暗室与收藏均无损保留，桌面仅显示唯一应用图标。
2. **冷启动首帧观感 (`P-05`)**：有公开图库的设备强杀冷启，观察首帧直出摘要与主题，确认不先露出暗室照片。
3. **120Hz 万图时间流甩滑 (`P-03`/`P-04`/`P-07`/`P-09`)**：高刷设备上快速上下甩滑长列表，观察无明显掉帧、停止滑动后瞬间恢复清晰缩略图与毛玻璃效果。
4. **看图页 3D 翻面与内存释压 (`P-06`/`P-07`)**：看图页正面静止时无陀螺仪晃动消费，上滑翻至明信片背面后随倾斜微动；反复打开并退出大图/拼图/放映室，观察内存稳定回落且返回主页网格不闪烁。
5. **平板桌面时钟低刷省电 (`P-08`)**：平板横屏进入时钟页、隐藏底部控台并关闭秒数，用手机刷新率浮窗或开发者选项观察刷新率切至低刷；唤出控台、开启秒数或退出时钟页立即回到高刷。

---

## 七、给 Codex 的审查执行建议

建议按以下四步输出最终审查报告（按严重度分为 `P0` 阻断 / `P1` 重要 / `P2` 建议）：
1. **静态门禁复核**：核对 `lib/` 无 `package:flutter/material.dart`、无 `shrinkWrap: true`，核对 `AndroidManifest.xml` 与 `build.gradle.kts` 无权限越界、无关闭混淆或误改签名配置。
2. **代码红队审查**：重点按第三节清单逐文件审阅 `P-01`~`P-09` 新增与修改点，排查生命周期泄漏、竞态条件、暗室隔离边界与异常吞没隐患。
3. **全量测试复跑**：按第五节命令实际重跑 `flutter analyze`、`flutter test`、`:app:testDebugUnitTest` 与 6 组 `.ps1` 原生套件，核验零回归。
4. **输出结论**：明确给出是否达到可合并主分支 / 可对外发布标准，如有问题附上具体文件路径、行号与最小修复建议。
