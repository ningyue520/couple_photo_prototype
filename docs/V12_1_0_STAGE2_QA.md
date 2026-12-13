# 与你同框 V12.1 第二阶段验收记录

2026-12-13 · feat/v12.0 · 3eaf098 → 446eb53 → 5da46af · 12.1.0+3210 保持不变。只做 C-02 和 C-04，在 D:\Codexapp\.wt\feat-v12.0 本地开发及自审，未打 APK、未操作桌面交付目录或原源码目录。已更新项目 MEMORY.md。原有两份未跟踪规划文档未纳入提交。

## 第二阶段更新了什么

大图传到一半，接收手机的应用退出后，重新连上时会检查上次收到的内容。只要还是同一份密文，就能从最后一块完整数据接着传，队列里可以看见省下了多少。旧版手机不支持这项检查时会从头传。

面对面换机现在先列出相册、原图、实况、留声、暗室和本机待传大小。有些伴侣照片只有缩略图时，先告诉你缺几张，连上伴侣的手机就能一键拉齐，复查通过后再生成换机码。新版两端能看到已传项数、百分比、速度和预估剩余时间。换机时保持亮屏，完成、失败或取消后释放常亮。旧发送端不提供总量时显示实际已收数据量与速度。

## 实现与边界

- lib/services/sync/lan_persistent_resume_store.dart（73 行）与 lan_realtime_transport.dart 复用 blob_resume_query/reply。以空间、对端、密文摘要与分片规格构造作用域，按原图哈希及层级隔离。生产 live 工厂启用，LanPersistentResumeStore.enabled 可回退。无规格的历史帧保留旧接收路径。限制待处理帧和编码数据量。新请求仍重新核查来源授权。
- Android cacheDir/sync_staging 只保留密文 .part 与逐片 SHA-256 索引 .idx。追加顺序为先同步数据再同步索引，恢复时逐片验摘要并截断半写尾部。冷启动和写入前执行 24 小时过期及 128 MiB 总量清理。只接收生成的文件标识，检查 canonicalFile 和 lstat，最终复用 resolveAuthorizedSyncStagingSourceFile。整包摘要通过才交给原有解密落盘流程，失败清理暂存并可触发一次重新请求。
- lib/services/sync/library_bridge/couple_library_bridge_part_01、02、04、07、08.dart 连接进度、重试、原图磁盘复核与生命周期。sync_transfer_queue_models.dart 和 lib/widgets/sync_transfer_queue_sheet.dart 显示续传 MB。
- lib/services/sync/couple_library_bridge.dart、lib/services/backup_archive_service.dart、lib/pages/home_shell_page.dart 与 lib/widgets/gallery_settings_sheet.dart 接入预检、串行拉齐、复查及取消。新面板 lib/widgets/settings/settings_lan_migration_sheet.dart（237 行）从 settings_backup_dialogs.dart 接手换机码与倒计时。lib/services/wakelock_service.dart 复用现有窗口标志，引用计数、finally 和 dispose 幂等释放。
- 原生预检复用相册与仪式记录的原图路径转换，展示缺口并在监听前再拦截。沿用 wym1 及 WYE1，首个 ZIP 载荷条目的可选 extra 字段携带总量。按未压缩有效载荷计数，不含清单和加密开销。两端用 elapsedRealtime 每 200 ms 最多更新一次，结束强制刷新。原有校验、原子恢复和回执继续生效。
- 自审修复了超过普通 256 MiB 缓存时拉齐新图可能淘汰先前原图的问题。仅换机所需原图临时豁免自动淘汰，退出后恢复普通预算，显式删除仍有效。测试夹具补入新源文件及系统接口模拟，未删减旧断言。

## Kotlin 行数

按协调者确认范围，全部 CoupleSyncChannel*.kt 和本轮新增 Kotlin 均 ≤1300。Controller 759、Spec 691、DbAndMediaExt 1156、CryptoExt 981、EventsExt 219、LanExt 743、SecurityExt 547。新增 SyncStagingPool.kt 117、LanMigrationProgress.kt 118、StageTwoStagingTest.kt 108。LanDeviceMigration.kt 183。超限存量仅接线，BackupArchiveEngine.kt 3559 → 3580，BackupArchiveController.kt 2035 → 2066。其余历史大文件未拆分。

