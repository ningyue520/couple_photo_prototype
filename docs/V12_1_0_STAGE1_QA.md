# 与你同框 12.1 第一阶段早鸟包验收记录

2026-12-13 · feat/v12.0 · 构建源码 dd5d797 · 只含 C-03、C-01。自动门禁通过，未连接真机。

## 第一阶段更新了什么

清掉了已经停用的网盘代码，保留局域网传照片和换机。设置、备份、分类等弹窗统一了样式，小屏开大字时也能找到操作按钮。相册会告诉你手机有没有实际跑过识图、最近有没有认出人脸，失败时可以重新扫描。修复了刚打开时屏幕尺寸还没报准导致的首屏裁切问题，实际机型表现待验。

## 主人五分钟早验

1. 第 1 分钟，在装有 M5（5203）的 arm64 测试机上直接覆盖安装 5210，不卸载、不清数据。核对原相册、配对状态及暗室入口。遇到签名冲突就停下并记录提示。
2. 第 2～3 分钟，开启智能识图，导入 10 张新照片，包含清晰正脸、双人照、猫和海边。保持前台，进入「设置 → 存储空间概览 → 展开 5 舱明细」，等扫描结束。看「本机离线智能识图」显示正常、已索引数量增加、最近检出至少 1 张人脸。已索引数是全库累计。零人脸、尚未验证或报错时点「重新扫描」，仍未检出就截图记录机型、系统版本和提示，不能判通过。
3. 第 4～5 分钟，强制停止后从桌面冷启共 5 次，覆盖横竖屏和 1.5 倍字号。观察首屏出现速度、四边、底部操作区，检查黑边、裁切、闪烁和暗室内容闪出。肉眼只能早筛，350 ms 指标需另做真机计时。

## 实现与回归

- bfbcbe4 清退 cloud_sync_transport.dart、webdav_sync_transport.dart、WebDavSyncController.kt、会话存储和对应 R8 keep。CoupleSyncChannelEventsExt.kt 只保留事件职责。同步协议、space_store、library_bridge、设置与历史测试改走局域网。M1NativeGateTest 反查旧实现。旧 HMAC 域字符串用于跨版局域网解绑，旧敏感 seed 仍隔离和清理。
- 3dff5f4 在 lib/widgets/gallery_modal_sheet.dart、gallery_settings_sheet.dart、settings/settings_backup_dialogs.dart、category_manager_sheet.dart 统一弹窗，极矮视口允许滚动。弹窗专项 196 项通过。
- c409657 修复全量测试暴露的旧地址恢复问题。兼容 host/port 与 lanHost/lanPort，校验端口、去重并隔离旧通道游标。同步专项 210 项通过。
- dd5d797 在 OfflineVisionIndexController.kt、MainActivity.kt、lib/services/offline_vision_service.dart、lib/widgets/settings/settings_vision_health_tile.dart 和 gallery_settings_sheet.dart 接入真实推理反馈，区分关闭、暂停、读图、初始化、人脸、场景及通道错误。lib/main.dart 与 lib/widgets/app_responsive_stage.dart 依据布局约束恢复视口。album_library_store.dart 和 couple_space_store.dart 处理回调内最后一个监听器移除后的切片回收。新增 test/v12_1_stage1_health_test.dart，更新 MEMORY.md。冷启相关专项 67 项通过。

| 门禁 | 最终结果 |
|---|---|
| flutter analyze --no-pub | 0 问题 |
| M5 17 套 + Stage 1 定向 | 18 套，242 通过 |
| flutter test --no-pub -j 2 -r compact | 1100 通过，0 失败，0 跳过 |
| 原生 PowerShell 六套串行 | 63 + 49 + 98 + 29 + 22 + 454 = 715 通过 |
| 离线 Gradle :app:testDebugUnitTest | 21 通过 |
| :app:processDebugMainManifest、:app:processReleaseMainManifest、qaRelease、成品 APK | 各 17 项权限与白名单一致，禁备份，无前台服务，未检出门禁列明的遥测组件 |
| scripts/verify_v12_release.ps1 | 原包、优化包、桌面副本通过。1 个 DEX、5671 类，57 个必保类和 WorkDatabase_Impl 无参构造在，WebDavSyncController 为 0。对齐、证书、组件、8 个音频、模型、资源表、基线配置通过 |

各专项与全量有重叠。日志在本机 build/s1*。ADB 未发现设备，同签覆盖、实际推理、冷启耗时与裁切、双机同步和换机均未做硬件验收。

## 交付物

