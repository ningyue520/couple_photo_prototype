import java.io.File
import java.io.FileInputStream
import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
if (keystorePropertiesFile.isFile) {
    FileInputStream(keystorePropertiesFile).use { keystoreProperties.load(it) }
}

fun resolveSigningValue(propKey: String, envKey: String): String? {
    val fromProp = keystoreProperties.getProperty(propKey)?.trim()
    if (!fromProp.isNullOrEmpty()) return fromProp
    val fromEnv = System.getenv(envKey)?.trim()
    if (!fromEnv.isNullOrEmpty()) return fromEnv
    return null
}

val releaseStoreFilePath = resolveSigningValue("storeFile", "WITHYOU_KEYSTORE_PATH")
val releaseStorePassword = resolveSigningValue("storePassword", "WITHYOU_KEYSTORE_PASSWORD")
val releaseKeyAlias = resolveSigningValue("keyAlias", "WITHYOU_KEY_ALIAS")
val releaseKeyPassword = resolveSigningValue("keyPassword", "WITHYOU_KEY_PASSWORD")
val resolvedReleaseStoreFile: File? = releaseStoreFilePath?.let { rawPath ->
    val direct = File(rawPath)
    if (direct.isAbsolute) direct else rootProject.file(rawPath)
}?.takeIf { it.isFile }
val hasReleaseSigningConfig = resolvedReleaseStoreFile != null &&
    !releaseStorePassword.isNullOrEmpty() &&
    !releaseKeyAlias.isNullOrEmpty() &&
    !releaseKeyPassword.isNullOrEmpty()

android {
    namespace = "com.withyou.couple_photo_prototype"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // 严格保留老实机覆盖安装兼容包名，严禁变更
        applicationId = "com.withyou.couple_photo_prototype"
        minSdk = 24
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        // 仅打包应用支持的简体/繁体中文与英文兜底系统资源，剔除第三方依赖携带的 80+ 种未用外语字符串
        resourceConfigurations += listOf("zh", "zh-rCN", "zh-rTW", "zh-rHK", "en")
    }

    signingConfigs {
        if (hasReleaseSigningConfig) {
            create("release") {
                storeFile = resolvedReleaseStoreFile
                storePassword = releaseStorePassword
                keyAlias = releaseKeyAlias
                keyPassword = releaseKeyPassword
            }
        }
    }

    buildTypes {
        configureEach { vcsInfo.include = false }
        release {
            // 配置 android/key.properties 或环境变量时使用正式 Release Keystore；
            // 未配置时平滑回退 debug 签名，确保老实机覆盖安装 100% 兼容。
            signingConfig = if (hasReleaseSigningConfig) {
                signingConfigs.getByName("release")
            } else {
                signingConfigs.getByName("debug")
            }
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro",
            )
        }
    }

    dependenciesInfo {
        includeInApk = false
        includeInBundle = false
    }
    androidResources {
        // Use dotted suffixes so the separate *_tflite label model stays compressed.
        noCompress += listOf(".ogg", ".tflite")
    }
    packaging {
        jniLibs {
            useLegacyPackaging = true
        }
        resources {
            excludes += setOf(
                "kotlin/*.kotlin_builtins",
                "kotlin/**/*.kotlin_builtins",
                "DebugProbesKt.bin",
                "kotlin-tooling-metadata.json",
                "META-INF/*.version",
            )
        }
    }
}

// Filter the synced copy so changing tiers always restores the original AAR inputs.
val faceTier = providers.gradleProperty("withyouSlimFaceModelsTier").orElse("tier1a_contours").get()
val accurateModels = setOf("fssd_medium_8bit_v5.tflite", "fssd_medium_8bit_gray_v5.tflite", "fssd_anchors_v5.pb")
val contourModels = setOf("contours.tfl", "blazeface.tfl")
val unusedModels = when (faceTier) {
    "none" -> emptySet()
    "tier1a_contours" -> accurateModels + "contours.tfl"
    "tier1ab" -> accurateModels + contourModels
    "all" -> accurateModels + contourModels + setOf(
        "LMprec_600.emd", "BCLjoy_200.emd", "BCLlefteyeclosed_200.emd", "BCLrighteyeclosed_200.emd",
    )
    else -> error("Unknown face model tier: $faceTier")
}

tasks.withType<com.flutter.gradle.tasks.CopyFlutterAssetsTask>().configureEach {
    if (name == "copyFlutterAssetsRelease" || name == "copyFlutterAssetsQaRelease") {
        inputs.property("faceTier", faceTier)
        val output = destinationDir
        doLast {
            val assets = output.get().asFile
            val models = assets.resolve("models_bundled")
            for (file in unusedModels) {
                check(models.resolve(file).delete()) { "Unexpected ML Kit asset layout: $file" }
            }
            for (file in listOf(
                "fssd_25_8bit_v2.tflite", "fssd_25_8bit_gray_v2.tflite", "fssd_anchors_v2.pb",
                "MFT_fssd_fastgray.pb", "MFT_fssd_accgray.pb",
            )) {
                check(models.resolve(file).length() > 0) { "Missing FAST model: $file" }
            }
            check(assets.resolve("mlkit_label_default_model/mobile_ica_8bit_with_metadata_tflite").length() > 0)
        }
    }
}

dependencies {
    implementation("androidx.exifinterface:exifinterface:1.3.7")
    implementation("androidx.biometric:biometric:1.1.0")
    implementation("androidx.work:work-runtime-ktx:2.10.0")
    implementation("androidx.camera:camera-core:1.4.2")
    implementation("androidx.camera:camera-camera2:1.4.2")
    implementation("androidx.camera:camera-lifecycle:1.4.2")
    implementation("com.google.zxing:core:3.5.3")
    implementation("com.google.mlkit:image-labeling:17.0.9")
    implementation("com.google.mlkit:face-detection:16.1.7")
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}
