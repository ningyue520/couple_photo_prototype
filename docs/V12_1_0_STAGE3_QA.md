# 与你同框 V12.1 第三阶段联调验收记录

2026-12-13 · feat/v12.0 · D:\Codexapp\.wt\feat-v12.0 · 12.1.0+3211 · arm64 5211。基线 ed1d365，实况 03d9610，纸条匣 4ce6e6f，联调 d659602。只做 C-07、C-06、C-09。已更新项目 MEMORY.md。保留两份原有未跟踪规划文档，未改原源码目录、系统设置或生产签名，未推送或外发。

## 第三阶段更新了什么

共享实况照片时，伴侣手机先从原图找出小视频和原声。原图里没有视频时，再从这台手机单独补传。视频补不上仍能看照片。工坊的「传情纸条匣」能回看 TA 以前寄来的照片、时间和短笺，点开就是背面，可以再选一张共享照片回寄。照片隐藏、删除或移入暗室后，纸条匣也会把它收起来。

两台手机一起看照片时，主控方上滑翻面，另一台也能翻到同一张照片的背面。播放已同步的留声，两边能一起听。挨得近有回声时，点一台的伴音开关即可让它只显示声波。本机静音只记这次同屏。

## 联调包与二进制冒烟

- 桌面文件 `C:\Users\momo\Desktop\12.0\与你同框_12.1版_第三阶段联调包_共享实况有声同步与同屏共赏及传情纸条匣_版本12.1.0_构建号3211_20261213.apk`
- 源包 `D:\Codexapp\.wt\feat-v12.0\build\app\outputs\apk\qaRelease\app-arm64-v8a-qaRelease.apk`
- 版本 12.1.0+3211，arm64-v8a split versionCode 5211。包名 com.withyou.couple_photo_prototype，minSdk 24，targetSdk 36。直接交付 R8 qaRelease 原包，25,480,078 B，距 26,000,000 B 上限还余 519,922 B。
- 源包和桌面副本 SHA-256 均为 `e98f475b5e713105707477458115ac8cbf72b78098a7061389d6d755a75404b8`，逐字节复核一致。签名 APK Signature Scheme v2，沿用 QA 证书，SHA-256 指纹 `e14220148dfa1909a24075d5fd55865c742d001785484588062b83d0ce11355a`。
- G-6 在 android 目录离线执行 :app:assembleQaRelease，arm64 split、tree-shake-icons、obfuscate、tier1a_contours 和 build/stage3/symbols。构建耗时 2 分 22 秒。源包与桌面副本分别运行 scripts/verify_v12_release.ps1，build/stage3/verify.log 与 desktop.log 完全一致。QA Manifest 和 APK 各 17 项白名单，ZIP 430 项无重名，zipalign、资源与模型 STORED、签名通过。1 个 DEX、5676 个类、57 个保活目标，WorkDatabase_Impl 无参构造在，历史 WebDAV 类 0。
- 追加二进制检查确认 classes.dex 与 libapp.so 同时包含 describeLocalMotion、encryptLocalMotion、resolveSyncedMotion、commitSyncedMotion、muteCoViewVoice，Dart AOT 含 flip_state 与 voice_cue。此项只验证构建产物，实机表现见下方待验项。

## 实现与自审

