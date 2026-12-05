# Flutter & JNI / MethodChannel 反射保活
-keep class io.flutter.app.** { *; }
-keep class io.flutter.plugin.** { *; }
-keep class io.flutter.util.** { *; }
-keep class io.flutter.view.** { *; }
-keep class io.flutter.** { *; }
-keep class io.flutter.plugins.** { *; }
-dontwarn io.flutter.embedding.**
-dontwarn io.flutter.plugin.**

# 本应用 Activity 与原生通道控制器保活
-keep class com.withyou.couple_photo_prototype.MainActivity { *; }
-keep class com.withyou.couple_photo_prototype.VaultMediaDataSource { *; }
-keep class com.withyou.couple_photo_prototype.VaultSecurityController { *; }
-keep class com.withyou.couple_photo_prototype.BackupArchiveController { *; }
-keep class com.withyou.couple_photo_prototype.MediaImportController { *; }
-keep class com.withyou.couple_photo_prototype.AudioImportController { *; }
-keep class com.withyou.couple_photo_prototype.PostcardExportController { *; }
-keep class com.withyou.couple_photo_prototype.MotionVideoPlayerController { *; }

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
