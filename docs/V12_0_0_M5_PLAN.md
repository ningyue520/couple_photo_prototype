# 《与你同框》V12.0 · M5 体积压控（P-10）、R8 正式出包与双机真机总验收执行方案

> **阶段定位**：V12.0 里程碑 5（M5 · 体积压控与双机真机总验收出包）  
> **工作树与分支**：`D:\Codexapp\.wt\feat-v12.0` · 分支 `feat/v12.0`（任务上下文简称 `v12`，当前基线 `HEAD = 479f636`，含 M1–M4 已落地迭代）  
> **只读保护现场（严禁触碰）**：  
> - 主仓 `D:\Codexapp\couple_photo_prototype`：全程零写入、零改动。  
> - 桌面历史交付目录 `C:\Users\momo\Desktop\12.0\`：M5 执行完成正式出包前零触碰；正式交付时该目录仅允许存放 `.apk` 安装包，严禁写入任何 `.md`、`.txt` 或冗余文档。  
> **版本契约**：`pubspec.yaml` `12.0.0+3203` → 单 `arm64-v8a` Split APK `versionName = 12.0.0`、`versionCode = 5203`、`applicationId = com.withyou.couple_photo_prototype`、`minSdk = 24`、`targetSdk = 36`  
> **纯局域网铁律**：只保留局域网（同 Wi-Fi / 手机热点 / 6 位短码 / 面对面流式换机），严禁引入或恢复任何网盘、云端账号或外联遥测组件。

---

## 零、目标体积红线与双口径换算基准

当前第四次更新基线包（`app-arm64-v8a-release.apk`，SHA-256：`B15B37C726C8ECD82AE1E932BCE019F2B4079C8B67E32D3F5926166E64ACCB70`）实测精确大小为 **`27,775,137` 字节**：
- 按十进制 SI（`1 MB = 1,000,000 B`）：**`27.78 MB`**
- 按二进制 IEC（`1 MiB = 1,048,576 B`）：**`26.49 MiB`**

为彻底消除十进制 MB 与二进制 MiB 口径歧义，M5 自动化门禁统一锁定更严格的**十进制硬红线**：

$$\text{APK 字节数} \le 26,000,000\text{ B}\quad (\le 26.00\text{ MB} \;/\; 24.795\text{ MiB})$$

即相对第四次更新基线，M5 至少需净削减 **`≥ 1,775,138` 字节（`1.78 MB`）**。达到该门槛后，十进制与二进制双口径均 100% 落在 `26` 以内。

---

## 一、当前包体字节级审计（Volume Audit）

### 1.1 离线测量方法（Windows PowerShell 5.1 可复现）

所有审计均在 `D:\Codexapp\.wt\feat-v12.0\build\app\outputs\flutter-apk\app-arm64-v8a-release.apk` 上只读完成，不修改任何构建产物：

1. **ZIP 全条目分类与存储模式（`DEFLATED` vs `STORED`）统计**：
   ```powershell
   $apk = 'D:\Codexapp\.wt\feat-v12.0\build\app\outputs\flutter-apk\app-arm64-v8a-release.apk'
   Add-Type -AssemblyName System.IO.Compression.FileSystem
   $zip = [System.IO.Compression.ZipFile]::OpenRead($apk)
   $entries = $zip.Entries | Select-Object FullName, CompressedLength, Length, @{N='Stored';E={$_.CompressedLength -eq $_.Length}}
   Write-Output ("TOTAL_ZIP_BYTES=" + (Get-Item $apk).Length + " ENTRY_COUNT=" + $entries.Count + " SUM_COMPRESSED=" + ($entries | Measure-Object CompressedLength -Sum).Sum)
   $entries | Group-Object {
     if ($_.FullName -like 'lib/*') { '1_native_lib_so' }
     elseif ($_.FullName -like 'assets/flutter_assets/fonts/*' -or $_.FullName -like '*.ttf' -or $_.FullName -like '*.otf') { '2_fonts' }
     elseif ($_.FullName -like 'assets/flutter_assets/*') { '3_flutter_assets_other' }
     elseif ($_.FullName -like 'assets/*') { '4_android_assets_other' }
     elseif ($_.FullName -like 'classes*.dex') { '5_dex' }
     elseif ($_.FullName -like 'res/*') { '6_android_res' }
     elseif ($_.FullName -eq 'resources.arsc') { '7_resources_arsc' }
     elseif ($_.FullName -like 'META-INF/*') { '8_meta_inf' }
     else { '9_other' }
   } | ForEach-Object {
     [PSCustomObject]@{
       Category          = $_.Name
       Count             = $_.Count
       CompressedBytes   = ($_.Group | Measure-Object CompressedLength -Sum).Sum
       UncompressedBytes = ($_.Group | Measure-Object Length -Sum).Sum
     }
   } | Sort-Object Category | Format-Table -AutoSize
   $zip.Dispose()
   ```
2. **ELF 64 位 Section Header 解析**：读取 7 个 `lib/arm64-v8a/*.so` 的 ELF Section 表，核查 `.symtab` / `.debug_*` 是否已剥离及 `.eh_frame` 大小。
3. **DEX 类包名分布与 ML Kit 模型加载反汇编**：使用 `D:\Android\Sdk\build-tools\36.0.0\dexdump.exe -d` 解包只读分析 `classes.dex`（共 `5,738` 个类），定位模型文件名引用与 `AssetManager.open` / `openFd` 调用链，并用 Python `zlib` level 9 测试大条目重压缩边际收益、核查 `Lkotlin/Metadata;` 残留数。
4. **SFNT 字体表解析**：直接解析 `assets/fonts/WithYouMono-{Regular,Medium,SemiBold}.ttf` 的 `maxp.numGlyphs` 与 `glyf` / `fpgm` / `prep` / `cvt ` / `GSUB` / `name` 各表字节数。

### 1.2 九大分类体积占比总表（实测精确值，总条目 `436` 个）

| 分类 | 条目数 | APK 压缩后占用（B） | 十进制 MB | 占整包比 | 解压原始大小（B） | 说明与关键构成 |
|---|---:|---:|---:|---:|---:|---|
| 1. 原生动态库 `lib/arm64-v8a/*.so` | 7 | `19,064,637` | `19.06` | `68.64%` | `45,375,600` | `libapp.so` + `libflutter.so` + 2 个闭源 MLKit SO + CameraX/JNI 工具 SO |
| 2. Android 原生资产 `assets/{mlkit_*,models_bundled,dexopt}/*` | 17 | `5,834,827` | `5.83` | `21.01%` | `7,322,946` | 识图模型 `1.99 MB` + 人脸模型包 `3.84 MB` + `baseline.prof*` `2,462` B |
| 3. Android 字节码 `classes.dex` | 1 | `2,185,091` | `2.19` | `7.87%` | `5,005,444` | 共 `5,738` 个类（`io.flutter.*` 占 459 类、业务类 238 类） |
| 4. Flutter 业务/引擎资产（不含字体） | 18 | `243,136` | `0.24` | `0.88%` | `374,191` | `NOTICES.Z` (`101,813` B) + 8 个 `.ogg` (`104,555` B `STORED`) + 6 处 `.frag` 着色器 (`36,290` B) + 3 个清单 (`478` B) |
| 5. Android 资源 `res/**` | 362 | `179,246` | `0.18` | `0.65%` | `274,010` | 桌面图标 WebP、9-patch 与布局/XML（已启用 `isShrinkResources = true` 与语言过滤） |
| 6. 资源索引表 `resources.arsc` | 1 | `137,392` | `0.14` | `0.49%` | `137,392` | `STORED` 未压缩（`targetSdk=36` 强制要求） |
| 7. 内置字体资产 | 4 | `61,796` | `0.06` | `0.22%` | `99,428` | `MaterialIcons-Regular.otf` (`24,300` B) + `WithYouMono` 三档合计 (`37,496` B) |
| 8. Manifest / Kotlin / Properties / META-INF | 26 | `12,316` | `0.01` | `0.04%` | `61,679` | `AndroidManifest.xml` (`5,643` B) + `kotlin/kotlin.kotlin_builtins` (`5,578` B) + 20 个 `.properties` (`986` B) + `META-INF/*` (`109` B) |
| 9. ZIP 结构、4B 对齐填充与 v2 签名块开销 | — | `56,696` | `0.06` | `0.20%` | — | `27,775,137 - 27,718,441 = 56,696` B |
| **合计** | **436** | **`27,775,137`** | **`27.78`** | **`100.00%`** | **`58,650,690`** | 二进制换算：**`26.49 MiB`** |

### 1.3 Top 20 单文件明细表（按 APK 压缩态降序）

| 排名 | 条目路径 | 压缩态（B） | 原始大小（B） | 存储模式 | 归属模块 / 用途 |
|---:|---|---:|---:|---|---|
| 1 | `lib/arm64-v8a/libapp.so` | `5,788,089` | `14,353,368` | `DEFLATED` | Dart AOT 业务代码快照（已 strip，无 `.symtab`） |
| 2 | `lib/arm64-v8a/libflutter.so` | `5,405,008` | `11,346,352` | `DEFLATED` | Flutter 3.50.1 引擎（已 strip） |
| 3 | `lib/arm64-v8a/libmlkitcommonpipeline.so` | `4,453,514` | `10,989,136` | `DEFLATED` | `com.google.mlkit:image-labeling:17.0.9` TFLite 原生推理库 |
| 4 | `lib/arm64-v8a/libface_detector_v2_jni.so` | `3,375,438` | `8,520,960` | `DEFLATED` | `com.google.mlkit:face-detection:16.1.7` 人脸检测 JNI 库 |
| 5 | `classes.dex` | `2,185,091` | `5,005,444` | `DEFLATED` | Android / Kotlin / CameraX / WorkManager / Flutter Embedding |
| 6 | `assets/mlkit_label_default_model/mobile_ica_8bit_with_metadata_tflite` | `1,989,552` | `3,042,638` | `DEFLATED` | 离线图像分类基础模型（`image-labeling` 主模型，需保留） |
| 7 | `assets/models_bundled/contours.tfl` | `1,024,542` | `1,124,144` | `DEFLATED` | 人脸轮廓模型（`CONTOUR_MODE_ALL` 专属，**未启用**） |
| 8 | `assets/models_bundled/LMprec_600.emd` | `795,793` | `1,078,354` | `DEFLATED` | 精密人脸关键点模型（`LANDMARK_MODE_ALL` 专属，**未启用**） |
| 9 | `assets/models_bundled/fssd_medium_8bit_v5.tflite` | `613,352` | `613,352` | `STORED` | 高精度人脸框检测 RGB 模型（`PERFORMANCE_MODE_ACCURATE` 专属，**未启用**） |
| 10 | `assets/models_bundled/fssd_medium_8bit_gray_v5.tflite` | `613,080` | `613,080` | `STORED` | 高精度人脸框检测灰度模型（`PERFORMANCE_MODE_ACCURATE` 专属，**未启用**） |
| 11 | `assets/models_bundled/blazeface.tfl` | `308,146` | `347,928` | `DEFLATED` | 轮廓前级 Blazeface 模型（`CONTOUR_MODE_ALL` 专属，**未启用**） |
| 12 | `assets/models_bundled/fssd_25_8bit_v2.tflite` | `232,096` | `232,096` | `STORED` | 快速模式人脸框 RGB 模型（`FAST` 启用，未压缩） |
| 13 | `assets/models_bundled/fssd_25_8bit_gray_v2.tflite` | `231,816` | `231,816` | `STORED` | 快速模式人脸框灰度模型（`FAST` 启用，未压缩） |
| 14 | `resources.arsc` | `137,392` | `137,392` | `STORED` | Android 资源映射表 |
| 15 | `assets/flutter_assets/NOTICES.Z` | `101,813` | `103,663` | `DEFLATED` | Flutter 开源许可证压缩文本 |
| 16 | `assets/flutter_assets/assets/audio/seaside_ambient.ogg` | `74,364` | `74,364` | `STORED` | 海浪环境音（`MainActivity.kt:1689` 通过 `openFd` 读取） |
| 17 | `lib/arm64-v8a/libdartjni.so` | `26,083` | `131,944` | `DEFLATED` | Dart JNI 桥接（加上 `libimage_processing_util_jni.so` `14,799` B 与 `libsurface_util_jni.so` `1,706` B，合计 `42,588` B） |
| 18 | `assets/flutter_assets/fonts/MaterialIcons-Regular.otf` | `24,300` | `42,112` | `DEFLATED` | Icon 字体（已开启 `-Ptree-shake-icons=true` 摇树） |
| 19 | `lib/arm64-v8a/libimage_processing_util_jni.so` | `14,799` | `29,008` | `DEFLATED` | CameraX `1.4.2` 图像旋转/格式处理 JNI |
| 20 | `assets/flutter_assets/assets/fonts/WithYouMono-Regular.ttf` | `12,616` | `19,328` | `DEFLATED` | 等宽字体（同 `Medium` `12,514` B + `SemiBold` `12,366` B，三档共 `37,496` B） |

> **关键审计结论（决定 M5 技术路线）**：
> 1. **仅裁字体无法达标**：`WithYouMono` 在 V9 已做过初轮子集化（每档 `104 glyphs`，三档压缩后合计仅 **`37,496` B = `37.5 KB`**，占整包 **`0.13%`**）。即便删空字体与 8 个 `.ogg` 音频（`104.6 KB`），总共也仅 `0.14 MB`，距离 `1.78 MB` 的硬缺口相去甚远。
> 2. **Deflate 与符号剥离已无常规红利**：AGP 对已压缩条目的 Deflate 级别已逼近最优（对 Top 大文件用 `zlib level 9` 重压总差额仅 `1,056` B）；`.so` 均已无 `.symtab`；`classes.dex` 中 `Lkotlin/Metadata;` 已被 R8 全部剥离（`count = 0`）。
> 3. **真正的减重主矿**：`OfflineVisionIndexController.kt:258-264` 固定使用 `PERFORMANCE_MODE_FAST` 且关闭了全部关键点/轮廓/表情分类，但 `com.google.mlkit:face-detection:16.1.7` 默认把 `ACCURATE` / `CONTOUR` / `LANDMARK` / `CLASSIFICATION` 全套离线子模型（共 **`3,377,975` B = `3.38 MB`**）都打进了 `assets/models_bundled/`。精准剔除这部分未启用模型，再配合 R8 过度保活收敛与保留 `.tflite` 开启 Deflate 压缩，可在**零功能删减、100% 离线**的前提下把包体压至 **`24.0 MB` 左右**。

---

## 二、`P-10` 瘦身动作清单（预期节省、风险与回退）

### 2.1 `S-01`【P0 · 核心主菜】构建期按需剔除 ML Kit `face-detection` 未启用捆绑子模型

- **代码与字节码铁证**：
  - 全仓仅 `android/app/src/main/kotlin/com/withyou/couple_photo_prototype/OfflineVisionIndexController.kt:258-264` 初始化人脸检测器，参数硬编码锁定为：
    - `PERFORMANCE_MODE_FAST`
    - `LANDMARK_MODE_NONE`
    - `CONTOUR_MODE_NONE`
    - `CLASSIFICATION_MODE_NONE`
  - 经 `dexdump -d` 反汇编 `classes.dex` 中 `ThickFaceDetector` 构造类 `Lye1;.<init>`（对应 `FaceDetectorV2Jni` 初始化参数构造）：
    - 当 `PERFORMANCE_MODE == FAST`（`v2 != 2`）时，仅写入 `models_bundled/fssd_25_8bit_v2.tflite`、`models_bundled/fssd_25_8bit_gray_v2.tflite`、`models_bundled/fssd_anchors_v2.pb`，以及公共校准配置文件 `MFT_fssd_fastgray.pb` / `MFT_fssd_accgray.pb`。
    - `fssd_medium_8bit_v5.tflite`、`fssd_medium_8bit_gray_v5.tflite`、`fssd_anchors_v5.pb` 仅在 `PERFORMANCE_MODE_ACCURATE`（`v2 == 2`）分支被选用；`contours.tfl`、`blazeface.tfl`、`LMprec_600.emd`、`BCLjoy_200.emd`、`BCLrighteyeclosed_200.emd`、`BCLlefteyeclosed_200.emd` 分别对应 `CONTOUR` / `LANDMARK` / `CLASSIFICATION` 选项，且在 `OfflineVisionIndexController` 中全部为 `NONE`。
- **分级剔除明细与精确节省**：

| 裁剪分档 | 剔除文件清单（均位于 `assets/models_bundled/`） | APK 压缩节省（B） | 累计节省（MB） | 对应不可达模式 |
|---|---|---:|---:|---|
| **Tier-1A**（零风险首选） | `fssd_medium_8bit_v5.tflite` (`613,352`), `fssd_medium_8bit_gray_v5.tflite` (`613,080`), `fssd_anchors_v5.pb` (`72`) | `1,226,504` | `1.23 MB` | `PERFORMANCE_MODE_ACCURATE` |
| **Tier-1B**（极低风险） | `contours.tfl` (`1,024,542`), `blazeface.tfl` (`308,146`) | `1,332,688` | `2.56 MB` | `CONTOUR_MODE_ALL` |
| **Tier-1C**（需真机实证） | `LMprec_600.emd` (`795,793`), `BCLjoy_200.emd` (`12,118`), `BCLrighteyeclosed_200.emd` (`5,437`), `BCLlefteyeclosed_200.emd` (`5,435`) | `818,783` | **`3.38 MB`** | `LANDMARK_MODE_ALL` & `CLASSIFICATION_MODE_ALL` |

- **100% 必须保留的 ML Kit 资产白名单**：
  - `assets/mlkit_label_default_model/mobile_ica_8bit_with_metadata_tflite`（`1,989,552` B，图像语义识图主模型）
  - `assets/models_bundled/fssd_25_8bit_v2.tflite`（`232,096` B raw）
  - `assets/models_bundled/fssd_25_8bit_gray_v2.tflite`（`231,816` B raw）
  - `assets/models_bundled/fssd_anchors_v2.pb`（`74` B）
  - `assets/models_bundled/MFT_fssd_fastgray.pb`（`426` B）
  - `assets/models_bundled/MFT_fssd_accgray.pb`（`426` B）
- **Gradle 实现规范（关键避坑）**：
  - **严禁使用 `android.packaging.resources.excludes`**：该配置仅过滤 Java/META-INF 资源，对 Android AAR 合并进来的 `assets/` 无效。
  - **正确落点**：在 `android/app/build.gradle.kts` 中配置可控 Gradle 属性开关（如 `-PwithyouSlimFaceModelsTier=all|tier1ab|tier1a_contours|none`，默认 `all`），并在 `mergeReleaseAssets` / `mergeQaReleaseAssets` 任务的 `doLast` 阶段扫描合并输出目录 `outputDir/models_bundled/`，按选定分档删除未启用模型文件。
- **最大风险与防静默降级警报**：
  - `OfflineVisionIndexController.kt:268` 与 `298-314` 对 ML Kit 初始化与推理异常做了 `try-catch` 兜底降级：一旦 `libface_detector_v2_jni.so` C++ 层（已确认存在 `AAssetManager_open` 符号）在初始化阶段对 `LMprec_600.emd` / `contours.tfl` / `blazeface.tfl` / `BCL*.emd` 中任一文件做无条件存在性预开检验，**App 不会崩溃，而是会静默将 `mlKitSupported` 置为 `false` 并记录错误环**。
  - 因此在 `AC-01` 真机卡点中，必须用真实人脸照片验证 `OfflineVisionIndexController.analyzeBatch` 返回 **`supported == true` 且 `faceCount >= 1`**，不得仅看“App 没闪退”。
- **分级回退策略**：
  - 若 `all`（省 `3.38 MB`）触发静默降级，切回 `-PwithyouSlimFaceModelsTier=tier1ab`（保留 `LMprec_600.emd` 与 `BCL*.emd`，仍省 **`2,559,192` B = `2.56 MB`**，成包约 `25.0–25.2 MB`）；
  - 若 `tier1ab` 中 `blazeface.tfl` 仍被预检，切至 `tier1a_contours`（仅删 `Tier-1A` + `contours.tfl`，仍省 **`2,251,046` B = `2.25 MB`**，成包约 `25.3–25.5 MB`），各分档均稳守 `≤ 26.00 MB`。

### 2.2 `S-02`【P1 · 资源压缩】放开保留 `.tflite` 的 Deflate 压缩（严守 `openFd` 红线）

- **依据与做法**：
  - 经 ELF 与 DEX 校验，`libface_detector_v2_jni.so` 中 `AAssetManager_openFd = 0`，全部通过支持透明流式解压的 `AAssetManager_open` + `AAsset_getBuffer` 读取；而 `fssd_25_8bit_v2.tflite` 与 `fssd_25_8bit_gray_v2.tflite` 在当前 APK 中处于未压缩 `STORED` 状态（共占 `463,912` B）。
  - 通过调整 `androidResources.noCompress` 策略（仅对保留的 `.tflite` 允许 Deflate 压缩，或避免全局锁定 `.tflite` 不压缩），用 `Deflate Optimal` 实测压缩体积变化：
    - `fssd_25_8bit_v2.tflite`：`232,096 B` → `162,890 B`（省 `69,206` B）
    - `fssd_25_8bit_gray_v2.tflite`：`231,816 B` → `168,075 B`（省 `63,741` B）
- **预期节省**：**`132,947` B（`0.13 MB`）**。
- **三大绝对禁止压缩红线（必须继续保持 `STORED`）**：
  1. `resources.arsc`（`137,392` B，`targetSdk = 36` 若压缩将触发系统解析拒绝安装：`INSTALL_PARSE_FAILED_RESOURCES_ARSC_COMPRESSED`）；
  2. `assets/flutter_assets/assets/audio/*.ogg`（全部 8 个音效与海浪环境音，共 `104,555` B；`MainActivity.kt:1602, 1689` 调用 `assets.openFd(...)`，压缩会抛出 `FileNotFoundException: This file can not be opened as a file descriptor; it is probably compressed` 导致音效静默失效）；
  3. `assets/dexopt/baseline.prof` 与 `baseline.profm`（`2,462` B，Android `ProfileInstaller` 依赖 `openFd`）。
- **风险与回退**：若真机推理验证压缩后 `.tflite` 报内存映射或读取失败（或在 AGP DSL 中被 Flutter 插件默认 `noCompress` 覆盖无法生效），直接移除该项改动，单靠 `S-01` 仍大幅富余达标。

### 2.3 `S-03`【P1 · 字体子集精细裁剪】`WithYouMono` 去 Hinting 子集化与图标摇树锁定

- **现状审计**：
  - `assets/fonts/WithYouMono-{Regular,Medium,SemiBold}.ttf` 当前各有 `104` 个字形，未压缩合计 `57,316` B（APK 压缩后 `37,496` B）。
  - 单档内部含传统桌面光栅器用的 TrueType Hinting 表：`fpgm`（`2,967` B）、`prep`（`174` B）、`cvt `（`156` B）、`gasp`（`8` B），共约 `3,305` B/档，以及多平台冗余 `name` 记录（`778–848` B/档）。Android Skia / Impeller 引擎在移动端不使用传统 TrueType 字节码 Hinting。
- **裁剪方案**：
  - 在 `D:\Codexapp\.wt\feat-v12.0` 使用离线 `fontTools.subset`（不联网）对三档字重重新生成纯净移动端轮廓子集：
    - **保留字符集（Unicode）**：完整可打印 ASCII `U+0020–U+007E`（涵盖数字 `0–9`、大小写字母如 `NO.001`、`DAY 01`、`ISO`、`f/1.8`、`RAW`、`HDR`、6 位配对/连接码，防止任何 EXIF 厂商字符回落系统字引起等宽抖动）+ 出版物常用符号 `U+00B0` (`°`)、`U+00B7` (`·`)、`U+00D7` (`×`)、`U+2013` (`–`)、`U+2014` (`—`)；
    - **布局特性与指令表**：保留 `--layout-features="tnum"`（确保 `ThemeTypography.tabularFigures` 生效）；添加 `--no-hinting --desubroutinize` 剥离 `fpgm`/`prep`/`cvt `/`gasp`；精简 `--name-IDs="0,1,2,3,4,6"`；
  - 构建参数继续强制锁死 `-Ptree-shake-icons=true`（确保 `MaterialIcons-Regular.otf` 保持 `~24 KB` 摇树态，严禁退化回 1.6 MB 全量图标字体）。
- **预期节省**：未压缩 `57.3 KB → ~30 KB`，APK 压缩后 `37.5 KB → ~19 KB`（**净省 `~16,000–20,000` B**）。
- **门禁与回退**：必须全绿通过 `test/v90_m2_typography_optics_and_theme_test.dart`（三文件均存在、非空、总大小 `< 122,880 B`、6 级排印标尺通过）；回退只需 `git checkout -- assets/fonts/WithYouMono-*.ttf`。

### 2.4 `S-04`【P1 · R8 规则与 DEX 压缩】收敛 `proguard-rules.pro` 过度通配保活

- **现状审计**：
  - `android/app/proguard-rules.pro:6` 存在宽泛规则 `-keep class io.flutter.** { *; }`，强制保留了 `classes.dex` 中全部 `459` 个 Flutter 嵌入层类（`io.flutter.embedding` 281 + `io.flutter.plugin` 116 + `io.flutter.view` 55 + `io.flutter.util` 7）的所有未调用字段与死方法（如未使用的 `FlutterFragment` 链路）；
  - 第 `12–105` 行对本包 90+ 个控制类全部使用 `-keep class ... { *; }`，其中包含大量非 JNI/非 MethodChannel 的纯 Kotlin 扩展文件（`*ExtKt`）、数学纯函数类（`*Math`）、常量规格类（`*Spec`），阻止了 R8 Full Mode 的方法内联与私有死代码裁剪。
- **精细收敛动作**：
  1. 移除或收窄第 6 行 `-keep class io.flutter.** { *; }`，保留必需的第 2–5、7 行（`io.flutter.app.**`、`io.flutter.plugin.**`、`io.flutter.util.**`、`io.flutter.view.**`、`io.flutter.plugins.**`），并仅对引擎与 Activity 入口追加 `-keep class io.flutter.embedding.android.FlutterActivity { *; }`、`-keep class io.flutter.embedding.engine.** { *; }`（若清单未声明 `FlutterFragment` 则允许 R8 裁除其构建器）；
  2. 对纯算法/规格/扩展辅助类（`*Math`、`*Spec`、`*ExtKt` 等非 Manifest 组件、非 JNI 类，且需避开 `M1NativeGateTest` 与 `dexdump` 58 类名硬校验清单），保留类签名或切换为 `-keep,allowshrinking,allowoptimization class ...`，允许 R8 内联无调用扩展方法、收缩冗余字段。
- **预期节省**：`classes.dex` 压缩后净省 **`180,000 ~ 350,000` B（`0.18 ~ 0.35 MB`）**。
- **红线守卫与回退**：改动后必须立刻复跑 `M1NativeGateTest.proguardRulesPreserveCriticalNativeControllersForR8` 与 `dexdump` 58 类 + `WorkDatabase_Impl.<init>()V` 实检。任一类或方法报缺失，立即按单条规则回退该类至 `-keep class ... { *; }`。

### 2.5 `S-05`【P1 · 冗余资源与打包元数据清理】

- **精准可清理项**：
  1. **修复 `kotlin_builtins` 过滤遗漏**：`android/app/build.gradle.kts:131` 现有规则为 `"kotlin/**/*.kotlin_builtins"`，实测因 glob 未匹配单层目录，导致根目录 `kotlin/kotlin.kotlin_builtins`（压缩 `5,578` B / 未压缩 `31,531` B）仍被打入 APK。补充 `"kotlin/*.kotlin_builtins"` 即可干净移除；
  2. **清理编译元数据与依赖签名块**：在 `packaging.resources.excludes` 追加 `"META-INF/version-control-info.textproto"`，并在 `android { dependenciesInfo { includeInApk = false; includeInBundle = false } }` 关闭 Google Play 加密依赖树注入；
  3. **既有瘦身配置锁死校验**：确认 `isMinifyEnabled = true`、`isShrinkResources = true`、`resourceConfigurations += listOf("zh", "zh-rCN", "zh-rTW", "zh-rHK", "en")` 均处于激活状态。
- **明确保护项（严禁误删）**：
  - 根目录 20 个 MLKit/GMS `.properties`（总计仅 `986` B）：`LibraryVersion` 仅写日志/校验用，保留可避免运行时报错噪点；
  - `assets/audio/*.ogg` 全部 8 个文件（`104.6 KB`）：`MainActivity.kt:1591-1602, 1689` 全部在用，保留 100% 交互音效与环境音；
  - 底层历史同步兼容文件（如 `WebDavSyncController.kt`、`webdav_sync_transport.dart`、`cloud_sync_transport.dart`、`server_blueprint/`）：在 M3 已完成 UI 层与 `lib/main.dart` 入口 100% 去网盘化，但大量既有回归套件（`1060+` Flutter 用例、`native_v11_transport_test.ps1`、`v11_transports_and_blueprint_test.dart`）直接测试上述内部类与 `server_blueprint/` 完整性。**M5 严禁在最后发版关头破坏性删文件，以保证 712+ 原生门禁与 1060+ 全量单测稳定零回归。**
- **预期节省**：**`~10,000 ~ 15,000` B（`0.01 MB`）**。回退：恢复 `build.gradle.kts` 对应配置行即可。

### 2.6 `S-06`【P0 · ABI 拆分与防膨胀守门】

- **按 ABI 拆分**：正式发版仅通过 `-Psplit-per-abi=true -Ptarget-platform=android-arm64` 构建单 `arm64-v8a` APK（对比通用全架构 Fat APK `44.02 MB` 省 `16.25 MB`），绝不退回全架构打包；
- **Dart 混淆与符号剥离**：保持 `-Pobfuscate=true -Psplit-debug-info=<symbols_dir>`（相对未混淆 M3 包 `28.78 MB` 省约 `1.00 MB`）；
- **`.so` 安全禁忌**：**严禁**对闭源 `libmlkitcommonpipeline.so`（含 `.eh_frame` `1,130,604` B）或 `libface_detector_v2_jni.so`（含 `.eh_frame` `825,416` B）执行 `llvm-strip --remove-section=.eh_frame` 等破坏性区段剔除——这会破坏 ARM64 C++ 异常展开表导致推理捕获失败直接 `SIGABRT` 闪退。

### 2.7 瘦身总账与预期终包体估算

| 组合方案 | 涉及动作 | 预计净节省 | 预计最终 APK 大小（十进制 / 二进制） | 是否满足 `<= 26.00 MB` |
|---|---|---|---|---|
| **基线（第四次更新）** | — | — | `27.78 MB`（`27,775,137` B / `26.49 MiB`） | ❌ 超 `1.78 MB` |
| **推荐全量方案（首选）** | `S-01(all)` + `S-02` + `S-03` + `S-04` + `S-05` + `S-06` | **`3.65 ~ 3.88 MB`** | **`23.90 ~ 24.13 MB`**（`22.79 ~ 23.01 MiB`） | ✅ 富余 `1.87+ MB` |
| **保守回退档 A** | `S-01(tier1ab)` + `S-03` + `S-04` + `S-05` + `S-06`（跳 `S-02`） | **`~2.76 ~ 2.93 MB`** | **`24.85 ~ 25.02 MB`**（`23.70 ~ 23.86 MiB`） | ✅ 富余 `0.98+ MB` |
| **极限保底档 B** | `S-01(tier1a_contours)` + `S-03` + `S-04` + `S-05` + `S-06` | **`~2.45 ~ 2.62 MB`** | **`25.16 ~ 25.33 MB`**（`23.99 ~ 24.16 MiB`） | ✅ 富余 `0.67+ MB` |

---

## 三、R8 Release 正式打包步骤与冒烟校验

### 3.1 版本号与产物身份锁死

| 参数项 | 目标值 | 校验来源 |
|---|---|---|
| `applicationId` | `com.withyou.couple_photo_prototype` | `android/app/build.gradle.kts:82`（严禁变更，保老机覆盖） |
| `pubspec.yaml` 版本 | `12.0.0+3203` | `pubspec.yaml:19` |
| `android/local.properties` | `flutter.versionName=12.0.0`、`flutter.versionCode=3203` | `android/local.properties` |
| 单 `arm64-v8a` Split 产物 | `versionName='12.0.0'`、**`versionCode='5203'`** | Flutter Split ABI 规则 `3203 + 2000 = 5203` |
| SDK 约束 | `minSdk = 24`、`targetSdk = 36`、`compileSdk = 36` | `android/app/build.gradle.kts` & `aapt2` |

### 3.2 正式签名门禁（`B-01`）与跨证书升级须知

1. **配置正式签名凭据（二选一，严禁使用测试签名冒充正式版）**：
   - **方式 A**：复制 `android/key.properties.example` 为 `android/key.properties`（已被 `.gitignore` 忽略，禁止提交仓库），填入正式 `storeFile`、`storePassword`、`keyAlias`、`keyPassword` 与 `storeCertSha256`；
   - **方式 B**：在当前打包 PowerShell 会话中注入环境变量 `WITHYOU_KEYSTORE_PATH`、`WITHYOU_KEYSTORE_PASSWORD`、`WITHYOU_KEY_ALIAS`、`WITHYOU_KEY_PASSWORD` 及 `WITHYOU_EXPECTED_CERT_SHA256`。
2. **禁止调试绕过开关**：打包正式版前必须确保 `$env:WITHYOU_ALLOW_DEBUG_SIGNED_RELEASE` 为空或移除，且 Gradle 命令**绝对不能**传入 `-PallowDebugSignedRelease=true`。若缺正式 Keystore，`:app:verifyProductionReleaseSigning` 必须硬阻断。
3. **⚠️ 老机升级路径特别提示**：
   - 历史内测包（5188 / 5202 / M3 / M4 第四次更新）均为 QA Debug 证书签名（证书 SHA-256：`e14220148dfa1909a24075d5fd55865c742d001785484588062b83d0ce11355a`）。
   - **正式生产证书**打包出来的 APK 无法直接 `adb install -r` 覆盖 QA 签名老包（Android 系统会按不同签名报 `INSTALL_FAILED_UPDATE_INCOMPATIBLE`）。
   - **合规处理流程**：若需验证历史 QA 包原位升级，应使用 `:app:assembleQaRelease` 单独打出 QA 测试包进行覆盖验证并明确标注；若从 QA 测试版切换安装正式签名版且老手机有重要照片，必须先用 **F-08 面对面流式换机** 或 **加密整库 `.withyou` 备份** 迁移数据后再安装正式版。

### 3.3 正式离线 R8 Release 构建命令（PowerShell 5.1）

```powershell
$repoRoot = 'D:\Codexapp\.wt\feat-v12.0'
$androidDir = Join-Path $repoRoot 'android'
$symbolsDir = Join-Path $repoRoot 'build\app\outputs\symbols'

# 1. 清理测试签名放行变量，确保走正式签名校验（B-01）
Remove-Item Env:WITHYOU_ALLOW_DEBUG_SIGNED_RELEASE -ErrorAction SilentlyContinue
New-Item -ItemType Directory -Force -Path $symbolsDir | Out-Null

# 2. 执行离线单架构 arm64-v8a R8 Release 打包（无增量缓存稳态参数）
Push-Location $androidDir
try {
  .\gradlew.bat :app:assembleRelease `
    --no-daemon --offline `
    "-Pkotlin.incremental=false" `
    "-Dkotlin.compiler.execution.strategy=in-process" `
    "-Psplit-per-abi=true" `
    "-Ptarget-platform=android-arm64" `
    "-Ptarget=lib/main.dart" `
    "-Ptree-shake-icons=true" `
    "-Pobfuscate=true" `
    "-Psplit-debug-info=$symbolsDir"
  if ($LASTEXITCODE -ne 0) { throw "Release build failed (exit=$LASTEXITCODE)" }
} finally {
  Pop-Location
}
```

### 3.4 构建后 8 项冒烟硬校验（必须全部 PASS）

```powershell
$repoRoot = 'D:\Codexapp\.wt\feat-v12.0'
$apk = Join-Path $repoRoot 'build\app\outputs\flutter-apk\app-arm64-v8a-release.apk'
if (-not (Test-Path -LiteralPath $apk)) { $apk = Join-Path $repoRoot 'build\app\outputs\apk\release\app-arm64-v8a-release.apk' }
$aapt2 = 'D:\Android\Sdk\build-tools\36.0.0\aapt2.exe'
$apksigner = 'D:\Android\Sdk\build-tools\36.0.0\apksigner.bat'
$dexdump = 'D:\Android\Sdk\build-tools\36.0.0\dexdump.exe'
$mergedManifest = Join-Path $repoRoot 'build\app\intermediates\merged_manifest\release\processReleaseMainManifest\AndroidManifest.xml'

# 1. 体积硬门禁（<= 26,000,000 B）
$apkBytes = (Get-Item -LiteralPath $apk).Length
Write-Output ("APK_BYTES=$apkBytes (" + [math]::Round($apkBytes / 1000000.0, 2) + " MB / " + [math]::Round($apkBytes / 1MB, 2) + " MiB)")
if ($apkBytes -gt 26000000) { throw "SIZE_GATE_FAIL: $apkBytes > 26000000" }

# 2. aapt2 badging 核验（包名、versionCode=5203、versionName=12.0.0、单 arm64-v8a）
$badging = & $aapt2 dump badging $apk
$badging | Select-String -Pattern "^(package:|sdkVersion:|targetSdkVersion:|application-label:|native-code:)"

# 3. 17 项权限白名单锁死校验（合并 Manifest 与 APK 双重校验）
$allowedPerms = @(
  'android.permission.VIBRATE',
  'android.permission.USE_BIOMETRIC',
  'android.permission.USE_FINGERPRINT',
  'android.permission.CAMERA',
  'android.permission.READ_MEDIA_IMAGES',
  'android.permission.READ_MEDIA_VISUAL_USER_SELECTED',
  'android.permission.READ_EXTERNAL_STORAGE',
  'android.permission.WRITE_EXTERNAL_STORAGE',
  'android.permission.POST_NOTIFICATIONS',
  'android.permission.RECEIVE_BOOT_COMPLETED',
  'android.permission.RECORD_AUDIO',
  'android.permission.WAKE_LOCK',
  'android.permission.INTERNET',
  'android.permission.ACCESS_NETWORK_STATE',
  'android.permission.ACCESS_WIFI_STATE',
  'android.permission.CHANGE_WIFI_MULTICAST_STATE',
  'com.withyou.couple_photo_prototype.DYNAMIC_RECEIVER_NOT_EXPORTED_PERMISSION'
)
[xml]$mDoc = Get-Content -Raw -Encoding UTF8 -LiteralPath $mergedManifest
$mPerms = @($mDoc.SelectNodes('//uses-permission | //uses-permission-sdk-23') | ForEach-Object { $_.GetAttribute('name', 'http://schemas.android.com/apk/res/android') } | Sort-Object -Unique)
$extraPerms = @($mPerms | Where-Object { $allowedPerms -notcontains $_ })
$missingPerms = @($allowedPerms | Where-Object { $mPerms -notcontains $_ })
if ($extraPerms.Count -gt 0 -or $missingPerms.Count -gt 0 -or $mPerms.Count -ne 17) {
  throw "PERM_GATE_FAIL: count=$($mPerms.Count) extra=[$($extraPerms -join ',')] missing=[$($missingPerms -join ',')]"
}
& $aapt2 dump permissions $apk

# 4 & 5. allowBackup=false、0 FOREGROUND_SERVICE、0 遥测/广告组件
$appNode = $mDoc.SelectSingleNode('//application')
$allowBackup = $appNode.GetAttribute('allowBackup', 'http://schemas.android.com/apk/res/android')
$fullBackup = $appNode.GetAttribute('fullBackupContent', 'http://schemas.android.com/apk/res/android')
$cleartext = $appNode.GetAttribute('usesCleartextTraffic', 'http://schemas.android.com/apk/res/android')
$backInvoked = $appNode.GetAttribute('enableOnBackInvokedCallback', 'http://schemas.android.com/apk/res/android')
$rawManifest = Get-Content -Raw -Encoding UTF8 -LiteralPath $mergedManifest
$fgHits = ([regex]::Matches($rawManifest, 'FOREGROUND_SERVICE')).Count
$telemetryHits = ([regex]::Matches($rawManifest, 'datatransport|SystemForegroundService|NetworkStateProxy|AD_ID|firebase\.analytics|gms\.measurement|gms\.ads|umeng|bugly|sentry')).Count
if ($allowBackup -ne 'false' -or $fullBackup -ne 'false' -or $cleartext -ne 'false' -or $backInvoked -ne 'true' -or $fgHits -ne 0 -or $telemetryHits -ne 0) {
  throw "MANIFEST_SECURITY_FAIL: allowBackup=$allowBackup fullBackup=$fullBackup cleartext=$cleartext back=$backInvoked fg=$fgHits telemetry=$telemetryHits"
}

# 6. ZIP 存储模式核验（保证 openFd 与 resources.arsc 不压缩）+ R8 dexdump 检查
Add-Type -AssemblyName System.IO.Compression.FileSystem
$zip = [System.IO.Compression.ZipFile]::OpenRead($apk)
foreach ($mustStored in @('resources.arsc','assets/dexopt/baseline.prof','assets/flutter_assets/assets/audio/seaside_ambient.ogg','assets/flutter_assets/assets/audio/sfx_shutter.ogg')) {
  $ent = $zip.GetEntry($mustStored)
  if (-not $ent -or $ent.CompressedLength -ne $ent.Length) { throw "STORED_GATE_FAIL: $mustStored" }
}
$zip.Dispose()

# 7. apksigner 签名与证书指纹核对（确认非 QA Debug 证书）
& $apksigner verify --verbose --print-certs $apk
if ($LASTEXITCODE -ne 0) { throw "APKSIGNER_VERIFY_FAIL" }

# 8. 记录 Git HEAD 与精确 SHA-256 溯源信息
$sha256 = (Get-FileHash -LiteralPath $apk -Algorithm SHA256).Hash
$gitHead = git -C $repoRoot rev-parse HEAD
Write-Output "SHA256=$sha256 GIT_HEAD=$gitHead"
```

> **同时要求补测 R8 `dexdump` 存活校验**：沿用 `scripts/verify_v11_release.ps1:910-1016` 的 `dexdump.exe` 逻辑（覆盖 58 个核心原生类、Manifest 声明类与 `WorkDatabase_Impl.<init>()V` 构造器；注：若在 `S-04` 收窄了非 Manifest 内部工具类的保活策略，需同步确认最终存活类集与运行时实际入口完全匹配，且 `M1NativeGateTest` 断言的 11 类必须 100% 保留）。  
> **出包溯源单（`A-05`）**：交付正式 APK 时，同步记录 Git Commit、APK 精确字节数、`SHA-256`、正式签名证书 SHA-256 指纹与全部门禁结论至团队交付报告或 `docs/`，**禁止将该溯源文档放进 `C:\Users\momo\Desktop\12.0\`**。

---

## 四、双机真机全场景验收清单（Two-Phone Full-Scenario Acceptance）

### 4.1 真机环境与前置数据准备

- **设备组合**：2 台真机（设备 A、设备 B，Android 14–16，支持 120Hz 高刷），可选配 1 台横屏平板（验证 `P-08` 时钟低刷省电）或备用空白新机 C（验证 `F-08` 整库换机不破坏现有库）。
- **测试网络**：仅使用家用同一路由器 Wi-Fi 与手机个人热点；验收期间可全程关闭蜂窝移动数据，确认 100% 纯局域网闭环。
- **预置样本集**：
  - 公共相册：导入 **≥ 5,000 张**照片（用于 `120Hz` 与冷启动压测），内含：
    - 10 张含清晰单人/双人正脸及海边/猫咪场景照（验证 `S-01` 瘦身后离线识图）；
    - 30 张 15–25 MB 的 48MP 高清原图；
    - 小米 / OPPO / vivo / 荣耀 Android 14–16 原生实况照片（Live Photo）+ 普通静态高清大图（开启省空间）；
    - 未带 EXIF 拍摄时间的老照片若干（验证「全选当天」）；
  - 双人互动资产：至少 1 张已共享照片挂载 **≥ 2 条本地语音留声 + 多条双人交换日记**；
  - 隐私暗室：含照片与暗室加密语音。

### 4.2 全场景验收矩阵（`AC-01` ~ `AC-10`）

| 编号 | 验收场景 | 具体测试步骤 | 量化通过标准 | 必交证据 |
|---|---|---|---|---|
| **`AC-01`** | **瘦身防回归首验（ML Kit 识图非静默降级 + 音效 + 字体）** | 1. 实机安装 M5 包，通过系统相册导入 10 张人像/风景照并触发离线视觉索引；<br>2. 查看拾光聚类、带人像照片的裁剪焦点，以及原生日志/返回数据；<br>3. 检查首页纪念日大数字、看图暗房 EXIF 铭牌、拼图比例像素胶囊（`3:4 · 1080 × 1440`）、6 位连接码槽；<br>4. 触发相机快门、翻明信片、火漆揭晓与海浪环境音。 | 1. `OfflineVisionIndexController` 初始化与批处理返回 **`supported == true`**，含人像照实测 **`faceCount >= 1`**（严禁因 `try-catch` 悄悄降级为 `false`）；<br>2. `WithYouMono` 数字/拉丁/`° · × –` 对齐工整、零缺字方框或衬线跳变；<br>3. 全部 7 个 `.ogg` 音效与 `seaside_ambient.ogg` 发声正常。 | 人像识图返回截图/logcat、UI 排印截图、音效确认记录 |
| **`AC-02`** | **纯局域网纯净度与同签名原位覆盖升级** | 1. 逐屏检查同步中心、双人共管中心、设置抽屉全部子菜单；<br>2. 在装有同签名旧包（如 M4 同证书 `qaRelease` 路径或前序正式签名包）的手机执行 `adb install -r` 覆盖安装。 | 1. 全站 UI **0 网盘/云同步字样**（无坚果云/群晖/Nextcloud/WebDAV）；<br>2. 未配对态无局域网广播；<br>3. 覆盖升级后旧相册、暗室、悄悄话、红心、留声、纪念日与配对态 100% 完整保留，桌面仅 1 个图标。 | 同步页截图、`adb install -r` 输出与数据对比记录 |
| **`AC-03`** | **同 Wi-Fi / 热点自动秒连、VPN 抗干扰、6 位短码与断点续传队列** | 1. 已配对双机 A/B 同连家里 Wi-Fi，冷启 App 计时自动连线；<br>2. 关闭路由器 Wi-Fi，改 A 机开热点、B 机连热点测自动重连；<br>3. A 机开启 Clash/V2Ray TUN 模式测连接，并用 6 位短码手连；<br>4. A 机向共享相册发 30 张 15–25 MB 原图，点顶栏胶囊展开「传输明细队列」，途中关 B 机 Wi-Fi 5 秒断链，恢复后点单张重试；传图期间前台狂滑相册。 | 1. Wi-Fi 与热点切换无需重扫二维码，**1–3 秒内**自动加密握手连线；<br>2. 局域网广播不含明文设备名/ID；开 TUN 代理不误绑虚拟网段；6 位短码仅命中已配对当前端点；<br>3. 传输队列实时展示尝试次数、速率与 `X/30` 进度，断网恢复后**从已确认连续密文分片断点续传**；<br>4. 传图期间滑相册零卡顿无 OOM，接收端原图 SHA-256 与发送端 100% 一致。 | 连线秒表、队列展开截图、发送/接收两端原图 SHA-256 对比 |
| **`AC-04`** | **看图一键「投递到 TA 桌面」全链路（`F-07`）** | 1. B 机桌面添加 2×2、4×2、4×4 三种「与你同框」小组件；<br>2. A 机选已共享照点 `···` →「投递到 TA 桌面」，先输 16 字测截断拦截，再填 `≤15` 字小纸条（含复合 Emoji）发出；<br>3. B 机同步完成后观察桌面小组件并点击；<br>4. 将该照片设为隐藏或移入暗室后再观察 B 机桌面小组件。 | 1. 严格限制 ≤15 graphemes；<br>2. B 机三种小组件均渲染刚投递的照片与小纸条（A 机自身小组件不被自己发出动作反写）；<br>3. 点击 B 机小组件一步深链直达**该图明信片背面**；<br>4. 照片隐藏或移入暗室后，小组件即时清除该图绝不越权残留。 | B 机桌面小组件截图、点击直达背面录屏、隐藏撤回截图 |
| **`AC-05`** | **面对面局域网流式无损整库换机（`F-08`）** | 1. 旧机 A 准备：公开相册 + 国产 Live 实况 + 已缓存伴侣原图 + **单张图挂 ≥2 条留声与交换日记** + 纪念日 + 暗室照片与语音；新机 C 预置 1 本本地相册；<br>2. 旧机生成一次性换机码，新机扫码流式接收，**至 50% 时断网中断**；<br>3. 重生换机码（验证旧码失效）完整跑完传输（监控剩余存储空间）；<br>4. 新机上播放该图多条留声、核对交换日记，并将其移入暗室再移出。 | 1. 传输全程两端磁盘均**无双倍体积巨型归档落地**；<br>2. 50% 中断后新机原有 1 本测试相册完整无损；<br>3. 完整换机逐文件 SHA-256 与尾块 AEAD 校验通过后原子接管：伴侣原图转本地独立文件（缺原图即拦截），**单图 ≥2 条留声顺序完整连播且字节一致**，交换日记以只读本地历史呈现（无在线回执控件、无旧配对密钥、不重发 op），暗室进出后每条录音仍保留独立加密 ID 且不被误删。 | 中断前/后相册状态截图、新机连播 2 条留声及暗室进出日志 |
| **`AC-06`** | **离线智能成册与毫秒级多维快搜（`F-03` + `F-04`）** | 1. 导入同城近 30 天连续周末聚会照，回首页点/划建议卡，测重启持久化及勾选「共享给 TA」建册；<br>2. 点顶栏 🔍，分别测空输入单/多选胶囊（有悄悄话 / 有留声 / 双方比心 / 实况 / 城市）、多词交集（`海边 2025`、`猫 悄悄话`）；<br>3. 在仅单方点心/留言时点「双方比心」；搜索框开启状态下删除某图悄悄话。 | 1. 建议卡排除暗室/回收站/隐藏照，划走跨重启不复现；默认建私有册；<br>2. 快搜 100% 离线毫秒出结果；多词与胶囊取严格交集；<br>3. 单方互动**绝不**命中「双方比心」；删除悄悄话后陈旧 SQLite 命中即时清零消失。 | 建议卡截图、胶囊筛选截图、单方互动隔离截图 |
| **`AC-07`** | **120Hz 极致流畅度与内存水位基准（`P-01`~`P-04`, `P-07`, `P-09`, `A-04`）** | 1. 5,000+ 张图库下执行 `adb shell dumpsys gfxinfo com.withyou.couple_photo_prototype reset`；<br>2. 高速拖拽 `TimelineFastScrubber` 与连续快滑 15s；<br>3. 后台收 20 张 20MB 原图同时前台滑相册切 Tab；<br>4. 连进/退看图（双指缩放+下拉+3D翻面）、拼图与放映室 10 轮，采集 `dumpsys meminfo`。 | 1. 刷新率锁定 **120Hz**；<br>2. `gfxinfo` 滑动/转场 **帧耗时 P95 ≤ 8.33ms**（UI P95 ≤ 3.5ms，Raster P95 ≤ 4.0ms），快滑自动切换 120px 微缩层与模糊抑制，停稳 120ms 清晰复原；<br>3. 后台流式收图前台零卡顿，内存平稳无阶梯式泄漏，退出重型页后 `>=720px` 纹理即时释放，返回网格 Hero 零闪白。 | `gfxinfo framestats` 原始文本 + `meminfo` 10 轮采样表 |
| **`AC-08`** | **冷启动秒开与全屏显示/无障碍核验（`P-05` + 显示复核）** | 1. 5,000+ 图库（含暗室）强杀 5 轮执行 `adb shell am start -W -n com.withyou.couple_photo_prototype/.MainActivity` 并高速录屏首帧；<br>2. 实测首次冷启、横竖屏旋转、切后台返回及 1.5x 系统大字号。 | 1. 冷启动直出真画廊摘要 **≤ 350ms**；<br>2. 首帧及全过程 **100% 零暗室内容曝光**，无右侧裁切/半屏黑；<br>3. 热区均 `>= 44×44dp`，1.5x 大字号自适应双行不截断。 | 5 次 `am start -W` 输出、首帧录屏截图、大字号截图 |
| **`AC-09`** | **耗电、陀螺仪断电与平板时钟低刷省电（`P-03`, `P-06`, `P-08`）** | 1. 看图正面 → 翻至背面 → 翻回正面/退出，每步运行 `adb shell dumpsys sensorservice`；<br>2. 页内静止放置 10s 观察帧刷；<br>3. 平板横屏进全屏时钟，隐藏控台关秒数看刷新率，唤醒或退出复看；<br>4. 退后台锁屏静置 30 分钟抓 `dumpsys batterystats` / `power`。 | 1. 陀螺仪订阅严格呈 **正面 `0` → 背面 `1` → 正面/退出 `0`**；<br>2. 静止 5s 后全部 `.repeat()` 循环动画 100% 休眠；<br>3. 时钟静态态自动切 **30Hz / 60Hz**，交互/退出即复 **120Hz**；<br>4. 退后台 30 分钟 **0 残留 `WAKE_LOCK`**、0 前台服务耗电。 | `sensorservice` 3 阶段对比、平板刷新率实拍、`power` wakelock 输出 |
| **`AC-10`** | **拼图导出、明信片、挑图撤回与核心边界回归（`B-04`, `B-08`, `B-13`, `U-07/U-08`）** | 1. 拼图工坊选两张 `sync://` 伴侣照片合成高清入库并重启查看，测系统多图分享；<br>2. 看图页导出带悄悄话高清明信片到系统相册；<br>3. 双人默契挑图在最后一张及揭晓页点「撤回上一张」，相册内无日期老图测「全选当天」；<br>4. 省空间模式导国产实况图与普通静态大图；<br>5. A 机调快时间 +30 天后双端编辑，再调回真实时间重连；<br>6. 暗室批移入/移出 20 张图连点返回。 | 1. 双 `sync://` 拼图入库并跨重启可见、系统分享正常调起；<br>2. 明信片与拼图导出 EXIF 方向端正、色彩无损；<br>3. 挑图撤回真清票可重投；「全选当天」不误跨天；<br>4. Live 图保留动态轨与原声，静态大图正常省空间；<br>5. +30 天未来钟隔离不压正常端，校时重连 100% 收敛；<br>6. 暗室批处理公开/密文库严格一致无崩溃。 | 导出样图及系统相册校验、挑图撤回与 HLC 收敛前后对比图 |

---

## 五、执行顺序、门禁命令、风险矩阵与回退预案

### 5.1 标准 6 步执行顺序（严格串行卡点）

1. **`Phase 1` · 现场基线冻结检查**：确认 `D:\Codexapp\couple_photo_prototype` 与 `C:\Users\momo\Desktop\12.0\` 只读洁净，记录 `D:\Codexapp\.wt\feat-v12.0` 当前 `git status --short`。
2. **`Phase 2` · 实施 `P-10` 瘦身工程改动**：按 **低风险优先** 顺序落地：`S-03`（`WithYouMono` 离线去 Hinting 子集化）→ `S-05`（`kotlin/*.kotlin_builtins`、`version-control-info` 与 `dependenciesInfo` 清理）→ `S-04`（`proguard-rules.pro` 精准收敛）→ `S-01` / `S-02`（`build.gradle.kts` `merge*Assets` 未用人脸模型按档剔除与保留 `.tflite` 压缩策略），并补齐 `M5PackageSlimGateTest` 原生门禁单测。
3. **`Phase 3` · 全量代码与单元测试门禁**：依次跑通下节 `G-1` ~ `G-5` 全套自动化校验，零失败零跳过方可进入正式打包。
4. **`Phase 4` · 正式签名 R8 Release 构建与二进制冒烟（`G-6`）**：执行第三章脚本，确认 `APK <= 26,000,000` B、`versionCode = 5203`、17 项权限白名单、`dexdump` 存活、正式证书签名与双端 SHA-256 全部通过。
5. **`Phase 5` · 真机先卡点、后全量验收**：先在实体真机跑通 **`AC-01`（ML Kit 人脸 `supported == true` 非静默降级 + 音效 + 字体）**，通过后再全量推进 `AC-02` ~ `AC-10` 双机全场景验收；若 `AC-01` 触发静默降级，立即按 `S-01` 分级回退参数重打再验。
6. **`Phase 6` · 溯源归档交付**：生成 `A-05` 溯源出包单并交付最终正式 APK（`Desktop\12.0\` 仅放 `.apk`）。

### 5.2 全套自动化门禁命令（Windows PowerShell 5.1）

> **执行纪律**：全部命令在 `D:\Codexapp\.wt\feat-v12.0` 运行；使用 `;` 并检查 `$LASTEXITCODE`（严禁 `&&`）；6 套原生 `.ps1` 套件**必须串行执行**以防共用临时编译目录冲突。

#### 门禁 G-1：静态红线、纯局域网去网盘扫描、`A-02` 行数与 `flutter analyze`

```powershell
Set-Location 'D:\Codexapp\.wt\feat-v12.0'
D:\Android\Flutter\bin\flutter.bat analyze --no-pub
if ($LASTEXITCODE -ne 0) { throw "G-1 flutter analyze failed" }

# 1. 剥离注释检查 package:flutter/material.dart 命中必须为 0
$hitMaterial = Select-String -Path (Get-ChildItem lib, test -Recurse -Filter *.dart).FullName -Pattern 'package:flutter/material\.dart' |
  Where-Object { $_.Line -notmatch '^\s*(//|///|\*)' }
if ($hitMaterial) { $hitMaterial; throw "G-1 forbidden material.dart import found" }

# 2. 检查 lib/ 实际代码中禁用项（shrinkWrap: true / 裸 MaterialPageRoute / showSnackBar / Directory.systemTemp / 裸 showModalBottomSheet）
$hitShrink = Select-String -Path (Get-ChildItem lib -Recurse -Filter *.dart).FullName -Pattern '\bshrinkWrap\s*:\s*true\b' |
  Where-Object { $_.Line -notmatch '^\s*(//|///|\*)' }
if ($hitShrink) { $hitShrink; throw "G-1 forbidden shrinkWrap: true found" }

$hitBanned = Select-String -Path (Get-ChildItem lib -Recurse -Filter *.dart).FullName -Pattern '\b(MaterialPageRoute|Directory\.systemTemp)\b|\bshowSnackBar\s*\(' |
  Where-Object { $_.Line -notmatch '^\s*(//|///|\*)' }
if ($hitBanned) { $hitBanned; throw "G-1 forbidden navigation/toast/temp API found" }

# 3. 检查 lib/pages/ 与 lib/widgets/ 可见网盘文案命中必须为 0
$hitCloud = Select-String -Path (Get-ChildItem lib\pages, lib\widgets -Recurse -Filter *.dart).FullName -Pattern '坚果云|群晖|Nextcloud|自定义网盘|备用通道|云端同步|云盘'
if ($hitCloud) { $hitCloud; throw "G-1 forbidden cloud/webdav copy found in UI" }
```

#### 门禁 G-2：7 套 M3 定向回归家族 + V12 M1~M4 专项与排印回归

```powershell
Set-Location 'D:\Codexapp\.wt\feat-v12.0'
D:\Android\Flutter\bin\flutter.bat test --no-pub -j 2 -r compact `
  test/v12_m2_fluidity_and_memory_test.dart `
  test/v11_9_sync_page_ux_simplification_test.dart `
  test/v5_postcard_export_test.dart `
  test/v72_stability_regression_test.dart `
  test/v62_adversarial_ui_and_e2e_test.dart `
  test/v62_rituals_bgm_and_polish_test.dart `
  test/v10_viewer_theater_and_craft_test.dart `
  test/v11_6_collage_bounding_box_test.dart `
  test/v11_6_fluted_glass_veil_test.dart `
  test/v11_6_otp_and_vault_veil_test.dart `
  test/v11_6_sailing_chapter_track_test.dart `
  test/v11_6_wax_delivery_glow_test.dart `
  test/v12_m1_bug_remediation_test.dart `
  test/v12_m3_ux_simplification_test.dart `
  test/v12_m4_features_test.dart `
  test/v12_m4_review_fixes_test.dart `
  test/v90_m2_typography_optics_and_theme_test.dart
if ($LASTEXITCODE -ne 0) { throw "G-2 directed Flutter regression failed" }
```

#### 门禁 G-3：全量 Flutter 测试（基线 `1,060+` 用例，0 失败 0 跳过）

```powershell
Set-Location 'D:\Codexapp\.wt\feat-v12.0'
D:\Android\Flutter\bin\flutter.bat test --no-pub -j 2 -r expanded
if ($LASTEXITCODE -ne 0) { throw "G-3 full flutter test failed" }
```

#### 门禁 G-4：6 套原生 PowerShell 门禁（串行执行，基线 `712+` 断言全绿）

```powershell
Set-Location 'D:\Codexapp\.wt\feat-v12.0'
$psGates = @(
  'test/native_v11_core_test.ps1',
  'test/native_v11_r1_couple_sync_test.ps1',
  'test/native_v11_transport_test.ps1',
  'test/native_motion_parser_test.ps1',
  'test/native_backup_archive_test.ps1',
  'test/native_v70_vault_and_tx_test.ps1'
)
foreach ($g in $psGates) {
  Write-Host ">>> Running $g"
  powershell -NoProfile -ExecutionPolicy Bypass -File $g
  if ($LASTEXITCODE -ne 0) { throw "G-4 native gate failed: $g (exit=$LASTEXITCODE)" }
}
```

#### 门禁 G-5：Android 离线单测、签名拦截演练与 Debug/Release Merged Manifest 校验

```powershell
# 1. 无密钥状态下验证正式签名保护守卫必须按预期失败拦截（B-01）
Push-Location 'D:\Codexapp\.wt\feat-v12.0\android'
try {
  Remove-Item Env:WITHYOU_ALLOW_DEBUG_SIGNED_RELEASE -ErrorAction SilentlyContinue
  if (-not (Test-Path 'key.properties')) {
    .\gradlew.bat :app:verifyProductionReleaseSigning --no-daemon --offline "-Pkotlin.incremental=false" "-Dkotlin.compiler.execution.strategy=in-process"
    if ($LASTEXITCODE -eq 0) { throw "B-01 signing guard failed to block missing keystore!" }
    Write-Output "[PASS] B-01 verifyProductionReleaseSigning blocked unconfigured release as expected."
  }

  # 2. 离线 Gradle JUnit 单测（19+ 用例 + 新增 M5 瘦身门禁单测）与双变体 Manifest 合并
  .\gradlew.bat :app:testDebugUnitTest :app:processDebugMainManifest :app:processReleaseMainManifest `
    --rerun-tasks --no-daemon --offline `
    "-Pkotlin.incremental=false" `
    "-Dkotlin.compiler.execution.strategy=in-process"
  if ($LASTEXITCODE -ne 0) { throw "G-5 offline Gradle unit/manifest gate failed" }
} finally {
  Pop-Location
}
```

> 执行完 `G-5` 后，使用第三章 3.4 节第 3–5 步的 XML 校验逻辑对 **Debug** 和 **Release** 两份合并 `AndroidManifest.xml` 同时完成 17 项权限白名单、`12.0.0+3203`、`allowBackup="false"`、`usesCleartextTraffic="false"`、`0 FOREGROUND_SERVICE` 与 `0` 遥测审计。

### 5.3 风险矩阵与快速回退预案

| 编号 | 风险描述 | 严重度 | 检测信号 | 秒级回退操作 |
|---|---|---|---|---|
| **R-M5-01** | `S-01` 裁剪 Tier-1B/1C 模型后，`libface_detector_v2_jni.so` C++ 初始化做文件存在性预开检验，被 `OfflineVisionIndexController.kt:268` `try-catch` 吞掉导致 **`mlKitSupported = false` 静默降级** | **P0** | 真机 `AC-01` 返回 `supported=false` 或人像 `faceCount=0` | 降档 `-PwithyouSlimFaceModelsTier=tier1ab`（保留 `LMprec_600.emd` 与 `BCL*.emd`，仍省 `2.56 MB`）或 `tier1a_contours`（省 `2.25 MB`），成包仍稳低于 `25.6 MB` |
| **R-M5-02** | 正式发布签名证书与老手机上 QA 测试包证书不一致，导致 `INSTALL_FAILED_UPDATE_INCOMPATIBLE` | **P0** | `adb install -r` 报签名冲突 | 切 `:app:assembleQaRelease` 验证 QA 同签名升级；正式证书首次切换前先走 **F-08 面对面换机 / `.withyou` 备份迁移** |
| **R-M5-03** | 资源压缩配置误压 `resources.arsc` 或 `assets/audio/*.ogg`，造成 Android 16 拒装或音效/环境音全哑 | **P1** | ZIP 条目扫描显示 `CompressedLength < Length` 或安装报 `RESOURCES_ARSC_COMPRESSED` | 立即回退 `S-02`（恢复默认不压缩规则，仅靠 `S-01` 仍稳定 `< 25.5 MB`） |
| **R-M5-04** | `S-04` 收窄 `proguard-rules.pro` 导致 R8 裁掉反射类、JNI 回调或 `dexdump` 58 类 / `WorkDatabase_Impl.<init>()V` | **P1** | `dexdump` 门禁或 `M1NativeGateTest` 失败、相机/WorkManager 崩溃 | `git checkout -- android/app/proguard-rules.pro` 全量恢复或仅恢复对应模块规则（R8 仅作加分项，非达标必需） |
| **R-M5-05** | `S-03` `WithYouMono` 裁剪漏掉相机厂商特殊标点或特性表损坏 | **P2** | `v90_m2_typography_optics_and_theme_test.dart` 失败或真机 EXIF 等宽错位 | `git checkout -- assets/fonts/WithYouMono-*.ttf`（仅回退 `~18 KB`） |

---

## 六、角色分工与交付物证据契约

### 6.1 执行方：`GPT-6.3-Astra`（中等思考 / `medium`）

- **核心职责**：
  1. 在 `D:\Codexapp\.wt\feat-v12.0` 内按第二章落实 `S-01` ~ `S-06` 瘦身改动，严守只读边界（不触碰 `D:\Codexapp\couple_photo_prototype` 与 `C:\Users\momo\Desktop\12.0\`）；
  2. 新增原生 JUnit 门禁测试（例如 `M5PackageSlimGateTest.kt`），校验资产白名单剔除逻辑、保留模型及 `openFd` 音频未压缩约束；
  3. 确保 `G-1` ~ `G-5` 一次性跑绿后，执行正式签名 `12.0.0+3203`（`arm64-v8a` `versionCode = 5203`）R8 Release 打包与 `A-05` 溯源记录。
- **必须提交的 7 项硬证据**：
  1. **变更清单**：`git status --short` 与 `git diff --stat`（证明主仓 `couple_photo_prototype` 未修改、`Desktop\12.0\` 零文档）；
  2. **包体前后对比表**：瘦身前（`27,775,137` B）vs 瘦身后 9 大分类与 Top 15 条目压缩字节对比，证明 **`Length <= 26,000,000` B**；
  3. **字体裁剪对比证据**：`WithYouMono-{Regular,Medium,SemiBold}.ttf` 裁剪前后精确字节数、字形数及 `GSUB` `tnum` 表校验结果；
  4. **`aapt2` 清单摘要**：`aapt2 dump badging` 与 `aapt2 dump permissions` 原始输出（核实 `versionCode='5203'`、`versionName='12.0.0'`、单 `arm64-v8a`、17 项权限白名单）；
  5. **`dexdump` R8 存活审计**：扫描到的 DEX 数、总类数、58 个必活原生/Manifest 类及 `WorkDatabase_Impl.<init>()V` 全部存活输出；
  6. **正式签名指纹证据**：`apksigner verify --verbose --print-certs` 完整输出与签名证书 SHA-256（证明绝非 debug 测试证书）；
  7. **`A-05` 溯源指纹**：绑定 `Git HEAD`、构建源 APK 与最终交付 APK 双端精确 `SHA-256`（`MATCH=True`）。

### 6.2 测试方：`低智能度模型`（独立复验与双机真机验收）

- **权限铁律**：**零业务代码修改权限**（不得自行修改源码、不得删减/放宽任何门禁断言）。任何门禁失败或真机异常必须保留原始日志与复现步骤直接退回 `GPT-6.3-Astra`。
- **必须提交的 6 项硬证据**：
  1. **自动化门禁独立复跑报告**：G-1 `flutter analyze`（0 issues）、G-2 17 套定向/专项回归（全绿）、G-3 全量 `flutter test`（`1,060+` 用例 0 failed / 0 skipped）、G-4 6 套原生 `.ps1`（`712+` 断言全绿）、G-5 离线 Gradle 单测（`19+` 全绿）的原始终端汇总与退出码；
  2. **双变体 Manifest 合规核对表**：Debug & Release 两份合并 `AndroidManifest.xml` 17 项权限逐条打勾核对结果、`allowBackup="false"`、`usesCleartextTraffic="false"`、`0 FOREGROUND_SERVICE`、`0 datatransport` 审计日志；
  3. **APK 黑盒包体抽检表**：核实总字节 `<= 26,000,000` B，`resources.arsc`、`assets/audio/*.ogg`、`baseline.prof*` 均为 `STORED`，`models_bundled/` 仅含当前分档允许的保留模型；
  4. **`AC-01` 防静默降级首验硬证据**：真机实测人脸照片执行离线识图的原生日志或 UI/诊断返回，明确证明 **`supported == true` 且 `faceCount >= 1`**，同时提供音效发声与 `WithYouMono` 实机截图；
  5. **双机局域网全场景验收记录（`AC-02` ~ `AC-06`、`AC-10`）**：包括同 Wi-Fi/热点自动连线秒数、TUN 代理抗干扰与 6 位短码连通截图、断点续传队列与 25 MB 原图两端 SHA-256 一致记录、投递到 TA 桌面小组件渲染与点击直达背面录屏/截图、F-08 面对面换机 50% 中断保护及“单图双留声顺序连播 + 历史交换日记只读保留 + 暗室进出”核验记录；
  6. **120Hz 性能、冷启与功耗量化报表（`AC-07` ~ `AC-09`）**：5 次 `am start -W` 冷启动耗时均值与最大值（`<= 350ms`）、`dumpsys gfxinfo ... framestats` P95 帧耗时（`<= 8.33ms`）、10 轮进退重型页 `meminfo` 曲线、`dumpsys sensorservice` 正面/背面/退出三阶段陀螺仪计数（`0 -> 1 -> 0`）及平板时钟低刷切换实拍。
