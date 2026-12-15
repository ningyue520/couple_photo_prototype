# Flutter & JNI / MethodChannel 反射保活
-keep class io.flutter.app.** { *; }
-keep class io.flutter.plugin.** { *; }
-keep class io.flutter.util.** { *; }
-keep class io.flutter.view.** { *; }
-keep class io.flutter.embedding.android.FlutterActivity { *; }
-keep class io.flutter.embedding.engine.** { *; }
-keep class io.flutter.plugins.** { *; }
-dontwarn io.flutter.embedding.**
-dontwarn io.flutter.plugin.**

# 本应用 Activity、原生通道控制器、桌面小组件、Worker 与广播接收器保活
-keep class com.withyou.couple_photo_prototype.MainActivity { *; }
-keep class com.withyou.couple_photo_prototype.VaultMediaDataSource { *; }
-keep class com.withyou.couple_photo_prototype.VaultCryptoEngine { *; }
-keep class com.withyou.couple_photo_prototype.VaultCryptoEngine$** { *; }
-keep class com.withyou.couple_photo_prototype.VaultTransferJournalEngine { *; }
-keep class com.withyou.couple_photo_prototype.VaultTransferJournalEngine$** { *; }
-keep class com.withyou.couple_photo_prototype.VaultSecurityController { *; }
-keep class com.withyou.couple_photo_prototype.VaultSecurityController$** { *; }
-keep class com.withyou.couple_photo_prototype.Wye1CryptoStream { *; }
-keep class com.withyou.couple_photo_prototype.Wye1CryptoStream$** { *; }
-keep class com.withyou.couple_photo_prototype.BackupArchiveEngine { *; }
-keep class com.withyou.couple_photo_prototype.BackupArchiveEngine$** { *; }
-keep class com.withyou.couple_photo_prototype.BackupArchiveController { *; }
-keep class com.withyou.couple_photo_prototype.MediaImportController { *; }
-keep class com.withyou.couple_photo_prototype.MediaFingerprintAndThumbEngine { *; }
-keep class com.withyou.couple_photo_prototype.MediaFingerprintAndThumbEngine$** { *; }
-keep class com.withyou.couple_photo_prototype.AudioImportController { *; }
-keep class com.withyou.couple_photo_prototype.PostcardExportController { *; }
-keep class com.withyou.couple_photo_prototype.MotionVideoPlayerController { *; }
-keep class com.withyou.couple_photo_prototype.LocalMediaGalleryController { *; }
-keep class com.withyou.couple_photo_prototype.RitualsWidgetController { *; }
-keep class com.withyou.couple_photo_prototype.RitualReminderWorker { *; }
-keep class com.withyou.couple_photo_prototype.BootCompletedReceiver { *; }
-keep class com.withyou.couple_photo_prototype.BaseWithYouAppWidgetProvider { *; }
-keep class com.withyou.couple_photo_prototype.WithYouWidget2x2Provider { *; }
-keep class com.withyou.couple_photo_prototype.WithYouWidget4x2Provider { *; }
-keep class com.withyou.couple_photo_prototype.WithYouWidget4x4Provider { *; }
-keep class com.withyou.couple_photo_prototype.OverlayCameraController { *; }
-keep,allowshrinking,allowoptimization class com.withyou.couple_photo_prototype.OverlayCameraMath { *; }
-keep class com.withyou.couple_photo_prototype.OverlayComposeEngine { *; }
-keep,allowshrinking,allowoptimization class com.withyou.couple_photo_prototype.OverlayComposeMath { *; }
-keep,allowshrinking,allowoptimization class com.withyou.couple_photo_prototype.OverlayComposeMath$** { *; }
-keep class com.withyou.couple_photo_prototype.OfflineVisionIndexController { *; }
-keep class com.withyou.couple_photo_prototype.LibrarySearchIndexDb { *; }
-keep class com.withyou.couple_photo_prototype.VisionLabelMapper { *; }
-keep class com.withyou.couple_photo_prototype.SearchIndexTokenizer { *; }
-keep class com.withyou.couple_photo_prototype.WaxEnvelopeCrypto { *; }
-keep class com.withyou.couple_photo_prototype.WaxEnvelopeController { *; }
-keep class com.withyou.couple_photo_prototype.VoiceNoteController { *; }
-keep class com.withyou.couple_photo_prototype.VoiceNoteSupport { *; }
-keep class com.withyou.couple_photo_prototype.VoiceWaveformExtractor { *; }
-keep,allowshrinking,allowoptimization class com.withyou.couple_photo_prototype.VoiceNoteControllerFileExtKt { *; }
-keep class com.withyou.couple_photo_prototype.WidgetSnapshotSupport { *; }
-keep class com.withyou.couple_photo_prototype.WithYouWidgetRenderer { *; }
-keep class com.withyou.couple_photo_prototype.StorageMaintenanceGate { *; }
-keep class com.withyou.couple_photo_prototype.LibraryStateDb { *; }
-keep class com.withyou.couple_photo_prototype.LibraryStateDb$** { *; }
-keep,allowshrinking,allowoptimization class com.withyou.couple_photo_prototype.LibraryStateWalSpec { *; }
-keep class com.withyou.couple_photo_prototype.HapticCompositionEngine { *; }
-keep class com.withyou.couple_photo_prototype.HapticCueCatalog { *; }
-keep class com.withyou.couple_photo_prototype.HapticThrottleGate { *; }
-keep class com.withyou.couple_photo_prototype.LaunchIntentRules { *; }
-keep class com.withyou.couple_photo_prototype.LaunchIntentParser { *; }
-keep class com.withyou.couple_photo_prototype.BackupArchivePolicy { *; }
-keep class com.withyou.couple_photo_prototype.VaultCryptoPrimitives { *; }
-keep class com.withyou.couple_photo_prototype.MotionPhotoParser { *; }
-keep class com.withyou.couple_photo_prototype.LunarCalendarEngine { *; }
-keep class com.withyou.couple_photo_prototype.ErrorClassifier { *; }

