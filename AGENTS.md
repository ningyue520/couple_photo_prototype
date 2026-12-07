# Couple Photo Prototype

- This is the Flutter and Android prototype for 与你同框. Use Flutter 3.50.1 and Dart 3.14.0 from `D:/Android/Flutter/bin`.
- `lib/models`, `lib/services`, `lib/utils`, `assets/data`, and Android host code contain the V3 backend. Coordinate concurrent work using the ownership list in the desktop V3 backend spec.
- Use `package:material_ui/material_ui.dart` for Material APIs. Keep existing public Dart APIs and platform channel names compatible.
- Run `flutter analyze`, `flutter test`, and an Android build before reporting Android host changes as verified. Report hardware behavior separately when hardware is unavailable.

## V3 backend acceptance

The desktop `couple_photo_v3_backend_for_gpt.md` is the API contract. It is the current source for repository location and file ownership.

1. Load and cache all nine manifest entries. Test the palette clamps, fallback colors, and interpolation boundaries.
2. Preserve legacy interaction state and listener behavior. Test per-photo counts, debounced writes, explicit flush, and safe writes when requests overlap.
3. Reuse bounded decode providers and schedule preloads at idle priority. Test cache configuration and page disposal.
4. Keep native commands compatible. Verify Android compilation for atomic background storage, asynchronous audio, display selection, tilt lifecycle, and haptic fallback.
5. Run the existing widget suite alongside the new backend suite. Keep frontend edits out of the backend change.

## V8 / V9 / V10 Release 防闪退对抗门禁与 APK 归档规范

- 交付 Release APK 前严禁只测 Debug：必须对最终 APK 内 `classes*.dex` 做 `dexdump` 实检，确认 `RoomDatabase`/`WorkDatabase_Impl.<init>()`/`ListenableWorker`/`InputMerger`/`Initializer` 与全部 Manifest 声明类未被 AGP R8 Full Mode 裁删；同步通过 `flutter analyze`、全量 `flutter test`、Debug+Release Merged Manifest 离线合规门禁与全栈红队对抗审查（有 `adb` 在线设备时须实装验冷启动零崩溃）。
- 整个 V8 迭代周期内，每次构建通过门禁的 APK 必须复制到 `C:\Users\momo\Desktop\8.0\`（不覆盖旧包），命名必须清晰体现构建时间与本次修改内容：`与你同框_V8.0_<阶段与核心修改摘要>_<YYYYMMDD_HHmm>.apk`。
- 整个 V9 迭代周期内，每次构建通过门禁的 APK 必须复制到 `C:\Users\momo\Desktop\9.0\`（不覆盖旧包），命名：`与你同框_V9.0_<阶段与核心修改摘要>_<YYYYMMDD_HHmm>.apk`；实机交付统一采用单架构 `arm64-v8a` Release 构建以严控包体。
- 整个 V10 迭代周期内，每次构建通过门禁的 APK 必须复制到 `C:\Users\momo\Desktop\10.0\`（不覆盖旧包），命名：`与你同框_V10.0_<阶段与核心修改摘要>_<YYYYMMDD_HHmm>.apk`；保持原 `applicationId` 兼容老机覆盖安装，统一采用单架构 `arm64-v8a` Release 构建并由 `scripts/verify_v10_release.ps1` 全量校验。
- 整个 V11 迭代周期内，每次构建通过门禁的 APK 必须复制到 `C:\Users\momo\Desktop\11.0\`（不覆盖旧包），命名：`与你同框_V11.0_<阶段与核心修改摘要>_<YYYYMMDD_HHmm>.apk`；保持原 `applicationId` 兼容老机覆盖安装，统一采用单架构 `arm64-v8a` Release 构建并由 `scripts/verify_v11_release.ps1` 全量校验。V11 起允许按需声明双人实时共管所需的 `INTERNET` / `ACCESS_NETWORK_STATE` / `ACCESS_WIFI_STATE` / `CHANGE_WIFI_MULTICAST_STATE`，但严格维持 `allowBackup="false"`、零 `FOREGROUND_SERVICE`、零第三方遥测组件、单人未配对 0 外联、全链路 E2EE 零知识加密与暗室（Vault）物理隔离不入同步队列。