- C:\Users\momo\Desktop\12.0\与你同框_12.1版_第一阶段早鸟包_网盘遗留清理与识图自检及冷启动修复_版本12.1.0_构建号3210_20261213.apk
- com.withyou.couple_photo_prototype，12.1.0+3210，arm64-v8a split versionCode 5210，R8 qaRelease，APK Signature Scheme v2，与 M5 相同的测试证书。
- APK SHA-256 138b19379e632b25d47a5dae8881a5522d5401a6f77e77e9586f3165473daadc
- 证书 SHA-256 e14220148dfa1909a24075d5fd55865c742d001785484588062b83d0ce11355a
- M5 25,460,010 B → Gradle 原包 25,411,358 B → 早鸟包 25,202,527 B。源码阶段净减 48,652 B，额外无损压缩净减 208,831 B，合计节省 257,483 B，距 26,000,000 B 上限还余 797,473 B。相对 M5，DEX 减少 44,995 B，libapp.so 减少 212,859 B，其余合计增加 371 B。21 项模型、识图 JNI 与音频内容和 M5 一致。

## 复验与压缩说明

从 android 目录离线运行 gradlew.bat :app:assembleQaRelease --offline --no-daemon -Pkotlin.incremental=false -Dkotlin.compiler.execution.strategy=in-process -Psplit-per-abi=true -Ptarget-platform=android-arm64 -Ptarget=lib/main.dart -Ptree-shake-icons=true -Pobfuscate=true -Psplit-debug-info=D:\Codexapp\.wt\feat-v12.0\build\stage1\symbols -PwithyouSlimFaceModelsTier=tier1a_contours。

普通 assembleQaRelease 得到原包，额外压缩为本次独立出包步骤。工作区 build/stage1 保留 base.apk 与 final.apk。复制 base.apk 为 candidate.apk，提取 lib/arm64-v8a/libapp.so 到 assets 子目录并保留相对路径。在 assets 执行 7z a -up1q1r2x2y2z2w2 -tzip -mm=Deflate -mx=9 -mfb=128 -mpass=10 -mtc=off ../candidate.apk lib/arm64-v8a/libapp.so。用 SDK 36.0.0 zipalign 4 candidate.apk aligned.apk，复制 aligned.apk 为 final.apk，提取原样 common.properties 到同级供 AGP 触发增量打包。

在 android 运行 gradlew.bat --offline --no-daemon -I ../build/stage1/sign.gradle :app:alignStageOneQa。下列临时脚本使用 AGP 9.3.1 内部接口，升级插件须复核。仅使用已有 qaRelease 测试配置，未更改常规打包流程。

```groovy
gradle.projectsEvaluated {
    if (!gradle.rootProject.findProject(":app")) return
    def app = gradle.rootProject.project(':app')
    app.tasks.register('alignStageOneQa') {
        doLast {
            def loader = app.plugins.getPlugin('com.android.application').class.classLoader
            def cls = { loader.loadClass(it) }
            def dir = new File(app.rootDir, '../build/stage1').canonicalFile
            def out = new File(dir, 'final.apk')
            def tmp = new File(dir, 'pkg')
            tmp.mkdirs()
            def qa = app.android.buildTypes.getByName('qaRelease').signingConfig
            assert qa.name == 'debug'
            def config = cls('com.android.build.gradle.internal.signing.SigningConfigData').Companion.fromDslSigningConfig(qa)
            def versions = cls('com.android.build.gradle.internal.signing.SigningConfigVersions').newInstance(false,true,false,false)
            def packager = 'com.android.build.gradle.internal.packaging.IncrementalPackagerBuilder'
            def b = cls(packager).newInstance(cls(packager+'$BuildType').INCREMENTAL)
            def file = cls('com.android.builder.files.RelativeFile').fileInDirectory('common.properties', new File(dir,'common.properties'))
            b.withSigning(config, versions, 24, null).withOutputFile(out)
                .withIntermediateDir(tmp).withPageSize(16384L)
                .withNativeLibraryPackagingMode(cls('com.android.tools.build.apkzlib.zfile.NativeLibrariesPackagingMode').COMPRESSED)
                .withNoCompressPredicate({ false } as java.util.function.Predicate)
                .withAcceptedAbis(['arm64-v8a'] as Set)
                .withChangedJavaResources([(file): cls('com.android.ide.common.resources.FileStatus').CHANGED])
            b.build().withCloseable { it.updateFiles() }
        }
    }
}
```

在项目根目录用 Python 标准库核对所有条目。实测 430/430 名称、解压后 SHA-256 和压缩方式均一致，无重复条目。

```python
import zipfile, hashlib
def inventory(name):
 with zipfile.ZipFile('build/stage1/'+name+'.apk') as z:
  assert len(set(z.namelist()))==len(z.namelist())
  return {f.filename:(hashlib.sha256(z.read(f)).digest(),f.compress_type) for f in z.infolist()}
x,y=map(inventory,['base','final'])
print(len(x),len(y),[k for k in x.keys()|y.keys() if x.get(k)!=y.get(k)])
assert x==y
```

最后执行 powershell -NoProfile -ExecutionPolicy Bypass -File scripts/verify_v12_release.ps1 -Apk build/stage1/final.apk。桌面副本使用完整路径复跑同一命令，文件大小与 SHA-256 一致。