- C-07 在 lib/services/sync/couple_library_bridge_motion_ext.dart（207 行）处理照片可选字段、权限复查、内嵌优先与独立轨补齐。couple_space_model.dart、couple_sync_protocol.dart、space_store、merge_engine 与 library_bridge 分片同步可选字段，旧照片记录可缺省。原图到达和元数据投影两条时序均触发。AlbumLibraryStore 只更新匹配的同步照片，刷新实况集合，OfflineVisionService 按照片更新检索索引。
- Android 复用 MotionPhotoParser.kt（1461 行），覆盖 JPEG/HEIC、XMP 和尾挂视频等现有探测。CoupleSyncChannelMotionExt.kt（89 行）先解包本机同步原图，落到私有 sync_blobs/<空间摘要>/motion/<照片摘要>.motion.mp4。保留时长、原声标志、宽高和旋转信息。MotionVideoPlayerController.kt（548 行）限定新路径，复用已有播放服务。独立轨仅允许公开 user_photos 直接子文件，必须匹配活跃共享记录。传输前后重新核对空间、相册层级、隐藏、删除和来源，不能从接收密文缓存绕过授权。
- 独立 motion / motion_video 层以 32 MiB 明文为限，单独预留 1 MiB 密文开销。用 64 B 内 ftyp、品牌、可播放性、WYSF 流式 AEAD 和 SHA-256 校验，复用 sync_staging 分片与接收侧断点。小于一片时按真实大小声明分片宽度。原图优先，单轨出错不破坏原图。可用 WITHYOU_MOTION_SYNC=false 构建关闭独立轨，保留内嵌解析。换机预检补齐后等待关联任务、刷新库，BackupArchiveEngine.kt 将伴生轨映射为可迁移的 user_photos 文件，保留原图及伴生轨。
- C-06 用既有交换日记标记按伴侣、共享层和当前可见库筛选，历史倒序且不另存图片。在 widget_studio_sheet.dart（1158 行）挂 widget_delivery_history_section.dart（100 行），直达指定纸条背面。viewer_delivery_postmark_card.dart（290 行）与 viewer_more_menu_builder.dart 共用投递入口，回投先选共享照片再写最多 15 字纸条。rituals_store.dart 复用桌面隐藏集合。双人交换明信片和普通明信片分别接线，双人标题留出返回按钮空间。
- C-09 使用 lan_coview_back_cue_codec.dart（89 行）在已有加密同屏信封中传 flip_state（兼容 flip_face）和 voice_cue。沿用密文指纹、信令 ID 防重、相对时钟基线，附加 2400 ms 时效。只响应已认证主控、同会话同相册、当前可见同一照片。传留声条目 ID 的摘要，接收端只匹配本机共享交换日记。photo_viewer_back_cues.dart（227 行）走统一翻面和陀螺仪生命周期。co_view_voice_sync_bar.dart（92 行）与 couple_co_view_overlay.dart（1081 行）接入伴音开关、声波和主控暂停继续。VoiceNoteController.kt 控制当前非暗室播放器音量，不改系统音量。

## 自动化验收证据

| 检查 | 实测 |
|---|---|
| A-02 | scripts/verify_v12_release.ps1 自动检查 71 文件。viewer_postcard_back.dart 按 Git 基线实际 1552 行，规划记载 1498 行。抽出 viewer_recording_strip.dart 226 行后主文件 1335 行，C-09 仅加 3 行，最终 1338 行，拆分集合最大 1338。 |
| 分片行数 | library_bridge 8 份最大 1204，space_store 13 份最大 1203，merge_engine 7 份最大 1214。CoupleSyncChannel 系列 8 份最大 1160，Spec 703，Controller 761，DbAndMediaExt 1160。 |
| G-1 | flutter analyze --no-pub 0 问题。实际 material.dart 导入 0，shrinkWrap true、禁用导航/提示/临时目录和 UI 网盘词均 0。测试中的 7 处 material.dart 字符串是禁用检查和说明，唯一底层弹层调用在统一 gallery_modal_sheet.dart。 |
| G-2/G-3 | 17 个 M5 历史文件加 6 个 V12.1 文件，共 23 文件 259/259。全量 flutter test --no-pub -j 2 -r compact 为 1117/1117，失败、跳过均为 0。日志 build/s3finaltarget.log 和 build/s3finalfull.log。 |
| G-4 | PowerShell 原生六套串行 722/722。v11_core 63，v11_r1_couple_sync 51，v11_transport 98，motion_parser 30，backup_archive 26，v70_vault_and_tx 454。 |
| G-5 | 离线 Gradle :app:testDebugUnitTest 28/28，失败、错误、跳过各 0。Debug/Release 合并 Manifest 各 17 项白名单，版本均 3211。 |

- 本地日志位于工作树 build/，未提交编译产物。s3motion_parser.log 保留原有 29 项，新增指定目录提取、音轨和原始字节一致。s3backup_archive.log 新增共享原图与动态轨一同转换。build/app/test-results/testDebugUnitTest/TEST-com.withyou.couple_photo_prototype.StageThreeMotionTest.xml 三例覆盖伪造魔数和品牌、超过 32 MiB、私密与嵌套目录、认证往返和篡改拒绝。
- s3motion.log 的 5 项覆盖旧记录、嵌入、独立、失败及私享。s3x.log 中原图与 motion 各 24 MiB，模拟接收端销毁重建后仅发 9–15 号分片，SHA-256 均为 cd02b02a6b19e0c10dcc9203daae0f981d53e02570c457af704eedd8b6abbdcb，另测 64000 B 单片。测试以本地通道模拟设备，未杀真机进程。
- test/v12_1_stage3_delivery_test.dart 实际回投写入日记，三张可见、一张暗室路径被拒，隐藏和移入暗室后各一次 pump 即消失。test/v12_1_stage3_coview_test.dart 实测 0→1→0、重放无新增、退页总监听与取消各 3 次，主控与跟随端双向角色、无回声转发、陌生留声拒绝、150 ms 起播位置、静音声波、暂停和停止。150 ms 是用例起播位置，不代表真机同步延迟。build/s3_delivery.png、s3_coview.png 为宿主 Flutter 测试布局预览，测试照片为占位数据。

