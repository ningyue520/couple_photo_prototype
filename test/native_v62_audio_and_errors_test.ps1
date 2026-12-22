$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$errorClassifierSource = Join-Path $root 'android/app/src/main/kotlin/com/withyou/couple_photo_prototype/ErrorClassifier.kt'
$audioImportSource = Join-Path $root 'android/app/src/main/kotlin/com/withyou/couple_photo_prototype/AudioImportController.kt'
$mediaImportSource = Join-Path $root 'android/app/src/main/kotlin/com/withyou/couple_photo_prototype/MediaImportController.kt'
if (!(Test-Path $errorClassifierSource)) { throw "ErrorClassifier.kt not found" }
if (!(Test-Path $audioImportSource)) { throw "AudioImportController.kt not found" }
if (!(Test-Path $mediaImportSource)) { throw "MediaImportController.kt not found" }

$mediaRaw = Get-Content -Raw -Encoding UTF8 $mediaImportSource
$helperStart = $mediaRaw.IndexOf('internal fun isDeletablePrivateMediaPath')
if ($helperStart -lt 0) { throw 'Could not locate isDeletablePrivateMediaPath in MediaImportController.kt' }
$mediaHelpers = "package com.withyou.couple_photo_prototype`n`nimport java.io.File`n`n" + $mediaRaw.Substring($helperStart)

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
    if (!(Test-Path $groupDir)) { throw "Missing cached ${group}:${name}" }
    $jar = Get-ChildItem $groupDir -Filter "$name-*.jar" -Recurse |
        Where-Object { $_.Name -notmatch '(-sources|-javadoc)\.jar$' } |
        Sort-Object FullName -Descending |
        Select-Object -First 1
    if (!$jar) { throw "Missing cached jar for ${group}:${name}" }
    return $jar.FullName
}

$kotlinVersion = $null
foreach ($candidateVersion in @('2.4.20', '2.3.20')) {
    $c = Find-Jar 'org.jetbrains.kotlin' 'kotlin-compiler-embeddable' $candidateVersion
    $s = Find-Jar 'org.jetbrains.kotlin' 'kotlin-stdlib' $candidateVersion
    $r = Find-Jar 'org.jetbrains.kotlin' 'kotlin-script-runtime' $candidateVersion
    $ref = Find-Jar 'org.jetbrains.kotlin' 'kotlin-reflect' $candidateVersion
    if ($c -and $s -and $r -and $ref) {
        $kotlinVersion = $candidateVersion
        break
    }
}
if (!$kotlinVersion) { throw 'Could not find a complete cached Kotlin compiler toolchain in Gradle caches' }

$stdlib = Find-Jar 'org.jetbrains.kotlin' 'kotlin-stdlib' $kotlinVersion
$compiler = @(
    (Find-Jar 'org.jetbrains.kotlin' 'kotlin-compiler-embeddable' $kotlinVersion),
    $stdlib,
    (Find-Jar 'org.jetbrains.kotlin' 'kotlin-script-runtime' $kotlinVersion),
    (Find-Jar 'org.jetbrains.kotlin' 'kotlin-reflect' $kotlinVersion),
    (Find-Any-Version-Jar 'org.jetbrains.kotlinx' 'kotlinx-coroutines-core-jvm' @('1.9.0', '1.8.1', '1.8.0', '1.7.1')),
    (Find-Any-Version-Jar 'org.jetbrains' 'annotations' @('23.0.0', '13.0'))
) -join ';'

