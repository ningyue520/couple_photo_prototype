# Flutter & JNI / MethodChannel 反射保活
-keep class io.flutter.app.** { *; }
-keep class io.flutter.plugin.** { *; }
-keep class io.flutter.util.** { *; }
-keep class io.flutter.view.** { *; }
-keep class io.flutter.** { *; }
-keep class io.flutter.plugins.** { *; }
-dontwarn io.flutter.embedding.**
-dontwarn io.flutter.plugin.**

# 本应用 Activity、原生通道控制器、桌面小组件、Worker 与广播接收器保活
-keep class com.withyou.couple_photo_prototype.MainActivity { *; }
-keep class com.withyou.couple_photo_prototype.VaultMediaDataSource { *; }
-keep class com.withyou.couple_photo_prototype.VaultSecurityController { *; }
-keep class com.withyou.couple_photo_prototype.BackupArchiveController { *; }
-keep class com.withyou.couple_photo_prototype.MediaImportController { *; }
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
-keep class com.withyou.couple_photo_prototype.OverlayCameraMath { *; }
-keep class com.withyou.couple_photo_prototype.OverlayComposeEngine { *; }
-keep class com.withyou.couple_photo_prototype.OfflineVisionIndexController { *; }
-keep class com.withyou.couple_photo_prototype.LibrarySearchIndexDb { *; }
-keep class com.withyou.couple_photo_prototype.VisionLabelMapper { *; }
-keep class com.withyou.couple_photo_prototype.SearchIndexTokenizer { *; }
-keep class com.withyou.couple_photo_prototype.WaxEnvelopeCrypto { *; }
-keep class com.withyou.couple_photo_prototype.WaxEnvelopeController { *; }
-keep class com.withyou.couple_photo_prototype.VoiceNoteController { *; }
-keep class com.withyou.couple_photo_prototype.VoiceNoteSupport { *; }
-keep class com.withyou.couple_photo_prototype.WidgetSnapshotSupport { *; }
-keep class com.withyou.couple_photo_prototype.WithYouWidgetRenderer { *; }
-keep class com.withyou.couple_photo_prototype.StorageMaintenanceGate { *; }
-keep class com.withyou.couple_photo_prototype.LibraryStateDb { *; }
-keep class com.withyou.couple_photo_prototype.LibraryStateWalSpec { *; }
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

# ML Kit Bundled（离线端侧识图 image-labeling:17.0.9 + face-detection:16.1.7）与 TFLite / VKP / ComponentRegistrar 反射保活
-keep class com.google.mlkit.** { *; }
-keep class com.google.android.odml.** { *; }
-keep class com.google.android.gms.internal.mlkit_** { *; }
-keep class com.google.android.libraries.vision.** { *; }
-keep class com.google.android.libraries.barhopper.** { *; }
-keep class com.google.firebase.components.** { *; }
-keep class * implements com.google.firebase.components.ComponentRegistrar { *; }
-keep class org.tensorflow.lite.** { *; }
-keep class com.google.android.gms.tasks.** { *; }
-dontwarn com.google.mlkit.**
-dontwarn com.google.android.gms.internal.mlkit_**
-dontwarn com.google.android.libraries.vision.**
-dontwarn org.tensorflow.lite.**
-dontwarn com.google.firebase.components.**

# AndroidX CameraX 1.4.2 反射入口与 Camera2 配置保活（严防 R8 Full Mode 裁删 DefaultProvider 构造器）
-keep class androidx.camera.core.CameraXConfig$Provider { *; }
-keep class * implements androidx.camera.core.CameraXConfig$Provider { *; }
-keep class androidx.camera.camera2.Camera2Config$DefaultProvider { *; }
-keep class androidx.camera.camera2.** { *; }
-keep class androidx.camera.lifecycle.** { *; }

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
