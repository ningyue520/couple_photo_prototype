# 与你同框 V12.0 M3 极简重构、复审整改与纯局域网版测试及交付指南

> 对应版本：`12.0.0+3203`（`pubspec.yaml` 保持未改；分支 `feat/v12.0`，工作区 `D:\Codexapp\.wt\feat-v12.0`）
> 阶段范围：V12.0 **M3（`U-01 ~ U-10` 极简重塑 × `A-02` 模块拆解 × 独立复审 `P1/P2` 全量整改 × 主人决策移除网盘只留局域网）**

---

## 一、大白话更新与修复说明（方便主人直接阅读）

这一轮把复审发现的问题和“去掉网盘、只留局域网”的决定全部落实完了，重点改了这几件事：

1. **彻底去掉了网盘功能，只留局域网连接**：同步和备份页面里，原来隐藏的坚果云、群晖、Nextcloud、自定义网盘和备用通道模板及开关全部删掉了，界面上再也不会出现任何网盘或云端字样；现在打开同步页就是一目了然的局域网直连、扫码配对和“我的其他设备”，用“连同一 Wi-Fi”“连接码”等大白话说明，之前复审提到的“显示坚果云却提交旧网址”问题也连根消除。
2. **修好了挑图撤回和相册“全选当天”的漏洞**：
   - 以前相册里遇到没有拍照日期的老照片，点“全选当天”会误把不同日期的照片全选上；现在会正确归并到真实拍摄日期，不会连累其他天数的照片。
   - 以前在双人默契挑图里点“撤回上一张”，画面回退了但后台旧票还留着，而且划完最后一张、或者在揭晓结果页时按钮就没了；现在撤回会真把那一票清掉重新挑，哪怕挑完最后一张进入等待页或结果页也能随时按“撤回上一张”反悔。
   - 以前在“今日快扫”里用手指在网格上一划连选多张照片，选完不能撤回；现在整段连划前也会先记一份历史，点一下“撤回上一步”就能整段退回。
3. **补齐独立分享、好点的大按钮和隐私提示**：
   - 看图右上角 `···` 菜单第一排新增“分享”大图标，直接调起系统原生分享；在相册多选里点“分享”也会优先走系统多图/单图分享（未落盘本机的云端占位才引导做明信片或拼图）。
   - 把小按钮（看图改短句、窄屏设置里的备份跳转按钮等）点击范围扩大到好按的标准（不小于 44dp），不会再总点偏。
   - 在极窄的小屏手机上，拾光页 6 个功能入口不用上下翻就能直接点到全套；设置顶部快捷区也让手机端与平板端规则清晰一致。
   - 全部“暂无照片/没有搜索结果”的空页面都真正挂上了“仅存本机/双人加密”隐私小标，移除设备弹窗也换成了统一的左右双按钮排版。
4. **修复了互跳叠页面和相册页被邀请打架的问题**：
   - 纪念日清单和恋爱里程碑两条线来回跳转时不会再一层层叠出重复页面，点返回就能一次回到上一页。
   - 停留在相册页时收到伴侣的同屏邀请，现在同样听顶部统一状态栏的调度，不会跟导图进度条或轻提示叠在一起。
5. **超长代码文件全部拆小（方便维护，不影响功能）**：把原来上千上万行的 7 份核心超长代码（含空间中心、大图页、同步库、合并引擎、相册桥接以及安卓端 2 份核心代码）全部拆分成 64 份结构清晰的小文件，每份均控制在 1500 行以内。

---

## 二、整改、去网盘与拆解明细（对照复审报告 `D:\Temp\M3-review-3fb715fd8bf3.md`）

### 1. 主人决策：砍掉网盘，只保留局域网（同步消除 P1 #1）
- 从 `lib/pages/couple_sync_center_page.dart`、`lib/pages/couple_sync/couple_sync_dialogs.dart` 与 `lib/main.dart` 移除全部网盘/云端 UI 预设（坚果云、群晖、Nextcloud、自定义网盘）及备用通道文案，删除 `lib/pages/couple_sync/couple_sync_standby_channels.dart`。
- 用户可见界面仅保留局域网直连、扫码配对与多设备管理，消除 `P1 #1`（显示坚果云却提交旧地址）；同步中心 `lib/pages/` 与 `lib/widgets/` 检索 `坚果云|群晖|Nextcloud|自定义网盘|备用通道|云端同步|云盘` 命中为 **0**。

### 2. 其余 `P1` 必改项（`#2 ~ #3`）
- **P1 #2（空日期跨天全选）**：`lib/pages/album_page.dart` 中 `_selectAllForCurrentDay` 统一调用 `AlbumDayChapterBuilder.resolvePhotoSelectionDateKey` 回退真实拍摄日期再筛选当天照片，不再将缺失日期字符串的照片跨越全选。
- **P1 #3（挑图撤回失效、末张/报告无撤回）**：`lib/pages/couple_match_triage_page.dart` 与同步存储链路接入 `retractCoTriageVote` 真正撤回已提交票数并维护 `_revisitPhotoIds`；等待伴侣表态与揭晓结果报告卡片同样保留 `match_triage_undo_btn`。针对揭晓报告在 1280×800 横屏平板下因独占一行导致底部按钮被挤出可视区的问题，改为 `scoreLabel` 与 `TriageUndoPillButton` 同置居中 `Wrap`（消除多余纵向高度增量，恢复 `triage_trash_eliminated_btn` 可见且可点）。