## 仍需真机核对

本轮为本机自审和自动化测试。未做独立审查签收，未用两台 Android 真机测网络、编解码、音画延迟、首次安装或覆盖升级。OEM 矩阵使用样本与模拟媒体探测，不能代表全部 Android 14–16 相机版本、HEVC 解码器、竖拍方向和原声。旧端可看原图，独立轨需新版两端，省流模式需先打开原图，纯元数据模式不自动补视频。断点依赖同一份密文及缓存仍在，换密文或缓存清理后从头传。原生文件加解密和网络分片为流式，既有平台通道交接仍会持有完整密文，低内存机需压测。超长存量文件仅做必要接线，未扩大重构，lan_realtime_transport.dart 6294→6315，BackupArchiveEngine.kt 3580→3598，VoiceNoteController.kt 1406→1424。

## 可选双机早验

1. 两机均装 5211 测试包并配对，连同一 Wi-Fi 或热点，选择 Wi-Fi 全量镜像。建议不同品牌互换发送方向。
2. A 向共享相册加入带原声的横拍和竖拍实况照，B 等原图到齐，看 LIVE 标记，长按检查画面、方向与声音，再查搜索「实况」和「拾光 → 实况瞬间」。有独立伴生轨样本时再测一次。
3. A 逐张投递三张共享照和不同短笺。B 在「拾光 → 桌面杂志小组件 → 传情纸条匣」回看，点条目后选图回投。隐藏或移走一张确认从纸条匣消失。
4. 打开同一张带已同步留声的共享照片。A 发起同屏，B 加入。A 上滑翻面、播放、暂停、继续，B 应跟着翻面并共听。B 点本机静音，确认只剩 A 出声、B 仍有声波，再恢复、翻回正面并退出。真机延迟目标小于 150 ms，需另行测量。

## A-02 行数核验单

<details>
<summary>71 个受检文件，按实际物理行数统计</summary>