$temp = Join-Path ([IO.Path]::GetTempPath()) ('v62-audio-errors-test-' + [guid]::NewGuid())
New-Item -ItemType Directory $temp | Out-Null
try {
    $stubFiles = @()
    $stubMap = @{
        'StubSystem.kt' = @'
package android.system

object OsConstants {
    const val ENOSPC = 28
    const val EACCES = 13
    const val EPERM = 1
}

class ErrnoException(functionName: String, val errno: Int, cause: Throwable? = null) :
    Exception("$functionName failed: errno=$errno", cause)
'@
        'StubSqlite.kt' = @'
package android.database.sqlite

class SQLiteFullException(message: String = "database or disk is full") : RuntimeException(message)
'@
        'StubActivity.kt' = @'
package android.app

import android.content.ContentResolver
import android.content.Intent
import java.io.File

open class Activity {
    companion object {
        const val RESULT_OK = -1
    }
    val filesDir: File = File(".")
    val contentResolver: ContentResolver = ContentResolver()
    @Suppress("UNUSED_PARAMETER")
    fun startActivityForResult(intent: Intent, requestCode: Int) {}
    open val isInMultiWindowMode: Boolean
        get() = false
    open fun hasWindowFocus(): Boolean = true
}
'@
        'StubContent.kt' = @'
package android.content

import android.database.Cursor
import android.net.Uri
import java.io.InputStream

class ContentResolver {
    @Suppress("UNUSED_PARAMETER")
    fun openInputStream(uri: Uri): InputStream? = null
    @Suppress("UNUSED_PARAMETER")
    fun getType(uri: Uri): String? = null
    @Suppress("UNUSED_PARAMETER")
    fun query(uri: Uri, proj: Array<String>?, sel: String?, args: Array<String>?, sort: String?): Cursor? = null
}

class Intent(val action: String = "") {
    companion object {
        const val ACTION_OPEN_DOCUMENT = "android.intent.action.OPEN_DOCUMENT"
        const val CATEGORY_OPENABLE = "android.intent.category.OPENABLE"
        const val EXTRA_MIME_TYPES = "android.intent.extra.MIME_TYPES"
    }
    var type: String? = null
    var data: Uri? = null
    @Suppress("UNUSED_PARAMETER")
    fun addCategory(category: String): Intent = this
    @Suppress("UNUSED_PARAMETER")
    fun putExtra(name: String, value: Array<String>): Intent = this
}
'@
        'StubCursor.kt' = @'
package android.database

import java.io.Closeable

interface Cursor : Closeable {
    fun moveToFirst(): Boolean
    fun getColumnIndex(columnName: String): Int
    fun isNull(columnIndex: Int): Boolean
    fun getString(columnIndex: Int): String?
    fun getLong(columnIndex: Int): Long
}
'@
        'StubProvider.kt' = @'
package android.provider

object OpenableColumns {
    const val DISPLAY_NAME = "_display_name"
    const val SIZE = "_size"
}
'@
        'StubMedia.kt' = @'
package android.media

class MediaFormat {
    companion object {
        const val KEY_MIME = "mime"
        const val KEY_DURATION = "durationUs"
    }
    @Suppress("UNUSED_PARAMETER")
    fun getString(name: String): String? = null
    @Suppress("UNUSED_PARAMETER")
    fun containsKey(name: String): Boolean = false
    @Suppress("UNUSED_PARAMETER")
    fun getLong(name: String): Long = 0L
}

class MediaExtractor {
    val trackCount: Int = 0
    @Suppress("UNUSED_PARAMETER")
    fun setDataSource(path: String) {}
    @Suppress("UNUSED_PARAMETER")
    fun getTrackFormat(index: Int): MediaFormat = MediaFormat()
    fun release() {}
}

class MediaMetadataRetriever {
    companion object {
        const val METADATA_KEY_DURATION = 9
        const val METADATA_KEY_HAS_AUDIO = 16
    }
    @Suppress("UNUSED_PARAMETER")
    fun setDataSource(path: String) {}
    @Suppress("UNUSED_PARAMETER")
    fun extractMetadata(keyCode: Int): String? = null
    fun release() {}
}
'@
        'StubUri.kt' = @'
package android.net

class Uri
'@
        'StubOs.kt' = @'
package android.os

object Build {
    object VERSION {
        const val SDK_INT = 31
    }
    object VERSION_CODES {
        const val N = 24
    }
}

class Looper {
    companion object {
        fun getMainLooper(): Looper = Looper()
    }
}

class Handler(val looper: Looper) {
    fun post(r: Runnable): Boolean {
        r.run()
        return true
    }
    fun postDelayed(r: Runnable, delayMillis: Long): Boolean {
        r.run()
        return true
    }
    fun removeCallbacks(r: Runnable) {}
}
'@
        'StubFlutterPlugin.kt' = @'
package io.flutter.plugin.common

interface MethodChannel {
    interface Result {
        fun success(result: Any?)
        fun error(errorCode: String, errorMessage: String?, errorDetails: Any?)
        fun notImplemented()
    }
}
'@
    }
    foreach ($entry in $stubMap.GetEnumerator()) {
        $p = Join-Path $temp $entry.Key
        [IO.File]::WriteAllText($p, $entry.Value, [Text.UTF8Encoding]::new($false))
        $stubFiles += $p
    }

    $mediaHelpersKt = Join-Path $temp 'MediaHelpers.kt'
    [IO.File]::WriteAllText($mediaHelpersKt, $mediaHelpers, [Text.UTF8Encoding]::new($false))

    $testKt = Join-Path $temp 'V62AudioAndErrorsTest.kt'
    $testSource = @'
import android.database.sqlite.SQLiteFullException
import android.system.ErrnoException
import android.system.OsConstants
import com.withyou.couple_photo_prototype.AudioImportEngine
import com.withyou.couple_photo_prototype.ErrorClassifier
import com.withyou.couple_photo_prototype.cleanupOrphanAudioParts
import com.withyou.couple_photo_prototype.isDeletablePrivateMediaPath
import java.io.ByteArrayInputStream
import java.io.File
import java.io.IOException
import java.io.InputStream
import java.nio.charset.StandardCharsets
import java.util.concurrent.CancellationException
import java.util.concurrent.RejectedExecutionException
import java.util.zip.ZipException

object V62AudioAndErrorsTest {
    private class CyclicException(message: String) : Exception(message) {
        private var loopCause: Throwable? = null
        fun setLoop(c: Throwable) { loopCause = c }
        override val cause: Throwable? get() = loopCause
    }

    private class RepeatingStream(private val totalBytes: Long) : InputStream() {
        private var emitted = 0L
        override fun read(): Int {
            if (emitted >= totalBytes) return -1
            emitted++
            return 0x41
        }
        override fun read(b: ByteArray, off: Int, len: Int): Int {
            if (emitted >= totalBytes) return -1
            val n = minOf(len.toLong(), totalBytes - emitted).toInt()
            for (i in 0 until n) b[off + i] = 0x41
            emitted += n.toLong()
            return n
        }
    }

    private fun expectAudioError(label: String, expectedCode: String, block: () -> Unit) {
        try {
            block()
            throw AssertionError("FAILED [$label]: expected AudioImportException($expectedCode) but succeeded")
        } catch (error: AudioImportEngine.AudioImportException) {
            if (error.errorCode != expectedCode) {
                throw AssertionError("FAILED [$label]: expected=$expectedCode, got=${error.errorCode} (${error.message})")
            }
        }
    }

    @JvmStatic
    fun main(args: Array<String>) {
        val rootDir = File(args[0])
        var passed = 0
        fun assertTrue(name: String, condition: Boolean, detail: String = "") {
            if (!condition) throw AssertionError("FAILED [$name]: $detail")
            passed++
            println("[PASS] $name")
        }

        // 1. ErrorClassifier: 沿 cause 链识别 ENOSPC / SQLiteFullException / SecurityException / ZipException / Cancellation / Busy
        run {
            val nestedEnospc = IOException("write failed", ErrnoException("write", OsConstants.ENOSPC))
            assertTrue(
                "ErrnoException ENOSPC nested in cause chain -> disk_full",
                ErrorClassifier.classify(nestedEnospc) == ErrorClassifier.CODE_DISK_FULL,
            )
            assertTrue(
                "SQLiteFullException -> disk_full",
                ErrorClassifier.classify(SQLiteFullException()) == ErrorClassifier.CODE_DISK_FULL,
            )
            assertTrue(
                "No space left message -> disk_full",
                ErrorClassifier.classify(IOException("ENOSPC: No space left on device")) == ErrorClassifier.CODE_DISK_FULL,
            )
            assertTrue(
                "SecurityException -> permission_denied",
                ErrorClassifier.classify(RuntimeException(SecurityException("denied"))) == ErrorClassifier.CODE_PERMISSION_DENIED,
            )
            assertTrue(
                "ZipException -> corrupted_archive",
                ErrorClassifier.classify(ZipException("bad header")) == ErrorClassifier.CODE_CORRUPTED_ARCHIVE,
            )
            assertTrue(
                "CancellationException & RejectedExecutionException -> cancelled / busy",
                ErrorClassifier.classify(CancellationException()) == ErrorClassifier.CODE_CANCELLED &&
                    ErrorClassifier.classify(RejectedExecutionException()) == ErrorClassifier.CODE_BUSY,
            )
        }

        // 2. ErrorClassifier: 自环 cause 链不死循环，安全回落 fallback
        run {
            val a = CyclicException("loop A")
            val b = CyclicException("loop B")
            a.setLoop(b)
            b.setLoop(a)
            assertTrue(
                "Cyclic exception cause chain terminates safely with fallback",
                ErrorClassifier.classify(a, ErrorClassifier.CODE_IO_ERROR) == ErrorClassifier.CODE_IO_ERROR,
            )
        }

        // 3. DiagnosticRing: 80 条上限环形淘汰 + 严禁路径/中文/异常原文泄漏
        run {
            ErrorClassifier.DiagnosticRing.clear()
            for (i in 1..95) {
                ErrorClassifier.DiagnosticRing.record("storage", "write", "disk_full", count = i, timestampMs = i.toLong())
            }
            val snap = ErrorClassifier.DiagnosticRing.snapshot()
            assertTrue(
                "DiagnosticRing caps at 80 entries and evicts oldest FIFO",
                snap.size == 80 && snap.first()["count"] == 16 && snap.last()["count"] == 95,
                "size=${snap.size}, first=${snap.firstOrNull()}, last=${snap.lastOrNull()}",
            )

            ErrorClassifier.DiagnosticRing.clear()
            ErrorClassifier.DiagnosticRing.record(
                module = "/data/user/0/com.withyou/files/user_audio/secret.mp3",
                action = "写悄悄话：我好想你",
                code = "java.io.IOException: /private/path/晴天.mp3",
                count = 1,
                timestampMs = 123456L,
            )
            val sanitized = ErrorClassifier.DiagnosticRing.snapshot().single()
            assertTrue(
                "DiagnosticRing strictly rejects paths, Chinese text, and raw exception messages",
                sanitized.keys == setOf("timestampMs", "module", "action", "code", "count") &&
                    sanitized["module"] == "native" &&
                    sanitized["action"] == "event" &&
                    sanitized["code"] == ErrorClassifier.CODE_IO_ERROR,
                "sanitized=$sanitized",
            )

            ErrorClassifier.DiagnosticRing.clear()
            ErrorClassifier.DiagnosticRing.record(
                module = "user_photos_leak",
                action = "user_audio_import",
                code = "library_state_corrupt",
                count = 1,
                timestampMs = 200000L,
            )
            ErrorClassifier.DiagnosticRing.record(
                module = "memories_state",
                action = "user_photos",
                code = "user_audio",
                count = 1,
                timestampMs = 200001L,
            )
            val storageLeakSnap = ErrorClassifier.DiagnosticRing.snapshot()
            assertTrue(
                "DiagnosticRing blocks private storage keyword substrings (user_photos/user_audio/library_state/memories_state)",
                storageLeakSnap.size == 2 &&
                    storageLeakSnap.all {
                        it["module"] == "native" &&
                            it["action"] == "event" &&
                            it["code"] == ErrorClassifier.CODE_IO_ERROR
                    },
                "storageLeakSnap=$storageLeakSnap",
            )
        }

        // 4. AudioImportEngine: 拦截加密扩展名 (.ncm/.qmc/.qmc0/.qmc3/.mgg/.mflac/.kgm) 及 NCM 改后缀魔数
        val audioDir = File(rootDir, "files/user_audio").apply { mkdirs() }
        run {
            for (ext in listOf("ncm", "qmc", "qmc0", "qmc3", "mgg", "mflac", "kgm")) {
                expectAudioError("Encrypted .$ext rejected", ErrorClassifier.CODE_UNSUPPORTED_AUDIO) {
                    AudioImportEngine.importAudioStream(
                        audioDir = audioDir,
                        source = ByteArrayInputStream(ByteArray(1024)),
                        displayName = "周杰伦-晴天.$ext",
                        mimeType = "audio/mpeg",
                        availableSpaceBytes = 256L * 1024L * 1024L,
                        audioProbe = { AudioImportEngine.AudioProbeResult(true, 180_000L) },
                    )
                }
            }
            val disguisedNcm = "CTENFDAM".toByteArray(StandardCharsets.US_ASCII) + ByteArray(512) { 0x33 }
            expectAudioError("Renamed NCM magic header rejected", ErrorClassifier.CODE_UNSUPPORTED_AUDIO) {
                AudioImportEngine.importAudioStream(
                    audioDir = audioDir,
                    source = ByteArrayInputStream(disguisedNcm),
                    displayName = "fake_song.mp3",
                    mimeType = "audio/mpeg",
                    availableSpaceBytes = 256L * 1024L * 1024L,
                    audioProbe = { AudioImportEngine.AudioProbeResult(true, 180_000L) },
                )
            }
            assertTrue(
                "Encrypted formats & disguised NCM magic blocked with zero temp leftovers",
                audioDir.listFiles().isNullOrEmpty(),
            )
        }

        // 5. AudioImportEngine: 25 MB 流式硬熔断（未知 declaredSize 仍中途熔断并删临时文件）
        run {
            expectAudioError("Stream > 25MB aborted mid-copy with audio_too_large", ErrorClassifier.CODE_AUDIO_TOO_LARGE) {
                AudioImportEngine.importAudioStream(
                    audioDir = audioDir,
                    source = RepeatingStream(AudioImportEngine.MAX_AUDIO_BYTES + 4096L),
                    displayName = "huge_lossless.wav",
                    mimeType = "audio/wav",
                    declaredSizeBytes = -1L,
                    availableSpaceBytes = 512L * 1024L * 1024L,
                    audioProbe = { AudioImportEngine.AudioProbeResult(true, 200_000L) },
                )
            }
            assertTrue(
                "25MB hard breaker leaves no .audio.part residue",
                audioDir.listFiles().isNullOrEmpty(),
            )
        }

        // 6. AudioImportEngine: 时长边界（<3s 拒、>15min 拒、无音轨拒）
        run {
            expectAudioError("< 3s rejected as audio_too_short", ErrorClassifier.CODE_AUDIO_TOO_SHORT) {
                AudioImportEngine.importAudioStream(
                    audioDir = audioDir,
                    source = ByteArrayInputStream(ByteArray(2048) { 0x11 }),
                    displayName = "beep.mp3",
                    mimeType = "audio/mpeg",
                    availableSpaceBytes = 256L * 1024L * 1024L,
                    audioProbe = { AudioImportEngine.AudioProbeResult(true, 2_999L) },
                )
            }
            expectAudioError("> 15min rejected as audio_too_long", ErrorClassifier.CODE_AUDIO_TOO_LONG) {
                AudioImportEngine.importAudioStream(
                    audioDir = audioDir,
                    source = ByteArrayInputStream(ByteArray(2048) { 0x11 }),
                    displayName = "podcast.m4a",
                    mimeType = "audio/mp4",
                    availableSpaceBytes = 256L * 1024L * 1024L,
                    audioProbe = { AudioImportEngine.AudioProbeResult(true, 900_001L) },
                )
            }
            expectAudioError("No audio track rejected as unsupported_audio", ErrorClassifier.CODE_UNSUPPORTED_AUDIO) {
                AudioImportEngine.importAudioStream(
                    audioDir = audioDir,
                    source = ByteArrayInputStream(ByteArray(2048) { 0x11 }),
                    displayName = "not_audio.mp3",
                    mimeType = "audio/mpeg",
                    availableSpaceBytes = 256L * 1024L * 1024L,
                    audioProbe = { null },
                )
            }
            assertTrue(
                "Duration & track checks reject invalid audio cleanly",
                audioDir.listFiles().isNullOrEmpty(),
            )
        }

        // 7. AudioImportEngine: 合法音频原子提交、40 字曲名裁剪与默认兜底
        run {
            val payload = ByteArray(4096) { (it and 0x7F).toByte() }
            val imported = AudioImportEngine.importAudioStream(
                audioDir = audioDir,
                source = ByteArrayInputStream(payload),
                displayName = "  夏夜晚风   (Acoustic Live Version 2026 Special Collector Edition Extended).m4a  ",
                mimeType = "audio/x-m4a",
                availableSpaceBytes = 256L * 1024L * 1024L,
                id = "track-001",
                audioProbe = { AudioImportEngine.AudioProbeResult(true, 215_400L) },
            )
            val savedFile = File(imported.path)
            val collision = runCatching {
                AudioImportEngine.importAudioStream(
                    audioDir = audioDir,
                    source = ByteArrayInputStream(payload + byteArrayOf(42)),
                    displayName = "second.m4a",
                    mimeType = "audio/x-m4a",
                    availableSpaceBytes = 256L * 1024L * 1024L,
                    id = "track-001",
                    audioProbe = { AudioImportEngine.AudioProbeResult(true, 215_400L) },
                )
            }
            assertTrue("Conflicting import must preserve original audio",
                collision.isFailure && savedFile.readBytes().contentEquals(payload))
            assertTrue(
                "Valid audio committed atomically with safe extension & <= 40-char title",
                savedFile.isFile &&
                    savedFile.name == "track-001.m4a" &&
                    savedFile.readBytes().contentEquals(payload) &&
                    imported.durationMs == 215_400 &&
                    imported.title.length <= 40 &&
                    imported.title.startsWith("夏夜晚风") &&
                    !File(audioDir, "track-001.audio.part").exists(),
                "imported=$imported",
            )
            assertTrue(
                "Empty displayName falls back to default title",
                AudioImportEngine.extractDisplayTitle("   ") == AudioImportEngine.DEFAULT_TITLE &&
                    AudioImportEngine.extractDisplayTitle(".mp3") == AudioImportEngine.DEFAULT_TITLE,
            )
        }

        // 8. MediaImportController 双白名单删除校验 + user_audio/*.audio.part 孤儿清理
        run {
            val photosDir = File(rootDir, "files/user_photos").apply { mkdirs() }
            val validPhoto = File(photosDir, "a.photo").apply { writeBytes(ByteArray(16)) }
            val validAudio = File(audioDir, "track-001.m4a")
            val escaped = File(photosDir, "../library_state.json")
            val nestedAudio = File(audioDir, "sub/track.mp3")

            assertTrue(
                "Delete whitelist allows user_photos and user_audio while blocking path traversal & nested dirs",
                isDeletablePrivateMediaPath(validPhoto.absolutePath, photosDir, audioDir) &&
                    isDeletablePrivateMediaPath(validAudio.absolutePath, photosDir, audioDir) &&
                    !isDeletablePrivateMediaPath(escaped.absolutePath, photosDir, audioDir) &&
                    !isDeletablePrivateMediaPath(nestedAudio.absolutePath, photosDir, audioDir) &&
                    !isDeletablePrivateMediaPath(File(rootDir, "files/library_state.json").absolutePath, photosDir, audioDir),
            )

            val now = System.currentTimeMillis()
            val expiredOrphan = File(audioDir, "old.audio.part").apply {
                writeBytes(ByteArray(32))
                setLastModified(now - 2L * 60L * 60L * 1000L) // 2h ago
            }
            val activeTemp = File(audioDir, "in_progress.audio.part").apply {
                writeBytes(ByteArray(32))
                setLastModified(now - 2L * 60L * 60L * 1000L)
            }
            val freshTemp = File(audioDir, "fresh.audio.part").apply {
                writeBytes(ByteArray(32))
                setLastModified(now - 5L * 60L * 1000L) // 5min ago
            }
            val removedCount = cleanupOrphanAudioParts(
                audioDir = audioDir,
                activeTempName = activeTemp.name,
                nowMs = now,
                expireMs = 60L * 60L * 1000L,
            )
            assertTrue(
                "Orphan audio cleanup removes only expired inactive .audio.part and preserves committed/active/fresh files",
                removedCount == 1 &&
                    !expiredOrphan.exists() &&
                    activeTemp.isFile &&
                    freshTemp.isFile &&
                    validAudio.isFile,
                "removed=$removedCount",
            )
        }

        println("V6.2 audio & error matrix passed ($passed assertions)")
    }
}
'@
    [IO.File]::WriteAllText($testKt, $testSource, [Text.UTF8Encoding]::new($false))

    $classesDir = Join-Path $temp 'classes'
    $compileArgs = @('-cp', $compiler, 'org.jetbrains.kotlin.cli.jvm.K2JVMCompiler', '-no-stdlib', '-no-reflect', '-classpath', $stdlib, '-d', $classesDir) + $stubFiles + @($errorClassifierSource, $audioImportSource, $mediaHelpersKt, $testKt)
    & java @compileArgs
    if ($LASTEXITCODE -ne 0) { throw 'Kotlin compilation failed' }

    & java -cp ($classesDir + ';' + $stdlib) V62AudioAndErrorsTest $temp
    if ($LASTEXITCODE -ne 0) { throw 'V6.2 audio & error matrix failed' }
} finally {
    Remove-Item -LiteralPath $temp -Recurse -Force
}
