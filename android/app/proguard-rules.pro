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

# 1. Manifest 注册组件（Activity / Worker / BroadcastReceiver / AppWidgetProvider）保活
-keep class com.withyou.couple_photo_prototype.MainActivity { *; }
-keep class com.withyou.couple_photo_prototype.RitualReminderWorker { *; }
-keep class com.withyou.couple_photo_prototype.BootCompletedReceiver { *; }
-keep class com.withyou.couple_photo_prototype.BaseWithYouAppWidgetProvider { *; }
-keep class com.withyou.couple_photo_prototype.WithYouWidget2x2Provider { *; }
-keep class com.withyou.couple_photo_prototype.WithYouWidget4x2Provider { *; }
-keep class com.withyou.couple_photo_prototype.WithYouWidget4x4Provider { *; }

# 2. 生产代码显式 Class.forName 反射调用目标精准保活
# - MediaImportController & VaultSecurityController -> WithYouWidgetRenderer.INSTANCE.evictThumbForSourcePath(Context, String)
# - BackupArchiveController -> VaultSecurityController.Companion.markCrossDeviceMigrationPending(Context)
# - BackupArchiveController -> LibraryStateDb.Companion.clearAllForContext(Context)
-keep class com.withyou.couple_photo_prototype.WithYouWidgetRenderer {
    public static final com.withyou.couple_photo_prototype.WithYouWidgetRenderer INSTANCE;
    public void evictThumbForSourcePath(android.content.Context, java.lang.String);
}
-keep class com.withyou.couple_photo_prototype.VaultSecurityController {
    public static final com.withyou.couple_photo_prototype.VaultSecurityController$Companion Companion;
    public static void markCrossDeviceMigrationPending(android.content.Context);
}
-keep class com.withyou.couple_photo_prototype.VaultSecurityController$Companion {
    public void markCrossDeviceMigrationPending(android.content.Context);
}
-keep class com.withyou.couple_photo_prototype.LibraryStateDb {
    public static final com.withyou.couple_photo_prototype.LibraryStateDb$Companion Companion;
    public static void clearAllForContext(android.content.Context);
}
-keep class com.withyou.couple_photo_prototype.LibraryStateDb$Companion {
    public void clearAllForContext(android.content.Context);
}

# 3. 发布门禁（scripts/verify_v12_release.ps1）核心引擎类描述符保活（仅保留类描述符，允许 R8 裁剪与优化未用内部成员和内部类）
-keep class com.withyou.couple_photo_prototype.HapticCompositionEngine
-keep class com.withyou.couple_photo_prototype.VaultCryptoEngine
-keep class com.withyou.couple_photo_prototype.VaultTransferJournalEngine
-keep class com.withyou.couple_photo_prototype.BackupArchiveEngine
-keep class com.withyou.couple_photo_prototype.Wye1CryptoStream
-keep class com.withyou.couple_photo_prototype.X25519Pure
-keep class com.withyou.couple_photo_prototype.SyncSecurityGuard
-keep class com.withyou.couple_photo_prototype.CoupleCryptoEngine
-keep class com.withyou.couple_photo_prototype.LibraryRelationalDb
-keep class com.withyou.couple_photo_prototype.ThumbPyramidCache
-keep class com.withyou.couple_photo_prototype.LanSyncServerController
-keep class com.withyou.couple_photo_prototype.CoupleSyncChannelController
-keep class com.withyou.couple_photo_prototype.QrScannerController
-keep class com.withyou.couple_photo_prototype.QrScannerSpec
-keep class com.withyou.couple_photo_prototype.MotionPhotoParser

# 4. 纯离线轻量 ZXing Core 扫码引擎保活（仅保留扫码解码核心与被引用的 qrcode 路径，allowshrinking 让 R8 彻底剔除未用编码器与 1D 格式）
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

# 5. ML Kit Bundled（离线端侧识图 image-labeling + face-detection + OCR）精准反射与 JNI 保活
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
-keep class com.google.android.libraries.vision.visionkit.pipeline.alt.NativePipelineImpl { *; }
-keep class com.google.mlkit.vision.text.internal.TextRegistrar { *; }
-keep class com.google.mlkit.vision.text.chinese.ChineseTextRecognizerOptions { *; }
-dontwarn com.google.mlkit.**
-dontwarn com.google.android.gms.internal.mlkit_**
-dontwarn com.google.android.libraries.vision.**
-dontwarn org.tensorflow.lite.**
-dontwarn com.google.firebase.components.**

# 6. AndroidX CameraX 反射入口与 Camera2 配置精准保活
-keep class androidx.camera.core.CameraXConfig$Provider { *; }
-keep class * implements androidx.camera.core.CameraXConfig$Provider { *; }
-keep class androidx.camera.camera2.Camera2Config$DefaultProvider { *; }
-keep,allowshrinking class ** extends androidx.camera.core.impl.Quirk { *; }

# 7. AndroidX Room / WorkManager / App Startup 保活（防御 AGP 9.x R8 Full Mode 裁删构造器与 Worker）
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

# 8. AndroidX BiometricPrompt & Fragment 反射保活
-keep class androidx.biometric.** { *; }
-keepclassmembers class * extends androidx.fragment.app.Fragment {
    public <init>();
}
-keepclassmembers class * extends androidx.lifecycle.ViewModel {
    public <init>(...);
}

# 9. AndroidX ExifInterface & Android MediaMetadataRetriever
-keep class androidx.exifinterface.media.ExifInterface { *; }
-keep class android.media.MediaMetadataRetriever { *; }
-keep class android.media.MediaDataSource { *; }