# V11.0 端到端加密、关系型 WAL 底座、缩略图金字塔与双通道原生传输引擎保活
-keep class com.withyou.couple_photo_prototype.X25519Pure { *; }
-keep class com.withyou.couple_photo_prototype.X25519Pure$** { *; }
-keep class com.withyou.couple_photo_prototype.CoupleCryptoEngine { *; }
-keep class com.withyou.couple_photo_prototype.CoupleCryptoEngine$** { *; }
-keep class com.withyou.couple_photo_prototype.SyncSecurityGuard { *; }
-keep,allowshrinking,allowoptimization class com.withyou.couple_photo_prototype.LibraryRelationalSpec { *; }
-keep,allowshrinking,allowoptimization class com.withyou.couple_photo_prototype.LibraryRelationalSpec$** { *; }
-keep class com.withyou.couple_photo_prototype.LibraryRelationalDb { *; }
-keep,allowshrinking,allowoptimization class com.withyou.couple_photo_prototype.ThumbPyramidSpec { *; }
-keep,allowshrinking,allowoptimization class com.withyou.couple_photo_prototype.ThumbPyramidSpec$** { *; }
-keep class com.withyou.couple_photo_prototype.ThumbPyramidCache { *; }
-keep,allowshrinking,allowoptimization class com.withyou.couple_photo_prototype.LanSyncProtocolSpec { *; }
-keep,allowshrinking,allowoptimization class com.withyou.couple_photo_prototype.LanSyncProtocolSpec$** { *; }
-keep class com.withyou.couple_photo_prototype.LanSyncProtocolCodec { *; }
-keep class com.withyou.couple_photo_prototype.LanSyncProtocolDiscovery { *; }
-keep class com.withyou.couple_photo_prototype.LanSyncServerController { *; }
-keep class com.withyou.couple_photo_prototype.LanSyncServerController$** { *; }
-keep,allowshrinking,allowoptimization class com.withyou.couple_photo_prototype.LanSyncServerSessionExtKt { *; }
-keep,allowshrinking,allowoptimization class com.withyou.couple_photo_prototype.LanSyncServerInboundExtKt { *; }
-keep,allowshrinking,allowoptimization class com.withyou.couple_photo_prototype.LanSyncServerDiscoveryExtKt { *; }
-keep class com.withyou.couple_photo_prototype.LanSyncNetworkHelpers { *; }
-keep,allowshrinking,allowoptimization class com.withyou.couple_photo_prototype.CoupleSyncChannelSpec { *; }
-keep,allowshrinking,allowoptimization class com.withyou.couple_photo_prototype.CoupleSyncChannelSpec$** { *; }
-keep class com.withyou.couple_photo_prototype.EventChannelSubscriptionGate { *; }
-keep class com.withyou.couple_photo_prototype.EventChannelSubscriptionGate$** { *; }
-keep class com.withyou.couple_photo_prototype.CoupleSyncChannelController { *; }
-keep class com.withyou.couple_photo_prototype.CoupleSyncChannelController$** { *; }
-keep,allowshrinking,allowoptimization class com.withyou.couple_photo_prototype.CoupleSyncChannelCryptoExtKt { *; }
-keep,allowshrinking,allowoptimization class com.withyou.couple_photo_prototype.CoupleSyncChannelSecurityExtKt { *; }
-keep,allowshrinking,allowoptimization class com.withyou.couple_photo_prototype.CoupleSyncChannelDbAndMediaExtKt { *; }
-keep,allowshrinking,allowoptimization class com.withyou.couple_photo_prototype.CoupleSyncChannelLanExtKt { *; }
-keep,allowshrinking,allowoptimization class com.withyou.couple_photo_prototype.CoupleSyncChannelEventsExtKt { *; }