## 最终门禁

| 门禁 | 结果 | 本机记录 |
|---|---|---|
| flutter analyze --no-pub | 0 问题 | build/s2an |
| M5 的 17 套、Stage 1 和本轮两套 | 20 套 250 通过，退出 0 | build/s2dir |
| flutter test --no-pub -j 2 -r compact | 1108 通过，0 失败、0 跳过，退出 0 | build/s2full |
| 六套原生 PowerShell 串行 | v11_core 63、v11_r1_couple_sync 51、v11_transport 98、motion_parser 29、backup_archive 25、v70_vault_and_tx 454，共 720，全部退出 0 | build/s2*.log |
| 离线 Gradle :app:testDebugUnitTest :app:processDebugMainManifest :app:processReleaseMainManifest | BUILD SUCCESSFUL，JUnit 25 通过、0 失败、0 跳过 | build/s2grad 和 build/app/test-results/testDebugUnitTest |
| scripts/verify_v12_release.ps1 -ManifestsOnly | Debug、Release 各 17 项，备份关闭、明文流量关闭、无前台服务及所查遥测 | 两份合并清单实检 |

实际 material.dart 导入、生产代码禁用 API、UI 网盘文案命中均为 0。历史断言中含 7 处 material.dart 字面量。39 个 *_part_*.dart 最大 1214 行。预检面板在 340×580 的 1.5 倍字及 390×844 常规字下另做 Flutter 预览，提示和按钮可见。测试预览用本机微软雅黑替代测试字体，未修改产品字体。定向、专项和全量数字有重叠。

## 关键自动化证据

1. test/v12_1_stage2_resume_test.dart 通过真实两端 Transport 与模拟原生磁盘通道传输 24 MiB。第 9 片后销毁接收 Transport，重建后仅发送零基索引 [9, 10, 11, 12, 13, 14, 15]，密文 SHA-256 为 cd02b02a6b19e0c10dcc9203daae0f981d53e02570c457af704eedd8b6abbdcb。模拟旧端不应答探测时从 0 开始并完整重组。
2. StageTwoStagingTest.restartAfterNinePartsAndAuthenticateOriginal 使用真实文件池及 AES-GCM。24 MiB 原图加密为 16 片，9 片后插入半写尾巴并重建池，续传 7 片，解密落盘。原图与回读 SHA-256 均为 364f852342e300a008eea2ab83c88a2004ba481ef8e59d5deb4f7d3c67da59c6。另覆盖篡改回退、路径穿越、暗室标记、注入链接判定、过期、配额、LRU、整包失败清理及 200 ms 节流。
3. test/v12_1_stage2_migration_test.dart 七项通过。缺图时无生成码按钮，一键拉齐后再次预检通过才可生成。另以真实配对 Store 和 Bridge、模拟 LAN 下载及原生落盘确认去重、original 层级、原图摘要校验参数。成功、异常、取消分别断言 wakelockActive=false 且 enable/disable 各一次，重叠作用域不提前释放。
4. test/native_backup_archive_test.ps1 实测缺原图、补图后复检、流式发送接收字节与文件数一致，旧归档兼容、断流及错误摘要拦截仍通过。test/native_v11_r1_couple_sync_test.ps1 第 19、20 项证明超预算原图保护和释放后重新执行淘汰。

## 限制

本轮是开发者自审与本地自动回归。未委派其他模型独立复验，未在 Android 设备实际强杀、跨版本双机联网、测试真机常亮或测吞吐。Windows 创建真实符号链接返回 1314，未改系统权限，链接分支用注入判定验证。系统清缓存、过期、淘汰或发送方重新加密后会从零传。分片期间不堆叠整图列表，最后仍需一次完整密文交接给现有解密接口。大量原图拉齐需有足够本机可用空间。无 APK、无本轮 R8 与签名验收。