| 文件 | 行数 | 上限 |
|---|---:|---:|
| android/app/src/main/kotlin/com/withyou/couple_photo_prototype/CoupleSyncChannelController.kt | 761 | 1300 |
| android/app/src/main/kotlin/com/withyou/couple_photo_prototype/CoupleSyncChannelCryptoExt.kt | 981 | 1300 |
| android/app/src/main/kotlin/com/withyou/couple_photo_prototype/CoupleSyncChannelDbAndMediaExt.kt | 1160 | 1300 |
| android/app/src/main/kotlin/com/withyou/couple_photo_prototype/CoupleSyncChannelEventsExt.kt | 219 | 1300 |
| android/app/src/main/kotlin/com/withyou/couple_photo_prototype/CoupleSyncChannelLanExt.kt | 743 | 1300 |
| android/app/src/main/kotlin/com/withyou/couple_photo_prototype/CoupleSyncChannelMotionExt.kt | 89 | 1300 |
| android/app/src/main/kotlin/com/withyou/couple_photo_prototype/CoupleSyncChannelSecurityExt.kt | 547 | 1300 |
| android/app/src/main/kotlin/com/withyou/couple_photo_prototype/CoupleSyncChannelSpec.kt | 703 | 1300 |
| lib/pages/couple_hub/couple_hub_sheets.dart | 1029 | 1500 |
| lib/pages/couple_space_hub/couple_space_hub_part_01.dart | 1148 | 1500 |
| lib/pages/couple_space_hub/couple_space_hub_part_02.dart | 1204 | 1500 |
| lib/pages/couple_space_hub/couple_space_hub_part_03.dart | 1043 | 1500 |
| lib/pages/couple_space_hub/couple_space_hub_part_04.dart | 1144 | 1500 |
| lib/pages/couple_space_hub/couple_space_hub_part_05.dart | 905 | 1500 |
| lib/pages/couple_space_hub/couple_space_hub_part_06.dart | 1089 | 1500 |
| lib/pages/couple_space_hub/couple_space_hub_part_07.dart | 731 | 1500 |
| lib/pages/couple_sync/couple_sync_dialogs.dart | 349 | 1500 |
| lib/pages/photo_viewer/photo_viewer_back_cues.dart | 227 | 1500 |
| lib/pages/photo_viewer/photo_viewer_models_part.dart | 173 | 1500 |
| lib/pages/photo_viewer/photo_viewer_part_01.dart | 1182 | 1500 |
| lib/pages/photo_viewer/photo_viewer_part_02.dart | 1167 | 1500 |
| lib/pages/photo_viewer/photo_viewer_part_03.dart | 597 | 1500 |
| lib/pages/photo_viewer/photo_viewer_part_04.dart | 1085 | 1500 |
| lib/pages/photo_viewer/photo_viewer_part_05.dart | 911 | 1500 |
| lib/pages/photo_viewer/photo_viewer_part_06.dart | 1040 | 1500 |
| lib/pages/photo_viewer_page.dart | 919 | 1500 |
| lib/pages/viewer/viewer_delivery_postmark_card.dart | 290 | 1500 |
| lib/pages/viewer/viewer_display_controller.dart | 487 | 1500 |
| lib/pages/viewer/viewer_more_menu_builder.dart | 423 | 1500 |
| lib/pages/viewer/viewer_overlay_chrome.dart | 1243 | 1500 |
| lib/pages/viewer/viewer_postcard_back.dart | 1338 | 1400 |
| lib/pages/viewer/viewer_recording_strip.dart | 226 | 1500 |
| lib/services/sync/couple_library_bridge.dart | 515 | 1500 |
| lib/services/sync/couple_library_bridge_motion_ext.dart | 207 | 1500 |
| lib/services/sync/couple_space_store.dart | 1169 | 1500 |
| lib/services/sync/couple_sync_merge_engine.dart | 671 | 1500 |
| lib/services/sync/lan_coview_back_cue_codec.dart | 89 | 1500 |
| lib/services/sync/library_bridge/couple_library_bridge_part_01.dart | 1121 | 1500 |
| lib/services/sync/library_bridge/couple_library_bridge_part_02.dart | 1183 | 1500 |
| lib/services/sync/library_bridge/couple_library_bridge_part_03.dart | 808 | 1500 |
| lib/services/sync/library_bridge/couple_library_bridge_part_04.dart | 1189 | 1500 |
| lib/services/sync/library_bridge/couple_library_bridge_part_05.dart | 1039 | 1500 |
| lib/services/sync/library_bridge/couple_library_bridge_part_06.dart | 1204 | 1500 |
| lib/services/sync/library_bridge/couple_library_bridge_part_07.dart | 163 | 1500 |
| lib/services/sync/library_bridge/couple_library_bridge_part_08.dart | 222 | 1500 |
| lib/services/sync/merge_engine/couple_sync_merge_engine_models_part.dart | 712 | 1500 |
| lib/services/sync/merge_engine/couple_sync_merge_engine_part_01.dart | 1165 | 1500 |
| lib/services/sync/merge_engine/couple_sync_merge_engine_part_02.dart | 969 | 1500 |
| lib/services/sync/merge_engine/couple_sync_merge_engine_part_03.dart | 1208 | 1500 |
| lib/services/sync/merge_engine/couple_sync_merge_engine_part_04.dart | 1195 | 1500 |
| lib/services/sync/merge_engine/couple_sync_merge_engine_part_05.dart | 1214 | 1500 |
| lib/services/sync/merge_engine/couple_sync_merge_engine_part_06.dart | 658 | 1500 |
| lib/services/sync/space_store/couple_space_store_models_part.dart | 766 | 1500 |
| lib/services/sync/space_store/couple_space_store_part_01.dart | 603 | 1500 |
| lib/services/sync/space_store/couple_space_store_part_02.dart | 1161 | 1500 |
| lib/services/sync/space_store/couple_space_store_part_03.dart | 603 | 1500 |
| lib/services/sync/space_store/couple_space_store_part_04.dart | 1168 | 1500 |
| lib/services/sync/space_store/couple_space_store_part_05.dart | 1203 | 1500 |
| lib/services/sync/space_store/couple_space_store_part_06.dart | 714 | 1500 |
| lib/services/sync/space_store/couple_space_store_part_07.dart | 921 | 1500 |
| lib/services/sync/space_store/couple_space_store_part_08.dart | 1141 | 1500 |
| lib/services/sync/space_store/couple_space_store_part_09.dart | 1168 | 1500 |
| lib/services/sync/space_store/couple_space_store_part_10.dart | 1011 | 1500 |
| lib/services/sync/space_store/couple_space_store_part_11.dart | 553 | 1500 |
| lib/services/sync/space_store/couple_space_store_part_12.dart | 82 | 1500 |
| lib/widgets/co_view_voice_sync_bar.dart | 92 | 1500 |
| lib/widgets/couple_co_view_overlay.dart | 1081 | 1500 |
| lib/widgets/settings/settings_backup_dialogs.dart | 466 | 1500 |
| lib/widgets/settings/settings_lan_migration_sheet.dart | 237 | 1500 |
| lib/widgets/widget_delivery_history_section.dart | 100 | 1500 |
| lib/widgets/widget_studio_sheet.dart | 1158 | 1500 |

</details>