# V11.1 纯离线轻量 ZXing Core 扫码引擎保活（仅保留扫码解码核心与被引用的 qrcode 路径，allowshrinking 让 R8 彻底剔除未用的 Encoder/1D/PDF417/Aztec/DataMatrix）
-keep class com.withyou.couple_photo_prototype.QrScannerController { *; }
-keep class com.withyou.couple_photo_prototype.QrScannerController$** { *; }
-keep class com.withyou.couple_photo_prototype.QrScannerSpec { *; }
-keep class com.withyou.couple_photo_prototype.QrScannerSpec$** { *; }
-keep class com.google.zxing.qrcode.QRCodeReader {
    public <init>();
    public com.google.zxing.Result decode(...);
    public void reset();
}
-keep,allowshrinking class com.google.zxing.qrcode.** { *; }
-keep,allowshrinking class com.google.zxing.BinaryBitmap { *; }
-keep,allowshrinking class com.google.zxing.DecodeHintType { *; }
-keep,allowshrinking class com.google.zxing.LuminanceSource { *; }
-keep,allowshrinking class com.google.zxing.PlanarYUVLuminanceSource { *; }
-keep,allowshrinking class com.google.zxing.RGBLuminanceSource { *; }
-keep,allowshrinking class com.google.zxing.Result { *; }
-keep,allowshrinking class com.google.zxing.common.HybridBinarizer { *; }
-keep,allowshrinking class com.google.zxing.common.GlobalHistogramBinarizer { *; }

# ML Kit Bundled（离线端侧识图 image-labeling:17.0.9 + face-detection:16.1.7）精准反射与 JNI 保活
# 注：官方 consumer rules 已保活 UsedByNative/UsedByReflection/native/proto 字段，此处仅做 R8 Full Mode 最小精准加固，
# 避免通配符 `com.google.android.gms.internal.mlkit_** { *; }` 强行保活 4500+ 未用内部类导致 DEX 膨胀。
-keep class * implements com.google.firebase.components.ComponentRegistrar {
    public <init>(...);
    public java.util.List getComponents();
}
-keep @com.google.android.apps.common.proguard.UsedByNative class * { *; }
-keep @com.google.android.apps.common.proguard.UsedByReflection class * { *; }
-keepclassmembers class * {
    @com.google.android.apps.common.proguard.UsedByNative *;
    @com.google.android.apps.common.proguard.UsedByReflection *;
}
-keepclassmembers class * extends com.google.android.gms.internal.mlkit_vision_face_bundled.zzuw {
    <fields>;
}
-keepclassmembers class * extends com.google.android.gms.internal.mlkit_vision_internal_vkp.zzbel {
    <fields>;
}
# Keep the bundled OCR pipeline JNI and registrar names for release builds.
-keep class com.google.android.libraries.vision.visionkit.pipeline.alt.NativePipelineImpl { *; }
-keep class com.google.mlkit.vision.text.internal.TextRegistrar { *; }
-keep class com.google.mlkit.vision.text.chinese.ChineseTextRecognizerOptions { *; }
-dontwarn com.google.mlkit.**
-dontwarn com.google.android.gms.internal.mlkit_**
-dontwarn com.google.android.libraries.vision.**
-dontwarn org.tensorflow.lite.**
-dontwarn com.google.firebase.components.**

# AndroidX CameraX 1.4.2 反射入口与 Camera2 配置精准保活（严防 R8 Full Mode 裁删 DefaultProvider 构造器与 Quirk）
-keep class androidx.camera.core.CameraXConfig$Provider { *; }
-keep class * implements androidx.camera.core.CameraXConfig$Provider { *; }
-keep class androidx.camera.camera2.Camera2Config$DefaultProvider { *; }
-keep,allowshrinking class ** extends androidx.camera.core.impl.Quirk { *; }

# AndroidX Room / WorkManager / App Startup 保活（彻底防御 AGP 9.x R8 Full Mode 裁删/重命名抽象基类、反射构造器与 Worker/DAO 实现）
-keep class androidx.room.RoomDatabase { *; }
-keep class * extends androidx.room.RoomDatabase { *; }
-keep class androidx.work.impl.WorkDatabase { *; }
-keep class androidx.work.impl.WorkDatabase_Impl { *; }
-keep class androidx.work.impl.WorkDatabase_AutoMigration* { *; }
-keep class androidx.work.impl.model.** { *; }
-keep class androidx.work.ListenableWorker { *; }
-keep class androidx.work.Worker { *; }
-keep class androidx.work.CoroutineWorker { *; }
-keep class * extends androidx.work.ListenableWorker { *; }
-keep class androidx.work.InputMerger { *; }
-keep class * extends androidx.work.InputMerger { *; }
-keep class androidx.work.WorkerParameters { *; }
-keep class androidx.work.WorkManagerInitializer { *; }
-keep class androidx.startup.InitializationProvider { *; }
-keep class androidx.startup.Initializer { *; }
-keep class * extends androidx.startup.Initializer { *; }
-keep class * implements androidx.startup.Initializer { *; }

# AndroidX BiometricPrompt & Fragment 反射保活
-keep class androidx.biometric.** { *; }
-keepclassmembers class * extends androidx.fragment.app.Fragment {
    public <init>();
}
-keepclassmembers class * extends androidx.lifecycle.ViewModel {
    public <init>(...);
}

# AndroidX ExifInterface & Android MediaMetadataRetriever
-keep class androidx.exifinterface.media.ExifInterface { *; }
-keep class android.media.MediaMetadataRetriever { *; }
-keep class android.media.MediaDataSource { *; }