### 3. `P2` 全部整改项（`#4 ~ #12`）
- **P2 #4（今日快扫拖选未入撤回栈）**：`lib/pages/today_capture_scan_page.dart` 在单次网格连续拖选开始前压入选择快照，支持 `today_scan_undo_btn` 整段撤回。
- **P2 #5（看图页与相册独立分享）**：`lib/pages/viewer/viewer_more_menu_builder.dart` 顶排首项提供 `viewer_quick_share_btn`（`shareSinglePhoto` 调用 `MediaImportService.instance.shareFile`），`lib/pages/album_page.dart` `_shareSelectedPhotos` 直接调用系统单图/多图分享接口。
- **P2 #6（真实空态隐私小标与统一弹窗按钮）**：在业务页面调用 `GalleryEmptyState` 时按本地/已同步状态接入 `privacyBadgeLabel`，关键确认弹窗采用 `GalleryModalActionRow`。
- **P2 #7（点按热区 `>= 44dp`）**：调整 `lib/widgets/liquid_pullout_menu.dart` 及 `lib/widgets/settings/settings_quick_hub.dart`（`ConstrainedBox(minWidth: 44, minHeight: 44)`），确保小按钮满足无障碍最小热区。
- **P2 #8（320×568 小屏 6 入口首屏全可达）**：调整 `lib/pages/home/home_moments_tab.dart` 紧凑栅格行高与排版，验证 320×568 与 390×844 下无需滚动即可点击全部 6 个入口且零溢出。
- **P2 #9（纪念日 ↔ 里程碑互跳不叠栈）**：在 `lib/pages/home_shell_page.dart`、`lib/pages/love_milestones_page.dart` 与 `lib/widgets/couple_anniversary_sheet.dart` 防止从原页抽屉二次 push 相同里程碑页。
- **P2 #10（相册页同屏邀请接入顶部单一仲裁）**：`lib/pages/home_shell_page.dart` 与 `lib/widgets/couple_presence_bouncy_pill.dart` 对接 `TopDynamicStatusCoordinator.canShowCoViewInvite`，防止相册页邀请胶囊与顶部轻提示/导图进度条并显打架。
- **P2 #11（设置快捷入口设备定位清晰一致）**：明确 `settings_clock_album_tile` 在有对应回调时展示并保持手机/平板适配稳定。
- **P2 #12 / `A-02`（7 组巨型文件全部拆至 `<= 1500` 行）**：实测最新行数（共 **64** 个文件，全局最大 **1498** 行，超 1500 行数为 **0**）：

| 拆分模块 | 文件数 | 最大文件与行数 | 是否达标（`<= 1500`） |
| :--- | :---: | :--- | :---: |
| `couple_space_hub`（页面 + `couple_space_hub/*.dart`） | 8 | `couple_space_hub_part_02.dart`（1162 行） | 是 |
| `photo_viewer`（页面 + `photo_viewer/*.dart` + `viewer/*.dart`） | 12 | `viewer_postcard_back.dart`（1498 行） | 是 |
| `couple_space_store`（入口 + `space_store/*.dart`） | 13 | `couple_space_store_part_05.dart`（1143 行） | 是 |
| `couple_sync_merge_engine`（入口 + `merge_engine/*.dart`） | 8 | `couple_sync_merge_engine_part_03.dart`（1153 行） | 是 |
| `couple_library_bridge`（入口 + `library_bridge/*.dart`） | 8 | `couple_library_bridge_part_01.dart`（1119 行） | 是 |
| `LanSyncServerController`（`LanSync*.kt`） | 8 | `LanSyncProtocolCodec.kt`（1147 行） | 是 |
| `CoupleSyncChannelController`（`CoupleSyncChannel*.kt`） | 7 | `CoupleSyncChannelDbAndMediaExt.kt`（1064 行） | 是 |

---

## 三、全量门禁与桌面 Release APK 交付实测记录

以下门禁均在最终代码定稿后（最后一次 Dart 编辑在 `lib/pages/couple_match_triage_page.dart`；Kotlin 代码在前述 3 套原生通信脚本之后零修改）串行实测通过：

