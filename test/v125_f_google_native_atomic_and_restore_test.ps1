$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$backupPolicySource = Join-Path $root 'android/app/src/main/kotlin/com/withyou/couple_photo_prototype/BackupArchivePolicy.kt'
$wye1CryptoSource = Join-Path $root 'android/app/src/main/kotlin/com/withyou/couple_photo_prototype/Wye1CryptoStream.kt'
$backupEngineSource = Join-Path $root 'android/app/src/main/kotlin/com/withyou/couple_photo_prototype/BackupArchiveEngine.kt'
$backupControllerSource = Join-Path $root 'android/app/src/main/kotlin/com/withyou/couple_photo_prototype/BackupArchiveController.kt'
$lanProgressSource = Join-Path $root 'android/app/src/main/kotlin/com/withyou/couple_photo_prototype/LanMigrationProgress.kt'
$parserSource = Join-Path $root 'android/app/src/main/kotlin/com/withyou/couple_photo_prototype/MotionPhotoParser.kt'
$errorClassifierSource = Join-Path $root 'android/app/src/main/kotlin/com/withyou/couple_photo_prototype/ErrorClassifier.kt'

$cache = Join-Path $env:USERPROFILE '.gradle/caches/modules-2/files-2.1'
function Find-Jar($group, $name, $version) {
    $dir = Join-Path $cache "$group/$name/$version"
    if (!(Test-Path $dir)) { return $null }
    $jar = Get-ChildItem $dir -Filter "$name-$version.jar" -Recurse | Select-Object -First 1
    if (!$jar) { return $null }
    return $jar.FullName
}
function Find-Any-Version-Jar($group, $name, $preferredVersions) {
    foreach ($v in $preferredVersions) {
        $found = Find-Jar $group $name $v
        if ($found) { return $found }
    }
    $groupDir = Join-Path $cache "$group/$name"
    $jar = Get-ChildItem $groupDir -Filter "$name-*.jar" -Recurse |
        Where-Object { $_.Name -notmatch '(-sources|-javadoc)\.jar$' } |
        Sort-Object FullName -Descending | Select-Object -First 1
    if (!$jar) { throw "Missing cached jar for ${group}:${name}" }
    return $jar.FullName
}

$kotlinVersion = $null
foreach ($candidateVersion in @('2.4.20', '2.3.20')) {
    $c = Find-Jar 'org.jetbrains.kotlin' 'kotlin-compiler-embeddable' $candidateVersion
    $s = Find-Jar 'org.jetbrains.kotlin' 'kotlin-stdlib' $candidateVersion
    $r = Find-Jar 'org.jetbrains.kotlin' 'kotlin-script-runtime' $candidateVersion
    $ref = Find-Jar 'org.jetbrains.kotlin' 'kotlin-reflect' $candidateVersion
    if ($c -and $s -and $r -and $ref) { $kotlinVersion = $candidateVersion; break }
}
if (!$kotlinVersion) { throw 'Could not find cached Kotlin compiler toolchain' }

$stdlib = Find-Jar 'org.jetbrains.kotlin' 'kotlin-stdlib' $kotlinVersion
$compiler = @(
    (Find-Jar 'org.jetbrains.kotlin' 'kotlin-compiler-embeddable' $kotlinVersion),
    $stdlib,
    (Find-Jar 'org.jetbrains.kotlin' 'kotlin-script-runtime' $kotlinVersion),
    (Find-Jar 'org.jetbrains.kotlin' 'kotlin-reflect' $kotlinVersion),
    (Find-Any-Version-Jar 'org.jetbrains.kotlinx' 'kotlinx-coroutines-core-jvm' @('1.9.0', '1.8.1', '1.8.0', '1.7.1')),
    (Find-Any-Version-Jar 'org.jetbrains' 'annotations' @('23.0.0', '13.0'))
) -join ';'