| 门禁 / 验证项 | 执行方式摘要 | 实测结果 |
| :--- | :--- | :--- |
| 静态分析 | `D:\Android\Flutter\bin\flutter.bat analyze --no-pub` | **0 issues**（`No issues found!`） |
| 工程红线与去网盘扫描 | `batch_search`（`lib/`） | `package:flutter/material\.dart` **0 命中**；`shrinkWrap:\s*true` **实际代码 0 命中**（仅 `lib/widgets/lazy_layout_helpers.dart` L6、L65 注释）；`lib/pages/` 与 `lib/widgets/` 可见网盘文案 **0 命中** |
| 双人管理 UI + M3 专项 | `flutter test --no-pub -r compact test/v11_couple_co_management_ui_test.dart test/v12_m3_ux_simplification_test.dart` | **23 / 23 PASSED**（0 失败） |
| 7 套指定定向回归 | `flutter test --no-pub -j 2 -r compact`（`v12_m2`, `v11_9`, `v5_postcard_export`, `v72`, `v62`, `v10_viewer_theater_and_craft`, `v11_6`） | **102 / 102 PASSED**（0 失败，34s） |
| 全量 Flutter 测试 | `flutter test --no-pub -j 2 -r compact` | **1050 / 1050 PASSED**（0 失败 0 跳过，2m36s） |
| 原生 PS1 #1~#3（Kotlin 定稿后实测） | `native_v11_core_test.ps1` / `native_v11_r1_couple_sync_test.ps1` / `native_v11_transport_test.ps1` | **64 / 64**、**54 / 54**、**89 / 89 PASS**（均 exit 0） |
| 原生 PS1 #4~#6（本轮最后串行实测） | `native_motion_parser_test.ps1` / `native_backup_archive_test.ps1` / `native_v70_vault_and_tx_test.ps1` | **29 / 29**、**14 / 14**、**454 / 454 PASS**（均 exit 0；6 套合计 **704 / 704**） |
| Android 离线 Gradle | `.\gradlew.bat :app:testDebugUnitTest :app:processReleaseMainManifest :app:processDebugMainManifest --rerun-tasks --no-daemon --offline "-Pkotlin.incremental=false" "-Dkotlin.compiler.execution.strategy=in-process"` | **BUILD SUCCESSFUL**（1m 1s，65 tasks）；`M1NativeGateTest` **13/13** + `M2PerformanceGateTest` **3/3** = **16 / 16 PASSED**；Release/Debug 合并 Manifest 均为 `12.0.0`（`3203`）、`allowBackup=false`、`usesCleartextTraffic=false`、17 项权限一致、0 `FOREGROUND_SERVICE` |
| 离线 Release APK 构建 | `$env:WITHYOU_ALLOW_DEBUG_SIGNED_RELEASE='true'; .\gradlew.bat :app:assembleRelease --no-daemon --offline "-Pkotlin.incremental=false" "-Dkotlin.compiler.execution.strategy=in-process" "-Psplit-per-abi=true" "-Ptarget-platform=android-arm64" "-Ptarget=lib/main.dart" "-Ptree-shake-icons=true" "-PallowDebugSignedRelease=true"` | **BUILD SUCCESSFUL**（3m 6s，141 tasks） |

### 桌面 Release APK 交付信息与核验
- **构建产物原路径**：`D:\Codexapp\.wt\feat-v12.0\build\app\outputs\flutter-apk\app-arm64-v8a-release.apk`
- **桌面交付完整路径**：`C:\Users\momo\Desktop\12.0\与你同框_V12.0_M3_20261212_1759_体验重构与纯局域网版.apk`
- **精确大小**：`28,776,517` 字节（`27.44 MB`）
- **SHA-256**：`04E1137021740CE2159483A3F6A9E55B71C06772E363DBE67DC012DC1E4F7A98`（源产物与桌面副本字节及哈希对比 `MATCH=True`）
- **`aapt2 dump badging`**：`package: name='com.withyou.couple_photo_prototype' versionCode='5203' versionName='12.0.0'`、`compileSdkVersion='36'`、`targetSdkVersion='36'`、`application-label:'与你同框'`、`native-code: 'arm64-v8a'`
- **`apksigner verify`**：通过（QA Debug 签名 `C=US, O=Android, CN=Android Debug`，证书 SHA-256：`e14220148dfa1909a24075d5fd55865c742d001785484588062b83d0ce11355a`）
- **工作区与桌面保护核查**：
  - `D:\Codexapp\.wt\feat-v12.0\pubspec.yaml`：`version: 12.0.0+3203` 保持未改；
  - `D:\Codexapp\couple_photo_prototype`：本任务未对该目录做任何改动；
  - `C:\Users\momo\Desktop\12.0\`：原有历史安装包 `WithYou-V12.0.0-M1-5202-arm64-test.apk`、`与你同框_V12.0_M2_5203_120Hz流畅度与内存省电优化测试包.apk` 均完好保留，桌面无多余文档。

---

## 四、剩余风险与真机待验证项

- 本阶段均在离线测试、Gradle 单测及本地 APK 校验下完成，尚未执行真机实装运行验证（包括：真机异形屏手势区安全点按、两台手机真实 Wi-Fi 局域网扫描/配对与大批量传图并发压测、万图时间流 120Hz 滑屏帧率与内存峰值、真机陀螺仪耗电与系统分享面板拉起体验）。
- 底层少量仅限测试注入用的可选接口名（如 `onConnectWebDav` 等）尚未做破坏性重命名清理，UI 层及生产入口 `lib/main.dart` 已彻底不暴露或实例化任何网盘路径。
- `feat/v12.0` 工作树尚未提交 Git commit，正式发布前建议按模块做一次提交整理并用正式发布证书签名构建。