$temp = Join-Path ([IO.Path]::GetTempPath()) ('v125-f-google-native-' + [guid]::NewGuid())
New-Item -ItemType Directory $temp | Out-Null
try {
    $origLines = Get-Content (Join-Path $root 'test/native_backup_archive_test.ps1') -Encoding UTF8
    $jsonStubKt = Join-Path $temp 'OrgJsonStub.kt'
    $jsonStubBody = ($origLines[67..310] -join "`n")
    [IO.File]::WriteAllText($jsonStubKt, $jsonStubBody, [Text.UTF8Encoding]::new($false))

    # Provide a controllable POSIX android.system.Os.rename simulation for API 24/25 fault injection
    $stubsKt = Join-Path $temp 'AndroidStubs.kt'
    $stubsBody = @'
package android.system

import java.io.File
import java.nio.file.Files
import java.nio.file.StandardCopyOption

object OsConstants {
    const val ENOSPC = 28
    const val EACCES = 13
    const val EPERM = 1
    const val EXDEV = 18
}

class ErrnoException(functionName: String, val errno: Int, cause: Throwable? = null) :
    Exception("$functionName failed: errno=$errno", cause)

object Os {
    @JvmField
    @Volatile
    var renameFaultHook: ((String, String) -> Int?)? = null

    @JvmStatic
    fun rename(oldPath: String, newPath: String) {
        val forcedErrno = renameFaultHook?.invoke(oldPath, newPath)
        if (forcedErrno != null) {
            throw ErrnoException("rename", forcedErrno)
        }
        val src = File(oldPath)
        val dst = File(newPath)
        if (!src.exists()) {
            throw ErrnoException("rename", 2)
        }
        Files.move(src.toPath(), dst.toPath(), StandardCopyOption.REPLACE_EXISTING)
    }

    @JvmStatic
    fun link(oldPath: String, newPath: String) {
        Files.createLink(File(newPath).toPath(), File(oldPath).toPath())
    }
}
'@
    [IO.File]::WriteAllText($stubsKt, $stubsBody, [Text.UTF8Encoding]::new($false))

    $stubSqliteKt = Join-Path $temp 'StubSqlite.kt'
    [IO.File]::WriteAllText($stubSqliteKt, "package android.database.sqlite`nclass SQLiteFullException(message: String = `"full`") : RuntimeException(message)`n", [Text.UTF8Encoding]::new($false))

    $stubActivityKt = Join-Path $temp 'StubActivity.kt'
    [IO.File]::WriteAllText($stubActivityKt, "package android.app`nopen class Activity { val contentResolver: Any? = null }`n", [Text.UTF8Encoding]::new($false))

    # Extract production BackupPassphraseThrottleStore directly from BackupArchiveController.kt
    $controllerRaw = [IO.File]::ReadAllText($backupControllerSource, [Text.UTF8Encoding]::new($false))
    $throttleEnd = $controllerRaw.IndexOf('internal interface MigrationChannels')
    if ($throttleEnd -lt 0) { throw 'Could not locate BackupPassphraseThrottleStore boundary in BackupArchiveController.kt' }
    $throttleLines = ($controllerRaw.Substring(0, $throttleEnd) -split "`r?`n") | Where-Object {
        $_ -notmatch '^import (android\.content\.Intent|android\.graphics\.BitmapFactory|android\.net\.Uri|android\.os\.Build|android\.os\.Handler|android\.os\.Looper|io\.flutter\.)'
    }
    $throttleProdKt = Join-Path $temp 'BackupPassphraseThrottleStoreProd.kt'
    [IO.File]::WriteAllText($throttleProdKt, ($throttleLines -join "`n"), [Text.UTF8Encoding]::new($false))

    $stubMediaKt = Join-Path $temp 'StubMedia.kt'
    [IO.File]::WriteAllText($stubMediaKt, @"
package android.media
class MediaMetadataRetriever {
    companion object {
        const val METADATA_KEY_DURATION = 9
        const val METADATA_KEY_HAS_AUDIO = 16
        const val METADATA_KEY_HAS_VIDEO = 17
        const val METADATA_KEY_VIDEO_WIDTH = 18
        const val METADATA_KEY_VIDEO_HEIGHT = 19
    }
    fun setDataSource(path: String) {}
    fun extractMetadata(keyCode: Int): String? = null
    fun release() {}
}
"@, [Text.UTF8Encoding]::new($false))

    $testKt = Join-Path $temp 'V125FGoogleNativeTest.kt'
    $testSource = @'
import android.system.Os
import android.system.OsConstants
import com.withyou.couple_photo_prototype.BackupArchiveEngine
import com.withyou.couple_photo_prototype.BackupArchivePolicy
import com.withyou.couple_photo_prototype.BackupPassphraseThrottleStore
import com.withyou.couple_photo_prototype.Wye1CryptoStream
import org.json.JSONArray
import org.json.JSONObject
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileOutputStream
import java.io.RandomAccessFile
import java.nio.charset.StandardCharsets
import java.security.MessageDigest
import java.util.zip.ZipEntry
import java.util.zip.ZipFile
import java.util.zip.ZipOutputStream

private var passed = 0
private var failed = 0

private fun assertTrue(name: String, cond: Boolean, detail: String = "") {
    if (cond) {
        passed++
        println("[PASS] $name")
    } else {
        failed++
        println("[FAIL] $name :: $detail")
    }
}

private fun sha256(bytes: ByteArray): String =
    MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }

private fun sha256File(file: File): String = sha256(file.readBytes())

private fun invokeAtomicRename(src: File, dst: File): Boolean {
    val m = BackupArchiveEngine::class.java.getDeclaredMethod("atomicRenameFile", File::class.java, File::class.java)
    m.isAccessible = true
    return m.invoke(BackupArchiveEngine, src, dst) as Boolean
}

private fun invokeMoveReplace(src: File, dst: File) {
    val m = BackupArchiveEngine::class.java.getDeclaredMethod("moveReplace", File::class.java, File::class.java)
    m.isAccessible = true
    try {
        m.invoke(BackupArchiveEngine, src, dst)
    } catch (e: java.lang.reflect.InvocationTargetException) {
        throw e.targetException ?: e
    }
}

private fun makeTempDir(prefix: String): File =
    File(System.getProperty("java.io.tmpdir"), "$prefix-${System.nanoTime()}").apply { mkdirs() }

private fun createValidJpegHeader(tag: String): ByteArray {
    // Minimal structurally recognizable JPEG SOI + APP0 + payload + EOI
    val payload = tag.toByteArray(StandardCharsets.UTF_8)
    return byteArrayOf(0xFF.toByte(), 0xD8.toByte(), 0xFF.toByte(), 0xE0.toByte(), 0x00, 0x10) +
        "JFIF\u0000\u0001\u0001\u0000\u0000\u0001\u0000\u0001\u0000\u0000".toByteArray(StandardCharsets.ISO_8859_1) +
        payload +
        byteArrayOf(0xFF.toByte(), 0xD9.toByte())
}

private fun createValidVoiceM4a(tag: String): ByteArray {
    val ftyp = byteArrayOf(0, 0, 0, 20) + "ftypM4A \u0000\u0000\u0000\u0000M4A ".toByteArray(StandardCharsets.ISO_8859_1)
    val body = ("VOICE_" + tag + "_" + "V".repeat(128)).toByteArray(StandardCharsets.UTF_8)
    return ftyp + body
}

private fun createValidMotionMp4(tag: String): ByteArray {
    val ftyp = byteArrayOf(0, 0, 0, 20) + "ftypisom\u0000\u0000\u0002\u0000isom".toByteArray(StandardCharsets.ISO_8859_1)
    val body = ("MOTION_" + tag + "_" + "M".repeat(256)).toByteArray(StandardCharsets.UTF_8)
    return ftyp + body
}

private fun seedFullLibraryA(dirA: File): Map<String, String> {
    val photos = File(dirA, "user_photos").apply { mkdirs() }
    val audio = File(dirA, "user_audio").apply { mkdirs() }
    val voice = File(dirA, "user_voice").apply { mkdirs() }
    val imports = File(dirA, "media_imports").apply { mkdirs() }

    val p1Bytes = createValidJpegHeader("F04_A_STILL_01_ORIGINAL")
    val p2Bytes = createValidJpegHeader("F04_A_LIVE_02_ORIGINAL")
    val p2MotionBytes = createValidMotionMp4("F04_A_LIVE_02_COMPANION")
    val p3TrashBytes = createValidJpegHeader("F04_A_TRASH_03_ORIGINAL")
    val bgmBytes = ("RIFF" + "A".repeat(200)).toByteArray(StandardCharsets.ISO_8859_1)
    val voiceBytes = createValidVoiceM4a("F04_A_VOICE_01")

    val p1 = File(photos, "a_still_01.photo").apply { writeBytes(p1Bytes) }
    val p2 = File(photos, "a_live_02.photo").apply { writeBytes(p2Bytes) }
    val p2m = File(photos, "a_live_02.motion.mp4").apply { writeBytes(p2MotionBytes) }
    val p3 = File(photos, "a_trash_03.photo").apply { writeBytes(p3TrashBytes) }
    val bgm = File(audio, "a_bgm_01.wav").apply { writeBytes(bgmBytes) }
    val vn = File(voice, "vn_f04a_voice01.m4a").apply { writeBytes(voiceBytes) }

    val libJson = JSONObject().apply {
        put("schemaVersion", 3)
        put("albums", JSONArray().apply {
            put(JSONObject().apply {
                put("id", "alb-a-1")
                put("title", "Library A Album")
                put("bgmPath", bgm.absolutePath)
                put("photos", JSONArray().apply {
                    put(JSONObject().apply {
                        put("id", "ph-a-1")
                        put("assetPath", p1.absolutePath)
                        put("mediaType", "still")
                        put("sha256", sha256(p1Bytes))
                    })
                    put(JSONObject().apply {
                        put("id", "ph-a-2")
                        put("assetPath", p2.absolutePath)
                        put("mediaType", "motion_photo")
                        put("motionVideoPath", p2m.absolutePath)
                        put("sha256", sha256(p2Bytes))
                    })
                })
            })
        })
        put("trashItems", JSONArray().apply {
            put(JSONObject().apply {
                put("id", "tr-a-3")
                put("photo", JSONObject().apply {
                    put("id", "ph-a-3")
                    put("assetPath", p3.absolutePath)
                    put("mediaType", "still")
                    put("sha256", sha256(p3TrashBytes))
                })
            })
        })
    }
    File(dirA, "library_state.json").writeText(libJson.toString(), StandardCharsets.UTF_8)
    File(dirA, "memories_state.json").writeText(
        """{"schemaVersion":3,"hearts":{"ph-a-1":5},"whispers":{"ph-a-1":[{"id":"w-a-1","text":"note-A","voiceFileName":"${vn.name}","voiceDurationMs":1800}]}}""",
        StandardCharsets.UTF_8,
    )
    File(dirA, "rituals_state.json").writeText(
        """{"schemaVersion":2,"timeCapsules":[]}""",
        StandardCharsets.UTF_8,
    )

    // V12.5 local-only files that MUST NOT enter archive or migration
    File(dirA, "import_report_history.json").writeText(
        """{"version":1,"batches":[{"batchId":"batch-a-local-only","targetAlbumId":"alb-a-1"}]}""",
        StandardCharsets.UTF_8,
    )
    File(dirA, "import_report_history.json.bak").writeText("""{"version":1,"batches":[]}""", StandardCharsets.UTF_8)
    File(dirA, "import_triage_state.json").writeText(
        """{"version":1,"activeBatchId":"batch-a-local-only","photos":[{"id":"ph-a-1"}]}""",
        StandardCharsets.UTF_8,
    )
    File(dirA, ".wal_stale_library_state.json.flag").writeText("99999", StandardCharsets.UTF_8)
    File(imports, "11111111-1111-4111-8111-111111111111.json").writeText(
        """{"operationId":"11111111-1111-4111-8111-111111111111","status":"ready","items":[]}""",
        StandardCharsets.UTF_8,
    )

    return mapOf(
        "a_still_01.photo" to sha256(p1Bytes),
        "a_live_02.photo" to sha256(p2Bytes),
        "a_live_02.motion.mp4" to sha256(p2MotionBytes),
        "a_trash_03.photo" to sha256(p3TrashBytes),
        "a_bgm_01.wav" to sha256(bgmBytes),
        "vn_f04a_voice01.m4a" to sha256(voiceBytes),
    )
}

private fun seedDistinctLibraryB(dirB: File) {
    val photos = File(dirB, "user_photos").apply { mkdirs() }
    val imports = File(dirB, "media_imports").apply { mkdirs() }
    val pb = File(photos, "b_only_01.photo").apply { writeBytes(createValidJpegHeader("F04_B_ONLY_01")) }
    val libJson = JSONObject().apply {
        put("schemaVersion", 3)
        put("albums", JSONArray().apply {
            put(JSONObject().apply {
                put("id", "alb-b-only")
                put("title", "Library B Distinct")
                put("photos", JSONArray().apply {
                    put(JSONObject().apply {
                        put("id", "ph-b-only")
                        put("assetPath", pb.absolutePath)
                    })
                })
            })
        })
        put("trashItems", JSONArray())
    }
    File(dirB, "library_state.json").writeText(libJson.toString(), StandardCharsets.UTF_8)
    File(dirB, "memories_state.json").writeText("""{"hearts":{"ph-b-only":2}}""", StandardCharsets.UTF_8)
    File(dirB, "rituals_state.json").writeText("""{"anniversaries":[]}""", StandardCharsets.UTF_8)
    File(dirB, "import_report_history.json").writeText("""{"version":1,"batches":[{"batchId":"batch-b-old"}]}""", StandardCharsets.UTF_8)
    File(dirB, "import_triage_state.json").writeText("""{"version":1,"activeBatchId":"batch-b-old"}""", StandardCharsets.UTF_8)
    File(imports, "22222222-2222-4222-8222-222222222222.json").writeText(
        """{"operationId":"22222222-2222-4222-8222-222222222222","status":"ready","items":[]}""",
        StandardCharsets.UTF_8,
    )
}

fun main() {
    val root = makeTempDir("v125f_suite")
    try {
        // =========================================================================
        // PART 1: F02-A & F-BUG-01 / F-BUG-02 / F-BUG-03 Atomic Replace Safety
        // =========================================================================

        // F02-A-1 (F-BUG-01a): When Os.rename fails with ENOSPC/EXDEV on API 24/25, atomicRenameFile
        // MUST return false and MUST NOT delete the existing healthy target file.
        run {
            val d = File(root, "f02a_1").apply { mkdirs() }
            val target = File(d, "restore_tx.json")
            val original = """{"sessionId":"s-keep-1","phase":"COMMITTED"}"""
            target.writeText(original, StandardCharsets.UTF_8)
            val src = File(d, "restore_tx.json.tmp")
            src.writeText("""{"sessionId":"s-new","phase":"COMMITTED"}""", StandardCharsets.UTF_8)

            // Hold a read lock on src or force Os.rename ENOSPC + test with missing src as well
            Os.renameFaultHook = { _, _ -> OsConstants.ENOSPC }
            try {
                // Case A: source missing while Os.rename fails -> old buggy fallback deletes target!
                val missing = File(d, "missing.tmp")
                val okMissing = invokeAtomicRename(missing, target)
                assertTrue(
                    "F-BUG-01a: Os.rename ENOSPC + missing source preserves healthy restore_tx.json",
                    !okMissing && target.isFile && target.readText(StandardCharsets.UTF_8) == original,
                    "ok=$okMissing exists=${target.exists()}",
                )

                // Case B: Os.rename fails with EXDEV/ENOSPC on existing source -> MUST NOT fall back to delete(target)+renameTo!
                val okEnospc = invokeAtomicRename(src, target)
                assertTrue(
                    "F-BUG-01b: Android Os.rename ENOSPC must fail closed without falling back to delete+renameTo",
                    !okEnospc && target.isFile && target.readText(StandardCharsets.UTF_8) == original && src.isFile,
                    "okEnospc=$okEnospc targetExists=${target.exists()} content=${if (target.isFile) target.readText() else "DELETED"}",
                )
            } finally {
                Os.renameFaultHook = null
            }
        }

        // F02-A-2 (F-BUG-01c): Same-directory atomic replace succeeds cleanly on Android Os.rename, leaving zero leftovers
        run {
            val d = File(root, "f02a_2").apply { mkdirs() }
            val target = File(d, "library_state.json").apply { writeText("""{"v":1}""", StandardCharsets.UTF_8) }
            val src = File(d, "library_state.json.tmp").apply { writeText("""{"v":2}""", StandardCharsets.UTF_8) }
            val ok = invokeAtomicRename(src, target)
            val names = d.listFiles()?.map { it.name }?.sorted().orEmpty()
            assertTrue(
                "F02-A-2: Same-directory atomic replace succeeds with exact new bytes and zero stale temp files",
                ok && target.readText(StandardCharsets.UTF_8) == """{"v":2}""" && !src.exists() && names == listOf("library_state.json"),
                "ok=$ok names=$names",
            )
        }

        // F02-A-3 (F-BUG-02): moveReplace directory branch must NEVER call target.deleteRecursively() when
        // staging old target aside fails (e.g., locked file / EBUSY / rename failure).
        run {
            val d = File(root, "f02a_3").apply { mkdirs() }
            val srcDir = File(d, "staged_photos").apply { mkdirs() }
            File(srcDir, "new.photo").writeBytes(byteArrayOf(1, 2, 3))
            val dstDir = File(d, "user_photos").apply { mkdirs() }
            val locked = File(dstDir, "active_reader.photo").apply { writeBytes(byteArrayOf(7, 7, 7)) }
            val healthy = File(dstDir, "keep_healthy.photo").apply { writeBytes("KEEP_ME".toByteArray(StandardCharsets.UTF_8)) }

            RandomAccessFile(locked, "rw").use {
                var threw = false
                try {
                    invokeMoveReplace(srcDir, dstDir)
                } catch (_: Throwable) {
                    threw = true
                }
                assertTrue(
                    "F-BUG-02: moveReplace directory failure preserves healthy sibling files without deleteRecursively",
                    threw && healthy.isFile && healthy.readText(StandardCharsets.UTF_8) == "KEEP_ME",
                    "threw=$threw healthyExists=${healthy.exists()}",
                )
            }
        }

        run {
            val src = File(root, "incoming.file").apply { writeText("file") }
            val target = File(root, "existing.directory").apply { mkdirs() }
            val original = File(target, "original.photo").apply { writeText("keep") }
            val result = runCatching { invokeMoveReplace(src, target) }
            assertTrue("File must not replace a nonempty media directory",
                result.isFailure && src.isFile && original.isFile && original.readText() == "keep")
        }

        // F02-A-4: Write interruption / ENOSPC during moveReplace file fallback preserves original target
        run {
            val d = File(root, "f02a_4").apply { mkdirs() }
            val target = File(d, "memories_state.json").apply { writeText("""{"hearts":{"p1":9}}""", StandardCharsets.UTF_8) }
            val src = File(d, "memories_state.json.new").apply { writeText("""{"hearts":{"p1":10}}""", StandardCharsets.UTF_8) }
            Os.renameFaultHook = { _, _ -> OsConstants.ENOSPC }
            var threw = false
            try {
                invokeMoveReplace(src, target)
            } catch (_: Throwable) {
                threw = true
            } finally {
                Os.renameFaultHook = null
            }
            val partLeftovers = d.listFiles()?.filter { it.name.contains(".move.part") }.orEmpty()
            assertTrue(
                "F02-A-4: moveReplace file failure on ENOSPC preserves old file and cleans up .move.part",
                threw && target.isFile && target.readText(StandardCharsets.UTF_8) == """{"hearts":{"p1":9}}""" && partLeftovers.isEmpty(),
                "threw=$threw exists=${target.exists()} leftovers=$partLeftovers",
            )
        }

        // F02-A-5 (F-BUG-03): Real production BackupPassphraseThrottleStore.recordFailure under Android Os.rename ENOSPC
        // must fail closed without deleting or in-place overwriting existing healthy throttle file.
        run {
            val d = File(root, "f02a_5_throttle").apply { mkdirs() }
            val fp = "d".repeat(64)
            val prevHook = BackupPassphraseThrottleStore.keystoreLookupHookForTests
            BackupPassphraseThrottleStore.keystoreLookupHookForTests = {
                BackupPassphraseThrottleStore.KeystoreKeyLookup(
                    BackupPassphraseThrottleStore.KeystoreLookupStatus.KEY_MISSING,
                    null,
                )
            }
            try {
                BackupPassphraseThrottleStore.clearInMemoryForTestsOnly()
                val t0 = 1_700_000_000_000L
                for (i in 1..4) {
                    BackupPassphraseThrottleStore.recordFailure(d, fp, nowWallMs = t0 + i * 100L, nowMonoMs = 10_000L + i * 100L, currentBootCount = 1)
                }
                val throttleFile = File(d, ".withyou_backup_passphrase_throttle_v1.dat")
                val healthyBefore = throttleFile.readText(StandardCharsets.UTF_8)
                val inodeWatch = File(d, ".inode_watch.dat")
                java.nio.file.Files.createLink(inodeWatch.toPath(), throttleFile.toPath())

                Os.renameFaultHook = { _, dst ->
                    if (dst.endsWith(".withyou_backup_passphrase_throttle_v1.dat")) OsConstants.ENOSPC else null
                }
                try {
                    java.io.FileInputStream(throttleFile).use {
                        BackupPassphraseThrottleStore.recordFailure(d, fp, nowWallMs = t0 + 900L, nowMonoMs = 10_900L, currentBootCount = 1)
                    }
                } finally {
                    Os.renameFaultHook = null
                }
                val tmpLeftovers = d.listFiles()?.filter { it.name.endsWith(".tmp") }.orEmpty()
                assertTrue(
                    "F02-A-5a (F-BUG-03): Production BackupPassphraseThrottleStore preserves healthy file & inode on Os.rename ENOSPC",
                    throttleFile.isFile &&
                        throttleFile.readText(StandardCharsets.UTF_8) == healthyBefore &&
                        inodeWatch.readText(StandardCharsets.UTF_8) == healthyBefore &&
                        tmpLeftovers.isEmpty(),
                    "exists=${throttleFile.exists()} tmpLeftovers=$tmpLeftovers",
                )

                BackupPassphraseThrottleStore.clearInMemoryForTestsOnly()
                val remMs = BackupPassphraseThrottleStore.checkCooldownRemainingMs(d, fp, nowWallMs = t0 + 500L, nowMonoMs = 10_500L, currentBootCount = 1)
                assertTrue(
                    "F02-A-5b (F-BUG-03): Cold restart after ENOSPC verifies prior HMAC without false tamper penalty",
                    remMs in 1L..2_000L,
                    "remMs=$remMs",
                )
            } finally {
                Os.renameFaultHook = null
                BackupPassphraseThrottleStore.keystoreLookupHookForTests = prevHook
                BackupPassphraseThrottleStore.clearInMemoryForTestsOnly()
            }
        }

        // =========================================================================
        // PART 2: F-03 & F-04 Full Cross-Library Restore, Formats, Migration & Integrity
        // =========================================================================
        val dirA = File(root, "lib_a").apply { mkdirs() }
        val hashesA = seedFullLibraryA(dirA)
        val exportsDir = File(root, "exports").apply { mkdirs() }

        // F03-1: Plain archive export from A -> verify allowlist exclusion of V12.5 artifacts
        val plainArchive = File(exportsDir, "lib_a_plain.withyou")
        val plainSummary = BackupArchiveEngine.exportLibrarySnapshotToTempFile(
            filesDir = dirA,
            tempArchiveFile = plainArchive,
            includeVault = false,
        )
        val plainEntries = mutableSetOf<String>()
        ZipFile(plainArchive).use { zf ->
            val en = zf.entries()
            while (en.hasMoreElements()) plainEntries.add(en.nextElement().name)
        }
        assertTrue(
            "F03-1: Plain archive excludes import_report_history, import_triage_state, media_imports, .wal_stale, .bak",
            plainSummary.albumCount == 1 &&
                plainSummary.photoCount == 2 &&
                plainSummary.motionPhotoCount == 1 &&
                plainSummary.trashCount == 1 &&
                plainEntries.none { it.contains("import_report") || it.contains("import_triage") || it.contains("media_imports") || it.contains("wal_stale") || it.endsWith(".bak") } &&
                "user_photos/a_still_01.photo" in plainEntries &&
                "user_photos/a_live_02.motion.mp4" in plainEntries &&
                "user_voice/vn_f04a_voice01.m4a" in plainEntries,
            "summary=$plainSummary entries=$plainEntries",
        )

        // F03-2: Encrypted WYE1 archive export from A -> wrong passphrase rejected, right passphrase previews & restores
        val encArchive = File(exportsDir, "lib_a_enc.withyou")
        val testPass = "StageF-Synthetic-Key-01"
        BackupArchiveEngine.exportLibrarySnapshotToTempFile(
            filesDir = dirA,
            tempArchiveFile = encArchive,
            passphrase = testPass,
            includeVault = false,
        )
        assertTrue("F03-2a: WYE1 encrypted archive magic detected", Wye1CryptoStream.isWye1File(encArchive))
        var wrongPassRejected = false
        try {
            val header = Wye1CryptoStream.readHeader(encArchive)
            Wye1CryptoStream.verifyPassphraseFast(header, "Wrong-Synthetic-Key")
        } catch (e: BackupArchiveEngine.BackupException) {
            wrongPassRejected = (e.errorCode == "wrong_passphrase")
        }
        assertTrue("F03-2b: WYE1 wrong passphrase rejected with wrong_passphrase", wrongPassRejected)

        // F03-3: Cross-library restore A -> B (plain & encrypted), plus SHA-256 original integrity & zero cross-contamination
        val dirB = File(root, "lib_b").apply { mkdirs() }
        seedDistinctLibraryB(dirB)

        // First feed corrupted & truncated archives -> must fail without altering B
        val truncated = File(exportsDir, "truncated.withyou").apply {
            val all = plainArchive.readBytes()
            writeBytes(all.copyOf(all.size / 2))
        }
        var truncCode = ""
        try {
            BackupArchiveEngine.commitRestoreArchive(
                archiveFile = truncated,
                filesDir = dirB,
                sandboxDir = File(root, "sb_trunc"),
                rollbackDir = File(root, "rb_trunc"),
                availableSpaceBytes = 512L * 1024L * 1024L,
                imageValidator = { true },
                replaceLocalVault = false,
            )
        } catch (e: BackupArchiveEngine.BackupException) {
            truncCode = e.errorCode
        }
        assertTrue(
            "F03-3a: Truncated archive rejected cleanly while preserving Library B state and import reports",
            truncCode.isNotEmpty() &&
                File(dirB, "library_state.json").readText(StandardCharsets.UTF_8).contains("alb-b-only") &&
                File(dirB, "import_report_history.json").isFile &&
                File(dirB, "user_photos/b_only_01.photo").isFile,
            "truncCode=$truncCode",
        )

        // Zip-slip / unexpected entry archive must also be rejected
        val zipSlip = File(exportsDir, "zipslip.withyou")
        ZipOutputStream(FileOutputStream(zipSlip)).use { zos ->
            zos.putNextEntry(ZipEntry("../evil.txt"))
            zos.write("bad".toByteArray())
            zos.closeEntry()
        }
        var zipSlipRejected = false
        try {
            BackupArchiveEngine.inspectArchive(zipSlip, 512L * 1024L * 1024L)
        } catch (e: BackupArchiveEngine.BackupException) {
            zipSlipRejected = (e.errorCode == "zip_slip" || e.errorCode == "unsafe_archive" || e.errorCode == "corrupt_archive" || e.errorCode == "invalid_manifest")
        }
        assertTrue("F03-3b: Zip-slip archive rejected before staging", zipSlipRejected)

        // Now restore valid encrypted WYE1 archive of A into B
        val decryptedStage = File(exportsDir, "dec_stage.zip")
        Wye1CryptoStream.decryptFileToFile(encArchive, decryptedStage, testPass, 512L * 1024L * 1024L)
        val restoreRes = BackupArchiveEngine.commitRestoreArchive(
            archiveFile = decryptedStage,
            filesDir = dirB,
            sandboxDir = File(root, "sb_ab"),
            rollbackDir = File(root, "rb_ab"),
            availableSpaceBytes = 512L * 1024L * 1024L,
            imageValidator = { true },
            replaceLocalVault = false,
        )
        // Simulate 2 consecutive cold restart recovery checks
        val boot1 = BackupArchiveEngine.recoverIncompleteRestoreDetailed(dirB)
        val boot2 = BackupArchiveEngine.recoverIncompleteRestoreDetailed(dirB)

        val shaMatchStill = sha256File(File(dirB, "user_photos/a_still_01.photo")) == hashesA["a_still_01.photo"]
        val shaMatchLive = sha256File(File(dirB, "user_photos/a_live_02.photo")) == hashesA["a_live_02.photo"]
        val shaMatchMotion = sha256File(File(dirB, "user_photos/a_live_02.motion.mp4")) == hashesA["a_live_02.motion.mp4"]
        val shaMatchTrash = sha256File(File(dirB, "user_photos/a_trash_03.photo")) == hashesA["a_trash_03.photo"]
        val shaMatchBgm = sha256File(File(dirB, "user_audio/a_bgm_01.wav")) == hashesA["a_bgm_01.wav"]
        val shaMatchVoice = sha256File(File(dirB, "user_voice/vn_f04a_voice01.m4a")) == hashesA["vn_f04a_voice01.m4a"]

        assertTrue(
            "F04-1: Cross-library restore A->B preserves 100% SHA-256 of still, live, motion MP4, trash, BGM, voice across 2 restarts",
            restoreRes.status == BackupArchiveEngine.TxRecoveryStatus.CLEANED_COMMITTED &&
                boot1.status == BackupArchiveEngine.TxRecoveryStatus.NO_TX &&
                boot2.status == BackupArchiveEngine.TxRecoveryStatus.NO_TX &&
                shaMatchStill && shaMatchLive && shaMatchMotion && shaMatchTrash && shaMatchBgm && shaMatchVoice,
            "st=${restoreRes.status} b1=${boot1.status} b2=${boot2.status} hashes=[$shaMatchStill,$shaMatchLive,$shaMatchMotion,$shaMatchTrash,$shaMatchBgm,$shaMatchVoice]",
        )
        assertTrue(
            "F04-2: Cross-library restore A->B eliminates all old B photos, import_report_history, import_triage_state, media_imports",
            !File(dirB, "user_photos/b_only_01.photo").exists() &&
                !File(dirB, "import_report_history.json").exists() &&
                !File(dirB, "import_triage_state.json").exists() &&
                !File(dirB, "media_imports/22222222-2222-4222-8222-222222222222.json").exists(),
            "bPhoto=${File(dirB, "user_photos/b_only_01.photo").exists()} rep=${File(dirB, "import_report_history.json").exists()} tri=${File(dirB, "import_triage_state.json").exists()}",
        )

        // F03-4: Legacy schemaVersion=1 archive compatibility restore
        val legacyZip = File(exportsDir, "legacy_schema_v1.withyou")
        val legacyImgBytes = createValidJpegHeader("LEGACY_V1_PHOTO")
        ZipOutputStream(FileOutputStream(legacyZip)).use { zos ->
            val manifest = JSONObject().apply {
                put("schemaVersion", 1)
                put("albumCount", 1)
                put("photoCount", 1)
                put("exportedAtMs", 1700000000000L)
            }
            zos.putNextEntry(ZipEntry("manifest.json"))
            zos.write(manifest.toString().toByteArray(StandardCharsets.UTF_8))
            zos.closeEntry()
            val libV1 = """{"albums":[{"id":"leg-1","title":"Legacy V1","photos":[{"id":"lp-1","assetPath":"/old/device/user_photos/legacy_01.photo"}]}]}"""
            zos.putNextEntry(ZipEntry("library_state.json"))
            zos.write(libV1.toByteArray(StandardCharsets.UTF_8))
            zos.closeEntry()
            zos.putNextEntry(ZipEntry("user_photos/legacy_01.photo"))
            zos.write(legacyImgBytes)
            zos.closeEntry()
        }
        val dirLegacyTarget = File(root, "lib_legacy_target").apply { mkdirs() }
        seedDistinctLibraryB(dirLegacyTarget)
        val legPreview = BackupArchiveEngine.inspectArchive(legacyZip, 512L * 1024L * 1024L)
        val legRestore = BackupArchiveEngine.commitRestoreArchive(
            archiveFile = legacyZip,
            filesDir = dirLegacyTarget,
            sandboxDir = File(root, "sb_leg"),
            rollbackDir = File(root, "rb_leg"),
            availableSpaceBytes = 512L * 1024L * 1024L,
            imageValidator = { true },
            replaceLocalVault = false,
        )
        assertTrue(
            "F03-4: Legacy schemaVersion=1 archive previews & restores cleanly with path remapping and SHA-256 equality",
            legPreview.schemaVersion == 1 &&
                legRestore.status == BackupArchiveEngine.TxRecoveryStatus.CLEANED_COMMITTED &&
                sha256File(File(dirLegacyTarget, "user_photos/legacy_01.photo")) == sha256(legacyImgBytes) &&
                !File(dirLegacyTarget, "import_report_history.json").exists(),
            "ver=${legPreview.schemaVersion} status=${legRestore.status}",
        )

        // F03-5: Streaming LAN migration archive (WYE1 stream) — normal, mid-stream abort (preserves target B), retry success
        val dirMigB = File(root, "lib_mig_b").apply { mkdirs() }
        seedDistinctLibraryB(dirMigB)
        val streamBuf = ByteArrayOutputStream()
        val migPass = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
        val encStream = Wye1CryptoStream.openEncryptingOutputStream(
            delegate = streamBuf,
            passphrase = migPass,
            schemaVersion = BackupArchiveEngine.SCHEMA_VERSION,
        )
        BackupArchiveEngine.exportLibrarySnapshotToTempFile(
            filesDir = dirA,
            tempArchiveFile = File(exportsDir, "mig_unused.tmp"),
            includeVault = false,
            streamOutput = encStream,
        )
        Wye1CryptoStream.finishEncryptingStreamWithoutClosingUnderlying(encStream)
        val migCipherBytes = streamBuf.toByteArray()

        // 5a: Mid-stream disconnect (only 45% bytes received) -> receiver must abort and keep B intact!
        var midAbortFailed = false
        try {
            val halfInput = ByteArrayInputStream(migCipherBytes.copyOf(migCipherBytes.size * 45 / 100))
            val (_, decIn) = Wye1CryptoStream.openDecryptingInputStream(halfInput, migPass, 512L * 1024L * 1024L)
            decIn.use {
                BackupArchiveEngine.commitRestoreArchive(
                    archiveFile = null,
                    archiveInput = it,
                    filesDir = dirMigB,
                    sandboxDir = File(root, "sb_mig_abort"),
                    rollbackDir = File(root, "rb_mig_abort"),
                    availableSpaceBytes = 512L * 1024L * 1024L,
                    imageValidator = { true },
                    replaceLocalVault = false,
                )
            }
        } catch (_: Throwable) {
            midAbortFailed = true
        }
        assertTrue(
            "F03-5a: Mid-stream LAN migration interruption preserves receiver Library B intact without corruption",
            midAbortFailed &&
                File(dirMigB, "library_state.json").readText(StandardCharsets.UTF_8).contains("alb-b-only") &&
                File(dirMigB, "user_photos/b_only_01.photo").isFile &&
                !BackupArchiveEngine.hasPendingRestoreTransaction(dirMigB),
            "midAbortFailed=$midAbortFailed",
        )

        // 5b: Retry full stream -> succeeds and isolates B history
        val fullInput = ByteArrayInputStream(migCipherBytes)
        val (_, decFull) = Wye1CryptoStream.openDecryptingInputStream(fullInput, migPass, 512L * 1024L * 1024L)
        val migOutcome = decFull.use {
            BackupArchiveEngine.commitRestoreArchive(
                archiveFile = null,
                archiveInput = it,
                filesDir = dirMigB,
                sandboxDir = File(root, "sb_mig_ok"),
                rollbackDir = File(root, "rb_mig_ok"),
                availableSpaceBytes = 512L * 1024L * 1024L,
                imageValidator = { true },
                replaceLocalVault = false,
            )
        }
        assertTrue(
            "F03-5b: Re-initiated LAN migration stream commits cleanly with exact SHA-256 and zero B leakage",
            migOutcome.status == BackupArchiveEngine.TxRecoveryStatus.CLEANED_COMMITTED &&
                sha256File(File(dirMigB, "user_photos/a_still_01.photo")) == hashesA["a_still_01.photo"] &&
                sha256File(File(dirMigB, "user_voice/vn_f04a_voice01.m4a")) == hashesA["vn_f04a_voice01.m4a"] &&
                !File(dirMigB, "user_photos/b_only_01.photo").exists() &&
                !File(dirMigB, "import_report_history.json").exists(),
            "migOutcome=$migOutcome",
        )

        // F03-6: Corrupted restore_tx.json keeps write gate enabled and refuses destructive wipe
        val dirCorruptTx = File(root, "lib_corrupt_tx").apply { mkdirs() }
        seedDistinctLibraryB(dirCorruptTx)
        File(dirCorruptTx, BackupArchiveEngine.RESTORE_TX_FILE_NAME).writeText("{BROKEN_TX_JSON", StandardCharsets.UTF_8)
        val corruptRec = BackupArchiveEngine.recoverIncompleteRestoreDetailed(dirCorruptTx)
        val corruptGate = BackupArchiveEngine.requiresImportWriteGate(dirCorruptTx)
        assertTrue(
            "F03-6: Corrupted restore_tx.json fails closed, keeps write gate active, and preserves all files",
            !corruptRec.completedCleanly &&
                corruptGate &&
                File(dirCorruptTx, BackupArchiveEngine.RESTORE_TX_FILE_NAME).isFile &&
                File(dirCorruptTx, "library_state.json").readText(StandardCharsets.UTF_8).contains("alb-b-only") &&
                File(dirCorruptTx, "import_report_history.json").isFile,
            "corruptRec=$corruptRec gate=$corruptGate",
        )

        // F03-7: BackupArchivePolicy explicitly rejects V12.5 local-only files
        assertTrue(
            "F03-7: BackupArchivePolicy rejects import_report_history, import_triage_state, media_imports, restore_tx, .wal_stale",
            !BackupArchivePolicy.isSafeArchiveEntryPath("import_report_history.json") &&
                !BackupArchivePolicy.isSafeArchiveEntryPath("import_triage_state.json") &&
                !BackupArchivePolicy.isSafeArchiveEntryPath("media_imports/op.json") &&
                !BackupArchivePolicy.isSafeArchiveEntryPath("restore_tx.json") &&
                !BackupArchivePolicy.isSafeArchiveEntryPath(".restore_tx_cleanup_state.json") &&
                !BackupArchivePolicy.isSafeArchiveEntryPath(".wal_stale_library_state.json.flag"),
        )
    } finally {
        root.deleteRecursively()
    }

    println("SUMMARY: passed=$passed failed=$failed")
    if (failed > 0) kotlin.system.exitProcess(1)
}
'@
    [IO.File]::WriteAllText($testKt, $testSource, [Text.UTF8Encoding]::new($false))

    $outJar = Join-Path $temp 'v125f_native_test.jar'
    $sources = @(
        $jsonStubKt,
        $stubsKt,
        $stubSqliteKt,
        $stubActivityKt,
        $stubMediaKt,
        $errorClassifierSource,
        $backupPolicySource,
        $wye1CryptoSource,
        $parserSource,
        $lanProgressSource,
        $backupEngineSource,
        $throttleProdKt,
        $testKt
    )
    & java -cp $compiler org.jetbrains.kotlin.cli.jvm.K2JVMCompiler -no-stdlib -classpath $stdlib -jvm-target 17 -d $outJar @sources
    if ($LASTEXITCODE -ne 0) {
        throw "Kotlin compilation failed with exit code $LASTEXITCODE"
    }

    & java -cp "$outJar;$stdlib" V125FGoogleNativeTestKt
    if ($LASTEXITCODE -ne 0) {
        exit $LASTEXITCODE
    }
} finally {
    if (Test-Path $temp) {
        Remove-Item -Recurse -Force $temp -ErrorAction SilentlyContinue
    }
}
