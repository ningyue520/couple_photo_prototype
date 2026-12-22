$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$backupPolicySource = Join-Path $root 'android/app/src/main/kotlin/com/withyou/couple_photo_prototype/BackupArchivePolicy.kt'
$wye1CryptoSource = Join-Path $root 'android/app/src/main/kotlin/com/withyou/couple_photo_prototype/Wye1CryptoStream.kt'
$backupEngineSource = Join-Path $root 'android/app/src/main/kotlin/com/withyou/couple_photo_prototype/BackupArchiveEngine.kt'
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

$temp = Join-Path ([IO.Path]::GetTempPath()) ('v125-e-google-backup-' + [guid]::NewGuid())
New-Item -ItemType Directory $temp | Out-Null
try {
    # Extract OrgJsonStub + minimal Android stubs from native_backup_archive_test.ps1 lines 68-311
    $origLines = Get-Content (Join-Path $root 'test/native_backup_archive_test.ps1') -Encoding UTF8
    $jsonStubKt = Join-Path $temp 'OrgJsonStub.kt'
    $jsonStubBody = ($origLines[67..310] -join "`n")
    [IO.File]::WriteAllText($jsonStubKt, $jsonStubBody, [Text.UTF8Encoding]::new($false))

    $stubsKt = Join-Path $temp 'AndroidStubs.kt'
    $stubsBody = @'
package android.system
object OsConstants { const val ENOSPC = 28; const val EACCES = 13; const val EPERM = 1 }
class ErrnoException(functionName: String, val errno: Int, cause: Throwable? = null) : Exception("$functionName failed: errno=$errno", cause)
'@
    [IO.File]::WriteAllText($stubsKt, $stubsBody, [Text.UTF8Encoding]::new($false))

    $stubSqliteKt = Join-Path $temp 'StubSqlite.kt'
    [IO.File]::WriteAllText($stubSqliteKt, "package android.database.sqlite`nclass SQLiteFullException(message: String = `"full`") : RuntimeException(message)`n", [Text.UTF8Encoding]::new($false))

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

    $testKt = Join-Path $temp 'V125EGoogleBackupMigrationNativeTest.kt'
    $testSource = @'
import com.withyou.couple_photo_prototype.BackupArchiveEngine
import com.withyou.couple_photo_prototype.BackupArchivePolicy
import com.withyou.couple_photo_prototype.Wye1CryptoStream
import com.withyou.couple_photo_prototype.preflightLanMigration
import org.json.JSONObject
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.File
import java.nio.charset.StandardCharsets
import java.security.MessageDigest
import java.util.zip.ZipEntry
import java.util.zip.ZipFile
import java.util.zip.ZipOutputStream

object V125EGoogleBackupMigrationNativeTest {
    private var passed = 0
    private var failed = 0

    private fun check(name: String, cond: Boolean, detail: String = "") {
        if (cond) {
            passed++
            println("[PASS] $name")
        } else {
            failed++
            System.err.println("[FAIL] $name" + if (detail.isNotEmpty()) " :: $detail" else "")
        }
    }

    private fun sha256(file: File): String {
        val md = MessageDigest.getInstance("SHA-256")
        file.inputStream().use { input ->
            val buf = ByteArray(8192)
            while (true) {
                val n = input.read(buf)
                if (n <= 0) break
                md.update(buf, 0, n)
            }
        }
        return md.digest().joinToString("") { "%02x".format(it) }
    }

    private fun fakeJpeg(seed: String): ByteArray =
        byteArrayOf(0xFF.toByte(), 0xD8.toByte(), 0xFF.toByte(), 0xE0.toByte()) +
            seed.toByteArray(StandardCharsets.UTF_8) +
            byteArrayOf(0xFF.toByte(), 0xD9.toByte())

    private fun fakeMp4(seed: String): ByteArray =
        byteArrayOf(
            0, 0, 0, 24,
            'f'.code.toByte(), 't'.code.toByte(), 'y'.code.toByte(), 'p'.code.toByte(),
            'm'.code.toByte(), 'p'.code.toByte(), '4'.code.toByte(), '2'.code.toByte(),
            0, 0, 0, 0,
            'm'.code.toByte(), 'p'.code.toByte(), '4'.code.toByte(), '2'.code.toByte(),
            'i'.code.toByte(), 's'.code.toByte(), 'o'.code.toByte(), 'm'.code.toByte(),
        ) + ("mdat:$seed:0123456789abcdef").toByteArray(StandardCharsets.UTF_8)

    private fun fakeM4a(seed: String): ByteArray =
        byteArrayOf(
            0, 0, 0, 20,
            'f'.code.toByte(), 't'.code.toByte(), 'y'.code.toByte(), 'p'.code.toByte(),
            'M'.code.toByte(), '4'.code.toByte(), 'A'.code.toByte(), ' '.code.toByte(),
            0, 0, 0, 0,
            'm'.code.toByte(), 'p'.code.toByte(), '4'.code.toByte(), '2'.code.toByte(),
        ) + ("voice:$seed").toByteArray(StandardCharsets.UTF_8)

    private fun fakeWyvs(seed: String): ByteArray =
        byteArrayOf('W'.code.toByte(), 'Y'.code.toByte(), 'V'.code.toByte(), 'S'.code.toByte()) +
            ByteArray(60) { i -> (seed.hashCode() + i).toByte() }

    private fun fakeWyvm(seed: String): ByteArray =
        byteArrayOf('W'.code.toByte(), 'Y'.code.toByte(), 'V'.code.toByte(), 'M'.code.toByte()) +
            ByteArray(64) { i -> (seed.hashCode() * 3 + i).toByte() }

    private fun seedLibrary(
        dir: File,
        tag: String,
        withVault: Boolean,
        withImportArtifacts: Boolean,
    ): Map<String, String> {
        val photosDir = File(dir, "user_photos").apply { mkdirs() }
        val audioDir = File(dir, "user_audio").apply { mkdirs() }
        val voiceDir = File(dir, "user_voice").apply { mkdirs() }

        val stillPhoto = File(photosDir, "${tag}_still.photo").apply { writeBytes(fakeJpeg("${tag}_still")) }
        val livePhoto = File(photosDir, "${tag}_live.photo").apply { writeBytes(fakeJpeg("${tag}_live")) }
        val liveVideo = File(photosDir, "${tag}_live.motion.mp4").apply { writeBytes(fakeMp4("${tag}_live_v")) }
        val customAudio = File(audioDir, "${tag}_bgm.m4a").apply { writeBytes(fakeM4a("${tag}_bgm")) }
        val voiceName = "vn_${tag}_12345678.m4a"
        val voiceFile = File(voiceDir, voiceName).apply { writeBytes(fakeM4a("${tag}_voice")) }

        val stillSha = sha256(stillPhoto)
        val liveSha = sha256(livePhoto)

        val libJson = """
            {
              "schemaVersion": 3,
              "albums": [
                {
                  "albumId": "alb_$tag",
                  "title": "Synthetic $tag",
                  "bgmPath": "${customAudio.absolutePath.replace("\\", "\\\\")}",
                  "photos": [
                    {
                      "id": "photo_${tag}_1",
                      "assetPath": "${stillPhoto.absolutePath.replace("\\", "\\\\")}",
                      "mediaType": "still",
                      "sha256": "$stillSha"
                    },
                    {
                      "id": "photo_${tag}_2",
                      "assetPath": "${livePhoto.absolutePath.replace("\\", "\\\\")}",
                      "mediaType": "motion_photo",
                      "motionVideoPath": "${liveVideo.absolutePath.replace("\\", "\\\\")}",
                      "sha256": "$liveSha"
                    }
                  ]
                }
              ],
              "trashItems": []
            }
        """.trimIndent()
        File(dir, BackupArchiveEngine.ENTRY_LIBRARY).writeText(libJson, StandardCharsets.UTF_8)
        File(dir, "${BackupArchiveEngine.ENTRY_LIBRARY}.bak").writeText(libJson, StandardCharsets.UTF_8)
        File(dir, "${BackupArchiveEngine.ENTRY_LIBRARY}.tmp").writeText("""{"stale":true}""", StandardCharsets.UTF_8)

        val memJson = """
            {
              "schemaVersion": 3,
              "hearts": {"photo_${tag}_1": 2},
              "whispers": {
                "photo_${tag}_1": [
                  {
                    "id": "w_${tag}_1",
                    "text": "Synthetic note $tag",
                    "voiceFileName": "$voiceName",
                    "voiceDurationMs": 1800
                  }
                ]
              }
            }
        """.trimIndent()
        File(dir, BackupArchiveEngine.ENTRY_MEMORIES).writeText(memJson, StandardCharsets.UTF_8)
        File(dir, BackupArchiveEngine.ENTRY_RITUALS).writeText("""{"schemaVersion":2,"timeCapsules":[]}""", StandardCharsets.UTF_8)

        if (withVault) {
            File(dir, BackupArchiveEngine.ENTRY_VAULT_HEADER).writeText("""{"version":1,"tag":"$tag"}""", StandardCharsets.UTF_8)
            File(dir, BackupArchiveEngine.ENTRY_VAULT_STATE_PRIMARY).writeBytes(fakeWyvs("${tag}_vs"))
            val vpDir = File(dir, "vault_media/primary").apply { mkdirs() }
            File(vpDir, "${tag}_secret.wyvm").writeBytes(fakeWyvm("${tag}_sec"))
        }

        if (withImportArtifacts) {
            val rep = """{"version":1,"batches":[{"batchId":"b_$tag","targetAlbumId":"alb_$tag","createdAtMs":1000,"finished":true,"items":[{"state":"imported","photoId":"photo_${tag}_1"}],"chunks":[]}]}"""
            File(dir, "import_report_history.json").writeText(rep, StandardCharsets.UTF_8)
            File(dir, "import_report_history.json.bak").writeText(rep, StandardCharsets.UTF_8)
            File(dir, "import_report_history.json.tmp").writeText("""{"tmp":true}""", StandardCharsets.UTF_8)
            val tri = """{"version":1,"batches":[{"id":"t_$tag","createdAtMs":1000,"photos":["photo_${tag}_1"],"completed":[]}]}"""
            File(dir, "import_triage_state.json").writeText(tri, StandardCharsets.UTF_8)
            File(dir, "import_triage_state.json.bak").writeText(tri, StandardCharsets.UTF_8)
            File(dir, "import_triage_state.json.tmp").writeText("""{"tmp":true}""", StandardCharsets.UTF_8)
            val mi = File(dir, "media_imports").apply { mkdirs() }
            File(mi, "11111111-1111-4111-8111-111111111111.json").writeText("""{"operationId":"11111111-1111-4111-8111-111111111111","state":"ready","items":[]}""", StandardCharsets.UTF_8)
            File(mi, "22222222-2222-4222-8222-222222222222.tmp").writeText("""{"operationId":"22222222-2222-4222-8222-222222222222","state":"working"}""", StandardCharsets.UTF_8)
        }

        return mapOf(
            "still" to stillSha,
            "live" to liveSha,
            "motion" to sha256(liveVideo),
            "audio" to sha256(customAudio),
            "voice" to sha256(voiceFile),
            "voiceName" to voiceName,
        )
    }

    @JvmStatic
    fun main(args: Array<String>) {
        val root = File(args[0])
        try {
            // === Case 1: Export & migration whitelist excludes import reports, triage, media_imports, .bak/.tmp, and vault when includeVault=false ===
            val libADir = File(root, "c1_libA").apply { mkdirs() }
            val hashesA = seedLibrary(libADir, "libA", withVault = true, withImportArtifacts = true)
            val archiveA = File(root, "c1_public.withyou")
            val summaryA = BackupArchiveEngine.exportLibrarySnapshotToTempFile(
                filesDir = libADir,
                tempArchiveFile = archiveA,
                includeVault = false,
                availableSpaceBytes = 512L * 1024L * 1024L,
            )
            val entriesA = ZipFile(archiveA).use { zf -> zf.entries().asSequence().map { it.name }.toSet() }
            check("C1a: Public backup excludes vault", !summaryA.hasVault && summaryA.vaultItemCount == 0 && entriesA.none { it.contains("vault") || it.endsWith(".wyvm") })
            check("C1b: Backup excludes report/triage/media_imports/.bak/.tmp",
                entriesA.none { it.contains("import_report") || it.contains("import_triage") || it.contains("media_imports") || it.endsWith(".bak") || it.endsWith(".tmp") })
            check("C1c: Backup includes still, motion photo + video, audio, voice",
                summaryA.photoCount == 2 && summaryA.motionPhotoCount == 1 && summaryA.voiceNoteCount == 1 && summaryA.customAudioCount == 1 &&
                    entriesA.contains("user_photos/libA_still.photo") &&
                    entriesA.contains("user_photos/libA_live.motion.mp4") &&
                    entriesA.contains("user_voice/${hashesA["voiceName"]}"))

            // WYE1 encrypted backup round-trip + tamper + wrong passphrase
            val encA = File(root, "c1_enc.withyou")
            BackupArchiveEngine.exportLibrarySnapshotToTempFile(
                filesDir = libADir,
                tempArchiveFile = encA,
                passphrase = "StageE_Pass_01",
                includeVault = false,
                availableSpaceBytes = 512L * 1024L * 1024L,
            )
            check("C1d: WYE1 file header valid", Wye1CryptoStream.isWye1File(encA))
            val decOut = File(root, "c1_dec.zip")
            Wye1CryptoStream.decryptFileToFile(encA, decOut, "StageE_Pass_01", 512L * 1024L * 1024L)
            val decEntries = ZipFile(decOut).use { zf -> zf.entries().asSequence().map { it.name }.toSet() }
            check("C1e: WYE1 encrypted public backup still excludes vault and reports",
                decEntries.none { it.contains("vault") || it.contains("import_report") || it.contains("import_triage") || it.contains("media_imports") })

            var wrongPassRejected = false
            try {
                Wye1CryptoStream.decryptFileToFile(encA, File(root, "bad_dec.zip"), "WrongPass", 512L * 1024L * 1024L)
            } catch (e: BackupArchiveEngine.BackupException) {
                wrongPassRejected = (e.errorCode == "wrong_passphrase")
            }
            check("C1f: WYE1 wrong passphrase rejected", wrongPassRejected)

            // Preflight LAN migration counts match original strategy
            val preflight = BackupArchiveEngine.preflightLanMigration(libADir, null, null)
            check("C1g: LAN migration preflight reports exact photo/motion/voice/vault counts",
                preflight["albums"] == 1 && preflight["originals"] == 2 && preflight["motion"] == 1 && preflight["voice"] == 1 && preflight["vault"] == 1)

            // === Case 2: Cross-library restore (Library B over Library A) MUST clear A's report, triage, .bak/.tmp, and media_imports/ ===
            val devA = File(root, "c2_devA").apply { mkdirs() }
            val srcB = File(root, "c2_srcB").apply { mkdirs() }
            seedLibrary(devA, "libA", withVault = true, withImportArtifacts = true)
            val hashesB = seedLibrary(srcB, "libB", withVault = false, withImportArtifacts = false)
            val archiveB = File(root, "c2_libB.withyou")
            BackupArchiveEngine.exportLibrarySnapshotToTempFile(
                filesDir = srcB,
                tempArchiveFile = archiveB,
                includeVault = false,
                availableSpaceBytes = 512L * 1024L * 1024L,
            )

            BackupArchiveEngine.commitRestoreArchive(
                archiveFile = archiveB,
                filesDir = devA,
                sandboxDir = File(root, "c2_sb"),
                rollbackDir = File(root, "c2_rb"),
                availableSpaceBytes = 512L * 1024L * 1024L,
                imageValidator = { it.isFile && it.length() > 4 },
                replaceLocalVault = false,
            )

            check("C2a: Restored Library B media hashes match",
                sha256(File(devA, "user_photos/libB_still.photo")) == hashesB["still"] &&
                    sha256(File(devA, "user_photos/libB_live.motion.mp4")) == hashesB["motion"] &&
                    sha256(File(devA, "user_voice/${hashesB["voiceName"]}")) == hashesB["voice"] &&
                    !File(devA, "user_photos/libA_still.photo").exists())
            check("C2b: Local vault preserved when restoring public archive",
                File(devA, "vault_media/primary/libA_secret.wyvm").isFile)
            check("C2c: Old import_report_history.json (+bak/tmp) cleared on restore commit",
                !File(devA, "import_report_history.json").exists() &&
                    !File(devA, "import_report_history.json.bak").exists() &&
                    !File(devA, "import_report_history.json.tmp").exists(),
                "still exists: report=${File(devA, "import_report_history.json").exists()} bak=${File(devA, "import_report_history.json.bak").exists()} tmp=${File(devA, "import_report_history.json.tmp").exists()}")
            check("C2d: Old import_triage_state.json (+bak/tmp) cleared on restore commit",
                !File(devA, "import_triage_state.json").exists() &&
                    !File(devA, "import_triage_state.json.bak").exists() &&
                    !File(devA, "import_triage_state.json.tmp").exists(),
                "still exists: triage=${File(devA, "import_triage_state.json").exists()}")
            val leftoverJournals = File(devA, "media_imports").listFiles()?.map { it.name }.orEmpty()
            check("C2e: Old media_imports/ journals & .tmp cleared on restore commit",
                leftoverJournals.isEmpty(),
                "leftover=$leftoverJournals")

            // === Case 3: Corrupt archive, insufficient space, truncated stream, and mid-swap rollback MUST NOT lose original Library A or its reports ===
            val devRb = File(root, "c3_devRb").apply { mkdirs() }
            val hashesRb = seedLibrary(devRb, "libA", withVault = true, withImportArtifacts = true)
            val origReportSha = sha256(File(devRb, "import_report_history.json"))
            val origTriageSha = sha256(File(devRb, "import_triage_state.json"))
            val origJournalSha = sha256(File(devRb, "media_imports/11111111-1111-4111-8111-111111111111.json"))

            // 3a. Corrupt archive rejected without mutating devRb
            val corruptZip = File(root, "c3_corrupt.withyou").apply {
                val b = archiveB.readBytes()
                writeBytes(b.copyOf(b.size / 2))
            }
            var corruptCaught = false
            try {
                BackupArchiveEngine.commitRestoreArchive(
                    archiveFile = corruptZip,
                    filesDir = devRb,
                    sandboxDir = File(root, "c3_sb1"),
                    rollbackDir = File(root, "c3_rb1"),
                    availableSpaceBytes = 512L * 1024L * 1024L,
                    imageValidator = { true },
                )
            } catch (_: BackupArchiveEngine.BackupException) {
                corruptCaught = true
            }
            check("C3a: Corrupt archive rejected and original intact",
                corruptCaught && sha256(File(devRb, "user_photos/libA_still.photo")) == hashesRb["still"] &&
                    sha256(File(devRb, "import_report_history.json")) == origReportSha)

            // 3b. Insufficient space rejected without mutating devRb
            var spaceCaught = false
            try {
                BackupArchiveEngine.commitRestoreArchive(
                    archiveFile = archiveB,
                    filesDir = devRb,
                    sandboxDir = File(root, "c3_sb2"),
                    rollbackDir = File(root, "c3_rb2"),
                    availableSpaceBytes = 2048L,
                    imageValidator = { true },
                )
            } catch (e: BackupArchiveEngine.BackupException) {
                spaceCaught = (e.errorCode == "insufficient_space")
            }
            check("C3b: Insufficient space rejected and original intact",
                spaceCaught && sha256(File(devRb, "user_photos/libA_still.photo")) == hashesRb["still"])

            // 3c. Interrupted streaming migration rejected without mutating devRb
            var streamCaught = false
            try {
                val cut = archiveB.readBytes().let { it.copyOf(it.size / 3) }
                BackupArchiveEngine.commitRestoreArchive(
                    archiveFile = null,
                    archiveInput = ByteArrayInputStream(cut),
                    filesDir = devRb,
                    sandboxDir = File(root, "c3_sb3"),
                    rollbackDir = File(root, "c3_rb3"),
                    availableSpaceBytes = 512L * 1024L * 1024L,
                    imageValidator = { true },
                )
            } catch (e: BackupArchiveEngine.BackupException) {
                streamCaught = (e.errorCode == "corrupt_archive")
            }
            check("C3c: Interrupted migration stream rejected and original intact",
                streamCaught && sha256(File(devRb, "user_photos/libA_still.photo")) == hashesRb["still"])

            // 3d. Mid-swap write failure -> immediate rollback MUST preserve Library A media, vault, AND local import reports/triage/journals!
            var destructiveOnInvalidateCalls = 0
            val localOnly = listOf("memories_state.delta.ndjson", "couple_space_state.json", "couple_space_state.json.bak")
            localOnly.forEach { File(devRb, it).writeText("library-A") }
            var midSwapThrew = false
            try {
                BackupArchiveEngine.commitRestoreArchive(
                    archiveFile = archiveB,
                    filesDir = devRb,
                    sandboxDir = File(root, "c3_sb4"),
                    rollbackDir = File(root, "c3_rb4"),
                    availableSpaceBytes = 512L * 1024L * 1024L,
                    imageValidator = { it.isFile && it.length() > 4 },
                    onBeforeFinalizeSwap = { throw java.io.IOException("Simulated disk write failure") },
                    onInvalidateStateWal = {
                        // Mirrors MainActivity's restore-commit cleanup callback
                        destructiveOnInvalidateCalls++
                        File(devRb, "import_report_history.json").delete()
                        File(devRb, "import_triage_state.json").delete()
                    },
                )
            } catch (e: BackupArchiveEngine.BackupException) {
                midSwapThrew = (e.errorCode == "io_error")
            }
            check("C3d: Mid-swap failure throws io_error and rolls back original media + vault",
                midSwapThrew &&
                    sha256(File(devRb, "user_photos/libA_still.photo")) == hashesRb["still"] &&
                    sha256(File(devRb, "user_photos/libA_live.motion.mp4")) == hashesRb["motion"] &&
                    sha256(File(devRb, "user_voice/${hashesRb["voiceName"]}")) == hashesRb["voice"] &&
                    File(devRb, "vault_media/primary/libA_secret.wyvm").isFile)
            check("C3e: Rollback MUST NOT invoke destructive commit-only invalidation or delete Library A's import reports/triage/journals",
                destructiveOnInvalidateCalls == 0 &&
                    File(devRb, "import_report_history.json").isFile &&
                    sha256(File(devRb, "import_report_history.json")) == origReportSha &&
                    File(devRb, "import_triage_state.json").isFile &&
                    sha256(File(devRb, "import_triage_state.json")) == origTriageSha &&
                    File(devRb, "media_imports/11111111-1111-4111-8111-111111111111.json").isFile &&
                    sha256(File(devRb, "media_imports/11111111-1111-4111-8111-111111111111.json")) == origJournalSha,
                "destructiveCalls=$destructiveOnInvalidateCalls reportExists=${File(devRb, "import_report_history.json").exists()} triageExists=${File(devRb, "import_triage_state.json").exists()}")

            check("F1: Rollback restores old interactions and both pairing snapshots",
                localOnly.all { File(devRb, it).readText() == "library-A" })
            run {
                val files = File(root, "f_partial").apply { mkdirs() }
                val rb = File(root, "f_partial_rb").apply { mkdirs() }
                val tx = File(files, BackupArchiveEngine.RESTORE_TX_FILE_NAME)
                val partial = File(files, BackupArchiveEngine.ENTRY_RITUALS).apply { writeText("foreign") }
                tx.writeText(JSONObject().apply {
                    put("phase", "SWAP_FILES")
                    put("sessionId", "f_partial")
                    put("rollbackDir", rb.absolutePath)
                    put("touchedItems", org.json.JSONArray().put(partial.name))
                    put("backedUpItems", org.json.JSONArray())
                }.toString())
                val failed = BackupArchiveEngine.recoverIncompleteRestoreDetailed(
                    filesDir = files, cleanupFailureHook = { it == "delete:" + partial.name },
                )
                check("F2: A failed deletion of new-only state keeps rollback recoverable",
                    failed.status == BackupArchiveEngine.TxRecoveryStatus.ROLLBACK_INCOMPLETE &&
                        partial.name in failed.failedItems && partial.exists() && tx.isFile && rb.isDirectory)
                val retried = BackupArchiveEngine.recoverIncompleteRestoreDetailed(files)
                check("F3: Retry clears new-only state before closing rollback",
                    retried.isRolledBack && !partial.exists() && !tx.exists())
                rb.mkdirs()
                val plan = JSONObject().apply {
                    put("phase", "PREPARE")
                    put("sessionId", "f_prepare")
                    put("rollbackDir", rb.absolutePath)
                    put("backedUpItems", org.json.JSONArray().put(partial.name))
                    put("quarantinedImportItems", org.json.JSONArray().put("import_triage_state.json"))
                }
                tx.writeText(plan.toString())
                val missing = BackupArchiveEngine.recoverIncompleteRestoreDetailed(files)
                check("F6: PREPARE retains evidence if both live and rollback copies are missing",
                    missing.status == BackupArchiveEngine.TxRecoveryStatus.ROLLBACK_INCOMPLETE &&
                        missing.missingRollbackItems.containsAll(listOf(partial.name, "import_triage_state.json")) &&
                        tx.exists() && rb.exists())
                partial.writeText("unmoved")
                File(files, "import_triage_state.json").writeText("unmoved")
                check("F7: PREPARE accepts unmoved original files",
                    BackupArchiveEngine.recoverIncompleteRestoreDetailed(files).isRolledBack &&
                        partial.readText() == "unmoved" && !tx.exists())
            }
            // === Case 4: Cold-start recovery of COMMITTED tx also cleans leftover old import artifacts ===
            run {
                val files = File(root, "f_legacy").apply { mkdirs() }
                val delta = File(files, localOnly.first()).apply { writeText("ambiguous") }
                val tx = File(files, BackupArchiveEngine.RESTORE_TX_FILE_NAME)
                tx.writeText("""{"sessionId":"f_old","phase":"COMMITTED","touchedItems":[],"backedUpItems":[]}""")
                val blocked = BackupArchiveEngine.recoverIncompleteRestoreDetailed(
                    filesDir = files, onInvalidateStateWal = { throw java.io.IOException("cleanup") },
                )
                check("F8: Committed cleanup failure blocks old pairing and live delta replay",
                    !blocked.completedCleanly && tx.exists() && !delta.exists() &&
                        files.listFiles()!!.any { it.name.startsWith(".restore_delta_") && it.readText() == "ambiguous" } &&
                        BackupArchiveEngine.blocksSyncAccess(files))
                val retry = BackupArchiveEngine.recoverIncompleteRestoreDetailed(files)
                check("F9: Sync resumes only after cleanup succeeds",
                    retry.completedCleanly && !BackupArchiveEngine.blocksSyncAccess(files))
            }
            val devCold = File(root, "c4_cold").apply { mkdirs() }
            seedLibrary(devCold, "libA", withVault = false, withImportArtifacts = true)
            val txFile = File(devCold, BackupArchiveEngine.RESTORE_TX_FILE_NAME)
            val rbDummy = File(root, "c4_rb").apply { mkdirs() }
            txFile.writeText("""{"sessionId":"s4","phase":"COMMITTED","rollbackDir":"${rbDummy.absolutePath.replace("\\", "\\\\")}","replaceVault":false,"touchedItems":[],"backedUpItems":[]}""", StandardCharsets.UTF_8)
            val coldRes = BackupArchiveEngine.recoverIncompleteRestoreDetailed(devCold)
            check("C4: Cold-start CLEANED_COMMITTED clears leftover import reports, triage, and media_imports/",
                coldRes.status == BackupArchiveEngine.TxRecoveryStatus.CLEANED_COMMITTED &&
                    !File(devCold, "import_report_history.json").exists() &&
                    !File(devCold, "import_triage_state.json").exists() &&
                    File(devCold, "media_imports").listFiles()?.isEmpty() != false,
                "report=${File(devCold, "import_report_history.json").exists()} journals=${File(devCold, "media_imports").listFiles()?.map { it.name }}")

            // === Case 5: Forged ZIP containing import_report_history.json is rejected ===
            val forgedZip = File(root, "c5_forged.withyou")
            ZipOutputStream(forgedZip.outputStream()).use { zos ->
                zos.putNextEntry(ZipEntry("library_state.json"))
                zos.write("""{"schemaVersion":3,"albums":[],"trashItems":[]}""".toByteArray(StandardCharsets.UTF_8))
                zos.closeEntry()
                zos.putNextEntry(ZipEntry("import_report_history.json"))
                zos.write("""{"version":1,"batches":[]}""".toByteArray(StandardCharsets.UTF_8))
                zos.closeEntry()
                zos.putNextEntry(ZipEntry("manifest.json"))
                zos.write("""{"schemaVersion":3,"exportedAtMs":1000}""".toByteArray(StandardCharsets.UTF_8))
                zos.closeEntry()
            }
            var forgedRejected = false
            try {
                BackupArchiveEngine.inspectArchive(forgedZip, availableSpaceBytes = 512L * 1024L * 1024L)
            } catch (e: BackupArchiveEngine.BackupException) {
                forgedRejected = (e.errorCode == "corrupt_archive")
            }
            check("C5: Forged archive carrying import_report_history.json rejected", forgedRejected)

            // === Case 6 (E-R1 Red/Green): Cleanup failure must NOT report CLEANED_COMMITTED or delete new Library B records on replay ===
            // 6a. Non-empty directory at import_triage_state.json.tmp simulates cleanup failure -> replay must protect Library B records
            run {
                val devR1a = File(root, "c6a_er1_dir_fail").apply { mkdirs() }
                seedLibrary(devR1a, "libB", withVault = false, withImportArtifacts = true)
                val rbDir = File(root, "c6a_rb").apply {
                    mkdirs()
                    File(this, "library_state.json").writeText("""{"old":"libA"}""", StandardCharsets.UTF_8)
                }
                // Replace import_triage_state.json.tmp with a non-empty directory so File.delete() fails (mirrors Codex fault injection)
                val blocker = File(devR1a, "import_triage_state.json.tmp")
                blocker.delete()
                blocker.mkdirs()
                File(blocker, "locked_child.dat").writeText("block", StandardCharsets.UTF_8)

                val txFileR1a = File(devR1a, BackupArchiveEngine.RESTORE_TX_FILE_NAME)
                txFileR1a.writeText(
                    """{"sessionId":"er1_s6a","phase":"COMMITTED","rollbackDir":"${rbDir.absolutePath.replace("\\", "\\\\")}","replaceVault":false,"touchedItems":[],"backedUpItems":[]}""",
                    StandardCharsets.UTF_8,
                )

                var walCalls = 0
                val res1 = BackupArchiveEngine.recoverIncompleteRestoreDetailed(
                    filesDir = devR1a,
                    onInvalidateStateWal = { walCalls++ },
                )
                check(
                    "C6a-1: Cleanup failure MUST return COMMITTED_CLEANUP_PENDING, completedCleanly=false, keep txFile, and still invalidate cache",
                    res1.status == BackupArchiveEngine.TxRecoveryStatus.COMMITTED_CLEANUP_PENDING &&
                        res1.isCommitted &&
                        res1.cleanupPending &&
                        !res1.completedCleanly &&
                        res1.errorCode == BackupArchiveEngine.CODE_COMMITTED_CLEANUP_PENDING &&
                        "import_triage_state.json.tmp" in res1.failedItems &&
                        res1.txFileRemaining &&
                        txFileR1a.isFile &&
                        walCalls == 1 &&
                        !File(devR1a, "import_report_history.json").exists() &&
                        !File(devR1a, "import_triage_state.json").exists() &&
                        File(devR1a, "media_imports").listFiles()?.isEmpty() != false,
                    "status=${res1.status} completedCleanly=${res1.completedCleanly} errorCode=${res1.errorCode} failed=${res1.failedItems} txExists=${txFileR1a.exists()} walCalls=$walCalls",
                )

                // Remove fault fixture and write brand-new Library B import report, triage, and native journal
                blocker.deleteRecursively()
                val newRepBytes = """{"version":1,"batches":[{"batchId":"b_new_libB","targetAlbumId":"alb_libB","createdAtMs":2000,"finished":true,"items":[],"chunks":[]}]}""".toByteArray(StandardCharsets.UTF_8)
                val newTriBytes = """{"version":1,"batches":[{"id":"t_new_libB","createdAtMs":2000,"photos":["photo_libB_1"],"completed":[]}]}""".toByteArray(StandardCharsets.UTF_8)
                val newJnlBytes = """{"operationId":"33333333-3333-4333-8333-333333333333","state":"ready","items":[]}""".toByteArray(StandardCharsets.UTF_8)
                val newRepFile = File(devR1a, "import_report_history.json").apply { writeBytes(newRepBytes) }
                val newTriFile = File(devR1a, "import_triage_state.json").apply { writeBytes(newTriBytes) }
                val newJnlDir = File(devR1a, "media_imports").apply { mkdirs() }
                val newJnlFile = File(newJnlDir, "33333333-3333-4333-8333-333333333333.json").apply { writeBytes(newJnlBytes) }

                val res2 = BackupArchiveEngine.recoverIncompleteRestoreDetailed(
                    filesDir = devR1a,
                    onInvalidateStateWal = { walCalls++ },
                )
                val res3 = BackupArchiveEngine.recoverIncompleteRestoreDetailed(filesDir = devR1a)
                check(
                    "C6a-2: Retry recovery cleans tx cleanly while preserving Library B new report, triage, and native journal (3rd boot NO_TX)",
                    res2.status == BackupArchiveEngine.TxRecoveryStatus.CLEANED_COMMITTED &&
                        res2.completedCleanly &&
                        !res2.txFileRemaining &&
                        !txFileR1a.exists() &&
                        res3.status == BackupArchiveEngine.TxRecoveryStatus.NO_TX &&
                        walCalls == 1 &&
                        newRepFile.isFile && newRepFile.readBytes().contentEquals(newRepBytes) &&
                        newTriFile.isFile && newTriFile.readBytes().contentEquals(newTriBytes) &&
                        newJnlFile.isFile && newJnlFile.readBytes().contentEquals(newJnlBytes),
                    "status=${res2.status} status3=${res3.status} txExists=${txFileR1a.exists()} walCalls=$walCalls rep=${newRepFile.exists()} tri=${newTriFile.exists()} jnl=${newJnlFile.exists()}",
                )
            }

            // 6b. Rollback directory delete failure (OS file handle lock) -> pending status, retry protects Library B records
            run {
                val devR1b = File(root, "c6b_er1_rb_fail").apply { mkdirs() }
                seedLibrary(devR1b, "libB", withVault = false, withImportArtifacts = true)
                val rbDir = File(root, "c6b_rb").apply { mkdirs() }
                val lockedRbFile = File(rbDir, "library_state.json").apply { writeText("""{"old":"libA"}""", StandardCharsets.UTF_8) }
                val txFileR1b = File(devR1b, BackupArchiveEngine.RESTORE_TX_FILE_NAME)
                txFileR1b.writeText(
                    """{"sessionId":"er1_s6b","phase":"COMMITTED","rollbackDir":"${rbDir.absolutePath.replace("\\", "\\\\")}","replaceVault":false,"touchedItems":[],"backedUpItems":[]}""",
                    StandardCharsets.UTF_8,
                )

                val lockRaf = java.io.RandomAccessFile(lockedRbFile, "rw")
                val res1 = try {
                    BackupArchiveEngine.recoverIncompleteRestoreDetailed(filesDir = devR1b)
                } finally {
                    lockRaf.close()
                }
                check(
                    "C6b-1: Rollback dir deletion failure returns COMMITTED_CLEANUP_PENDING with completedCleanly=false",
                    res1.status == BackupArchiveEngine.TxRecoveryStatus.COMMITTED_CLEANUP_PENDING &&
                        !res1.completedCleanly &&
                        "rollback_dir" in res1.failedItems &&
                        txFileR1b.isFile &&
                        rbDir.exists(),
                    "status=${res1.status} completedCleanly=${res1.completedCleanly} failed=${res1.failedItems} txExists=${txFileR1b.exists()} rbExists=${rbDir.exists()}",
                )

                val newRepFile = File(devR1b, "import_report_history.json").apply { writeText("""{"version":1,"batches":[{"batchId":"b_rb_new"}]}""", StandardCharsets.UTF_8) }
                val newTriFile = File(devR1b, "import_triage_state.json").apply { writeText("""{"version":1,"batches":[{"id":"t_rb_new"}]}""", StandardCharsets.UTF_8) }
                val newJnlFile = File(File(devR1b, "media_imports").apply { mkdirs() }, "44444444-4444-4444-8444-444444444444.json").apply {
                    writeText("""{"operationId":"44444444-4444-4444-8444-444444444444","state":"ready"}""", StandardCharsets.UTF_8)
                }

                val res2 = BackupArchiveEngine.recoverIncompleteRestoreDetailed(filesDir = devR1b)
                check(
                    "C6b-2: After rollback dir unlocks, retry cleans rollbackDir+tx and preserves Library B records",
                    res2.status == BackupArchiveEngine.TxRecoveryStatus.CLEANED_COMMITTED &&
                        res2.completedCleanly &&
                        !txFileR1b.exists() &&
                        !rbDir.exists() &&
                        newRepFile.isFile && newTriFile.isFile && newJnlFile.isFile,
                    "status=${res2.status} txExists=${txFileR1b.exists()} rbExists=${rbDir.exists()} rep=${newRepFile.exists()} tri=${newTriFile.exists()} jnl=${newJnlFile.exists()}",
                )
            }

            // 6c. Transaction log delete failure (OS handle lock on restore_tx.json) -> pending status + sidecar protects Library B records
            run {
                val devR1c = File(root, "c6c_er1_tx_fail").apply { mkdirs() }
                seedLibrary(devR1c, "libB", withVault = false, withImportArtifacts = true)
                val rbDir = File(root, "c6c_rb").apply { mkdirs() }
                val txFileR1c = File(devR1c, BackupArchiveEngine.RESTORE_TX_FILE_NAME)
                txFileR1c.writeText(
                    """{"sessionId":"er1_s6c","phase":"COMMITTED","rollbackDir":"${rbDir.absolutePath.replace("\\", "\\\\")}","replaceVault":false,"touchedItems":[],"backedUpItems":[]}""",
                    StandardCharsets.UTF_8,
                )

                val txLock = java.io.RandomAccessFile(txFileR1c, "rw")
                val res1 = try {
                    BackupArchiveEngine.recoverIncompleteRestoreDetailed(filesDir = devR1c)
                } finally {
                    txLock.close()
                }
                check(
                    "C6c-1: txFile.delete() failure returns COMMITTED_CLEANUP_PENDING with completedCleanly=false",
                    res1.status == BackupArchiveEngine.TxRecoveryStatus.COMMITTED_CLEANUP_PENDING &&
                        !res1.completedCleanly &&
                        BackupArchiveEngine.RESTORE_TX_FILE_NAME in res1.failedItems &&
                        txFileR1c.isFile,
                    "status=${res1.status} completedCleanly=${res1.completedCleanly} failed=${res1.failedItems} txExists=${txFileR1c.exists()}",
                )

                val newRepFile = File(devR1c, "import_report_history.json").apply { writeText("""{"version":1,"batches":[{"batchId":"b_tx_new"}]}""", StandardCharsets.UTF_8) }
                val newTriFile = File(devR1c, "import_triage_state.json").apply { writeText("""{"version":1,"batches":[{"id":"t_tx_new"}]}""", StandardCharsets.UTF_8) }
                val newJnlFile = File(File(devR1c, "media_imports").apply { mkdirs() }, "55555555-5555-4555-8555-555555555555.json").apply {
                    writeText("""{"operationId":"55555555-5555-4555-8555-555555555555","state":"ready"}""", StandardCharsets.UTF_8)
                }

                val res2 = BackupArchiveEngine.recoverIncompleteRestoreDetailed(filesDir = devR1c)
                check(
                    "C6c-2: After txFile unlocks, retry removes txFile+sidecar and preserves Library B new records",
                    res2.status == BackupArchiveEngine.TxRecoveryStatus.CLEANED_COMMITTED &&
                        res2.completedCleanly &&
                        !txFileR1c.exists() &&
                        !File(devR1c, BackupArchiveEngine.RESTORE_TX_PROGRESS_FILE_NAME).exists() &&
                        newRepFile.isFile && newTriFile.isFile && newJnlFile.isFile,
                    "status=${res2.status} txExists=${txFileR1c.exists()} rep=${newRepFile.exists()} tri=${newTriFile.exists()} jnl=${newJnlFile.exists()}",
                )
            }

            // 6d. Normal commitRestoreArchive path: post-commit cleanup / txFile delete failure MUST NOT roll back Library B,
            // MUST return COMMITTED_CLEANUP_PENDING, MUST isolate old Library A artifacts immediately, and MUST protect new Library B records on retry.
            run {
                val devR1d = File(root, "c6d_commit_cleanup_fail").apply { mkdirs() }
                seedLibrary(devR1d, "libA", withVault = true, withImportArtifacts = true)
                val rbDirD = File(root, "c6d_rb")
                localOnly.forEach { File(devR1d, it).writeText("library-A") }
                var walCalls = 0
                val commitRes = BackupArchiveEngine.commitRestoreArchive(
                    archiveFile = archiveB,
                    filesDir = devR1d,
                    sandboxDir = File(root, "c6d_sb"),
                    rollbackDir = rbDirD,
                    availableSpaceBytes = 512L * 1024L * 1024L,
                    imageValidator = { it.isFile && it.length() > 4 },
                    replaceLocalVault = false,
                    sessionId = "er1_s6d",
                    onInvalidateStateWal = { walCalls++ },
                    cleanupFailureHook = { label -> label == "delete:.tx_import_artifacts" || label == "delete:rollback_dir" },
                )
                val txFileD = File(devR1d, BackupArchiveEngine.RESTORE_TX_FILE_NAME)
                check("F4: Commit isolates old local state before any host cleanup",
                    localOnly.all { !File(devR1d, it).exists() && File(rbDirD, it).readText() == "library-A" })
                localOnly.forEach { File(devR1d, it).writeText("library-B") }
                check(
                    "C6d-1: Normal commit with quarantine/rollback cleanup failure returns COMMITTED_CLEANUP_PENDING without rolling back Library B",
                    commitRes.status == BackupArchiveEngine.TxRecoveryStatus.COMMITTED_CLEANUP_PENDING &&
                        !commitRes.completedCleanly &&
                        commitRes.isCommitted &&
                        walCalls == 1 &&
                        txFileD.isFile &&
                        sha256(File(devR1d, "user_photos/libB_still.photo")) == hashesB["still"] &&
                        !File(devR1d, "user_photos/libA_still.photo").exists() &&
                        !File(devR1d, "import_report_history.json").exists() &&
                        !File(devR1d, "import_triage_state.json").exists() &&
                        !File(devR1d, "media_imports").exists(),
                    "status=${commitRes.status} failed=${commitRes.failedItems} walCalls=$walCalls txExists=${txFileD.exists()} oldRep=${File(devR1d, "import_report_history.json").exists()}",
                )

                // Write new Library B report, triage, and journal while cleanup is still pending
                val bRep = File(devR1d, "import_report_history.json").apply { writeText("""{"version":1,"batches":[{"batchId":"b_commit_pending"}]}""", StandardCharsets.UTF_8) }
                val bTri = File(devR1d, "import_triage_state.json").apply { writeText("""{"version":1,"batches":[{"id":"t_commit_pending"}]}""", StandardCharsets.UTF_8) }
                val bJnl = File(File(devR1d, "media_imports").apply { mkdirs() }, "66666666-6666-4666-8666-666666666666.json").apply {
                    writeText("""{"operationId":"66666666-6666-4666-8666-666666666666","state":"ready"}""", StandardCharsets.UTF_8)
                }

                // Write-gate check: starting another restore while previous cleanup still fails MUST be rejected without clobbering txFile
                var gateBlockedCode: String? = null
                try {
                    BackupArchiveEngine.commitRestoreArchive(
                        archiveFile = archiveB,
                        filesDir = devR1d,
                        sandboxDir = File(root, "c6d_sb2"),
                        rollbackDir = File(root, "c6d_rb2"),
                        availableSpaceBytes = 512L * 1024L * 1024L,
                        imageValidator = { it.isFile && it.length() > 4 },
                        sessionId = "er1_s6d_second",
                        cleanupFailureHook = { label -> label == "delete:.tx_import_artifacts" || label == "delete:rollback_dir" },
                    )
                } catch (e: BackupArchiveEngine.BackupException) {
                    gateBlockedCode = e.errorCode
                }
                check(
                    "C6d-2: Write gate blocks new restore while previous COMMITTED cleanup still fails (never clobbers txFile)",
                    gateBlockedCode == BackupArchiveEngine.CODE_COMMITTED_CLEANUP_PENDING &&
                        txFileD.isFile &&
                        JSONObject(txFileD.readText(StandardCharsets.UTF_8)).optString("sessionId") == "er1_s6d",
                    "gateBlockedCode=$gateBlockedCode txExists=${txFileD.exists()}",
                )

                // Retry #1: rollback cleanup passes, inject txFile.delete() failure
                val retry1 = BackupArchiveEngine.recoverIncompleteRestoreDetailed(
                    filesDir = devR1d,
                    onInvalidateStateWal = { walCalls++ },
                    cleanupFailureHook = { label -> label == "delete:restore_tx.json" },
                )
                check(
                    "C6d-3: Retry with txFile delete failure stays COMMITTED_CLEANUP_PENDING and protects Library B records",
                    retry1.status == BackupArchiveEngine.TxRecoveryStatus.COMMITTED_CLEANUP_PENDING &&
                        !retry1.completedCleanly &&
                        BackupArchiveEngine.RESTORE_TX_FILE_NAME in retry1.failedItems &&
                        txFileD.isFile &&
                        !rbDirD.exists() &&
                        walCalls == 1 &&
                        bRep.isFile && bTri.isFile && bJnl.isFile,
                    "status=${retry1.status} failed=${retry1.failedItems} rbExists=${rbDirD.exists()} walCalls=$walCalls",
                )

                // Retry #2: all failures cleared -> CLEANED_COMMITTED and Library B records intact
                val retry2 = BackupArchiveEngine.recoverIncompleteRestoreDetailed(
                    filesDir = devR1d,
                    onInvalidateStateWal = { walCalls++ },
                )
                check(
                    "C6d-4: Final retry converges to CLEANED_COMMITTED while preserving all Library B records",
                    retry2.status == BackupArchiveEngine.TxRecoveryStatus.CLEANED_COMMITTED &&
                        retry2.completedCleanly &&
                        !txFileD.exists() &&
                        walCalls == 1 &&
                        bRep.isFile && bTri.isFile && bJnl.isFile,
                    "status=${retry2.status} txExists=${txFileD.exists()} walCalls=$walCalls rep=${bRep.exists()} tri=${bTri.exists()} jnl=${bJnl.exists()}",
                )
                check("F5: New interactions and pairing survive both cleanup retries",
                    localOnly.all { File(devR1d, it).readText() == "library-B" })
            }

            // 6e. Directory enumeration failure (listFiles == null) MUST NOT skip cache invalidation, MUST NOT blindly rescan/wipe new Library B records on subsequent retries, and MUST NOT falsely report CLEANED_COMMITTED
            run {
                val devR1e = File(root, "c6e_enum_fail").apply { mkdirs() }
                seedLibrary(devR1e, "libB", withVault = false, withImportArtifacts = true)
                val rbDirE = File(root, "c6e_rb").apply { mkdirs() }
                val txFileE = File(devR1e, BackupArchiveEngine.RESTORE_TX_FILE_NAME)
                txFileE.writeText(
                    """{"sessionId":"er1_s6e","phase":"COMMITTED","rollbackDir":"${rbDirE.absolutePath.replace("\\", "\\\\")}","replaceVault":false,"touchedItems":[],"backedUpItems":[]}""",
                    StandardCharsets.UTF_8,
                )
                var walCalls = 0
                val resEnumFail = BackupArchiveEngine.recoverIncompleteRestoreDetailed(
                    filesDir = devR1e,
                    onInvalidateStateWal = { walCalls++ },
                    cleanupFailureHook = { label -> label == "list:filesDir" || label == "list:media_imports" },
                )
                check(
                    "C6e-1: Directory listing failure keeps COMMITTED_CLEANUP_PENDING and NEVER skips cache invalidation",
                    resEnumFail.status == BackupArchiveEngine.TxRecoveryStatus.COMMITTED_CLEANUP_PENDING &&
                        !resEnumFail.completedCleanly &&
                        "list:filesDir" in resEnumFail.failedItems &&
                        "list:media_imports" in resEnumFail.failedItems &&
                        walCalls == 1 &&
                        txFileE.isFile,
                    "status=${resEnumFail.status} failed=${resEnumFail.failedItems} walCalls=$walCalls txExists=${txFileE.exists()}",
                )

                // Between boot #1 and boot #2, write valid new Library B report, triage, and media_imports journals (structured + minimal synthetic)
                val libBPhotoPath = File(devR1e, "user_photos/libB_still.photo").absolutePath.replace("\\", "\\\\")
                val newRepE = """{"version":1,"batches":[{"batchId":"b_libB_enum","targetAlbumId":"alb_libB","createdAtMs":5000,"finished":true,"items":[{"state":"imported","photoId":"photo_libB_1"}],"chunks":[{"operationId":"22222222-2222-4222-8222-222222222222","chunkIndex":0,"attemptId":1,"indices":[0],"committed":true,"ackPending":false}]}]}"""
                val newTriE = """{"version":1,"batches":[{"id":"t_libB_enum","createdAtMs":5000,"photos":["photo_libB_1"],"completed":[]}]}"""
                val newJnlStructuredE = """{"operationId":"22222222-2222-4222-8222-222222222222","batchId":"b_libB_enum","state":"ready","status":"success","items":[{"index":0,"record":{"photoId":"photo_libB_1","assetPath":"$libBPhotoPath"}}]}"""
                val newJnlMinimalE = """{"operationId":"22222222-2222-4222-8222-222222222223","state":"ready","items":[]}"""
                val repFileE = File(devR1e, "import_report_history.json").apply { writeText(newRepE, StandardCharsets.UTF_8) }
                val triFileE = File(devR1e, "import_triage_state.json").apply { writeText(newTriE, StandardCharsets.UTF_8) }
                val miDirE = File(devR1e, "media_imports").apply { mkdirs() }
                val jnlStructuredFileE = File(miDirE, "22222222-2222-4222-8222-222222222222.json").apply { writeText(newJnlStructuredE, StandardCharsets.UTF_8) }
                val jnlMinimalFileE = File(miDirE, "22222222-2222-4222-8222-222222222223.json").apply { writeText(newJnlMinimalE, StandardCharsets.UTF_8) }

                // Boot #2 & Boot #3 after enumeration recovers: MUST NOT blindly wipe directory or falsely claim CLEANED_COMMITTED
                val boot2E = BackupArchiveEngine.recoverIncompleteRestoreDetailed(
                    filesDir = devR1e,
                    onInvalidateStateWal = { walCalls++ },
                )
                val boot3E = BackupArchiveEngine.recoverIncompleteRestoreDetailed(
                    filesDir = devR1e,
                    onInvalidateStateWal = { walCalls++ },
                )
                val repParsedOk = repFileE.isFile &&
                    repFileE.readText(StandardCharsets.UTF_8) == newRepE &&
                    JSONObject(repFileE.readText(StandardCharsets.UTF_8)).optJSONArray("batches")?.optJSONObject(0)?.optString("targetAlbumId") == "alb_libB"
                val triParsedOk = triFileE.isFile &&
                    triFileE.readText(StandardCharsets.UTF_8) == newTriE &&
                    JSONObject(triFileE.readText(StandardCharsets.UTF_8)).optJSONArray("batches")?.optJSONObject(0)?.optString("id") == "t_libB_enum"
                val jnl1Ok = jnlStructuredFileE.isFile &&
                    jnlStructuredFileE.readText(StandardCharsets.UTF_8) == newJnlStructuredE &&
                    JSONObject(jnlStructuredFileE.readText(StandardCharsets.UTF_8)).optString("operationId") == "22222222-2222-4222-8222-222222222222"
                val jnl2Ok = jnlMinimalFileE.isFile &&
                    jnlMinimalFileE.readText(StandardCharsets.UTF_8) == newJnlMinimalE
                check(
                    "C6e-2: Retries after initial enumeration failure MUST preserve Library B report, triage, and journals across 2 consecutive boots without falsely reporting CLEANED_COMMITTED",
                    boot2E.status == BackupArchiveEngine.TxRecoveryStatus.COMMITTED_CLEANUP_PENDING &&
                        !boot2E.completedCleanly &&
                        boot2E.verificationRequired &&
                        boot2E.writeGateRequired &&
                        boot2E.errorCode == BackupArchiveEngine.CODE_COMMITTED_CLEANUP_VERIFICATION_REQUIRED &&
                        BackupArchiveEngine.requiresImportWriteGate(devR1e) &&
                        boot3E.status == BackupArchiveEngine.TxRecoveryStatus.COMMITTED_CLEANUP_PENDING &&
                        !boot3E.completedCleanly &&
                        boot3E.verificationRequired &&
                        txFileE.isFile &&
                        walCalls == 1 &&
                        repParsedOk && triParsedOk && jnl1Ok && jnl2Ok,
                    "boot2=${boot2E.status}/${boot2E.errorCode}/ver=${boot2E.verificationRequired} boot3=${boot3E.status} gate=${BackupArchiveEngine.requiresImportWriteGate(devR1e)} txExists=${txFileE.exists()} walCalls=$walCalls rep=$repParsedOk tri=$triParsedOk jnl1=$jnl1Ok jnl2=$jnl2Ok",
                )

                // Explicit resolution KEEP_ALL_UNVERIFIED settles tx cleanly while keeping every Library B file untouched
                val resolvedE = BackupArchiveEngine.resolveUnverifiedCommittedCleanup(
                    filesDir = devR1e,
                    resolution = BackupArchiveEngine.UnverifiedLegacyCleanupResolution.KEEP_ALL_UNVERIFIED,
                    onInvalidateStateWal = { walCalls++ },
                )
                check(
                    "C6e-3: Explicit KEEP_ALL_UNVERIFIED resolution converges to CLEANED_COMMITTED, lifts write gate, and keeps all Library B records intact",
                    resolvedE.status == BackupArchiveEngine.TxRecoveryStatus.CLEANED_COMMITTED &&
                        resolvedE.completedCleanly &&
                        !txFileE.exists() &&
                        !BackupArchiveEngine.requiresImportWriteGate(devR1e) &&
                        walCalls == 1 &&
                        repFileE.readText(StandardCharsets.UTF_8) == newRepE &&
                        triFileE.readText(StandardCharsets.UTF_8) == newTriE &&
                        jnlStructuredFileE.readText(StandardCharsets.UTF_8) == newJnlStructuredE &&
                        jnlMinimalFileE.readText(StandardCharsets.UTF_8) == newJnlMinimalE,
                    "resolved=${resolvedE.status} txExists=${txFileE.exists()} gate=${BackupArchiveEngine.requiresImportWriteGate(devR1e)} walCalls=$walCalls",
                )
            }

            // 6h. Missing digest (in persisted pendingImportCleanup OR during initial capture) MUST fail-closed
            run {
                val devR1h = File(root, "c6h_missing_digest").apply { mkdirs() }
                seedLibrary(devR1h, "libB", withVault = false, withImportArtifacts = false)
                val newRepH = """{"version":1,"batches":[{"batchId":"b_missing_sha_guard","targetAlbumId":"alb_libB","createdAtMs":6000,"finished":true,"items":[{"state":"imported","photoId":"photo_libB_1"}],"chunks":[]}]}"""
                val repFileH = File(devR1h, "import_report_history.json").apply { writeText(newRepH, StandardCharsets.UTF_8) }
                val rbDirH = File(root, "c6h_rb").apply { mkdirs() }
                val txFileH = File(devR1h, BackupArchiveEngine.RESTORE_TX_FILE_NAME)
                txFileH.writeText(
                    """{"sessionId":"er1_s6h","phase":"COMMITTED","rollbackDir":"${rbDirH.absolutePath.replace("\\", "\\\\")}","replaceVault":false,"touchedItems":[],"backedUpItems":[],"importCleanupCaptured":true,"pendingImportCleanup":[{"path":"import_report_history.json","kind":"file"}],"walInvalidated":true,"vaultNotified":true}""",
                    StandardCharsets.UTF_8,
                )
                val resH1 = BackupArchiveEngine.recoverIncompleteRestoreDetailed(filesDir = devR1h)
                val resH2 = BackupArchiveEngine.recoverIncompleteRestoreDetailed(filesDir = devR1h)
                check(
                    "C6h-1: Pending file with missing SHA-256 digest MUST fail-closed (preserve file, verificationRequired=true, never CLEANED_COMMITTED)",
                    resH1.status == BackupArchiveEngine.TxRecoveryStatus.COMMITTED_CLEANUP_PENDING &&
                        !resH1.completedCleanly &&
                        resH1.verificationRequired &&
                        "import_report_history.json" in resH1.unverifiedItems &&
                        resH2.status == BackupArchiveEngine.TxRecoveryStatus.COMMITTED_CLEANUP_PENDING &&
                        !resH2.completedCleanly &&
                        txFileH.isFile &&
                        repFileH.isFile &&
                        repFileH.readText(StandardCharsets.UTF_8) == newRepH,
                    "resH1=${resH1.status}/ver=${resH1.verificationRequired} unverified=${resH1.unverifiedItems} resH2=${resH2.status} repExists=${repFileH.exists()}",
                )

                // 6h-2: Initial capture delete fails AND digest read fails simultaneously -> replaced with Library B report -> retry MUST preserve new report
                val devR1h2 = File(root, "c6h2_capture_hash_fail").apply { mkdirs() }
                seedLibrary(devR1h2, "libA", withVault = false, withImportArtifacts = true)
                val rbDirH2 = File(root, "c6h2_rb").apply { mkdirs() }
                val txFileH2 = File(devR1h2, BackupArchiveEngine.RESTORE_TX_FILE_NAME)
                txFileH2.writeText(
                    """{"sessionId":"er1_s6h2","phase":"COMMITTED","rollbackDir":"${rbDirH2.absolutePath.replace("\\", "\\\\")}","replaceVault":false,"touchedItems":[],"backedUpItems":[]}""",
                    StandardCharsets.UTF_8,
                )
                val capFail = BackupArchiveEngine.recoverIncompleteRestoreDetailed(
                    filesDir = devR1h2,
                    cleanupFailureHook = { label ->
                        label == "delete:import_report_history.json" || label == "hash:import_report_history.json"
                    },
                )
                val replacedRepH2 = """{"version":1,"batches":[{"batchId":"b_libB_replaced_after_hash_fail","targetAlbumId":"alb_libB","createdAtMs":6500,"finished":true,"items":[{"state":"imported","photoId":"photo_libB_1"}],"chunks":[]}]}"""
                File(devR1h2, "import_report_history.json").writeText(replacedRepH2, StandardCharsets.UTF_8)
                val retryH2 = BackupArchiveEngine.recoverIncompleteRestoreDetailed(filesDir = devR1h2)
                check(
                    "C6h-2: Capture-time delete+hash failure routes file to unverified (never deletes after same-name replacement)",
                    capFail.status == BackupArchiveEngine.TxRecoveryStatus.COMMITTED_CLEANUP_PENDING &&
                        capFail.verificationRequired &&
                        "hash:import_report_history.json" in capFail.failedItems &&
                        retryH2.status == BackupArchiveEngine.TxRecoveryStatus.COMMITTED_CLEANUP_PENDING &&
                        !retryH2.completedCleanly &&
                        retryH2.verificationRequired &&
                        File(devR1h2, "import_report_history.json").readText(StandardCharsets.UTF_8) == replacedRepH2,
                    "capFail=${capFail.status}/${capFail.failedItems} retry=${retryH2.status} exists=${File(devR1h2, "import_report_history.json").exists()}",
                )
            }

            // 6i. Partial enumeration failure (only list:media_imports fails, list:filesDir succeeds) + new journal added in media_imports/ + DELETE_ONLY_VERIFIED_DIGESTS resolution
            run {
                val devR1i = File(root, "c6i_partial_enum_media_imports").apply { mkdirs() }
                seedLibrary(devR1i, "libB", withVault = false, withImportArtifacts = true)
                val oldJnlFileI = File(devR1i, "media_imports/11111111-1111-4111-8111-111111111111.json")
                val oldJnlShaI = sha256(oldJnlFileI)
                val rbDirI = File(root, "c6i_rb").apply { mkdirs() }
                val txFileI = File(devR1i, BackupArchiveEngine.RESTORE_TX_FILE_NAME)
                txFileI.writeText(
                    """{"sessionId":"er1_s6i","phase":"COMMITTED","rollbackDir":"${rbDirI.absolutePath.replace("\\", "\\\\")}","replaceVault":false,"touchedItems":[],"backedUpItems":[]}""",
                    StandardCharsets.UTF_8,
                )
                val resI1 = BackupArchiveEngine.recoverIncompleteRestoreDetailed(
                    filesDir = devR1i,
                    cleanupFailureHook = { label -> label == "list:media_imports" },
                )
                // Add brand-new Library B report, triage, and new journal inside media_imports/
                val newRepI = """{"version":1,"batches":[{"batchId":"b_partial_enum","targetAlbumId":"alb_libB","createdAtMs":7000,"finished":true,"items":[{"state":"imported","photoId":"photo_libB_1"}],"chunks":[{"operationId":"77777777-7777-4777-8777-777777777777","chunkIndex":0,"attemptId":1,"indices":[0],"committed":true,"ackPending":false}]}]}"""
                val newTriI = """{"version":1,"batches":[{"id":"t_partial_enum","createdAtMs":7000,"photos":["photo_libB_1"],"completed":[]}]}"""
                val newJnlI = """{"operationId":"77777777-7777-4777-8777-777777777777","batchId":"b_partial_enum","state":"ready","status":"success","items":[{"index":0,"record":{"photoId":"photo_libB_1"}}]}"""
                val repFileI = File(devR1i, "import_report_history.json").apply { writeText(newRepI, StandardCharsets.UTF_8) }
                val triFileI = File(devR1i, "import_triage_state.json").apply { writeText(newTriI, StandardCharsets.UTF_8) }
                val jnlFileI = File(File(devR1i, "media_imports").apply { mkdirs() }, "77777777-7777-4777-8777-777777777777.json").apply { writeText(newJnlI, StandardCharsets.UTF_8) }

                val resI2 = BackupArchiveEngine.recoverIncompleteRestoreDetailed(filesDir = devR1i)
                val resI3 = BackupArchiveEngine.recoverIncompleteRestoreDetailed(filesDir = devR1i)
                check(
                    "C6i-1: Partial list:media_imports failure protects newly added media_imports journal and top-level Library B report/triage across retries",
                    resI1.status == BackupArchiveEngine.TxRecoveryStatus.COMMITTED_CLEANUP_PENDING &&
                        resI2.status == BackupArchiveEngine.TxRecoveryStatus.COMMITTED_CLEANUP_PENDING &&
                        resI2.verificationRequired &&
                        !resI2.completedCleanly &&
                        resI3.status == BackupArchiveEngine.TxRecoveryStatus.COMMITTED_CLEANUP_PENDING &&
                        !resI3.completedCleanly &&
                        txFileI.isFile &&
                        repFileI.isFile && repFileI.readText(StandardCharsets.UTF_8) == newRepI &&
                        triFileI.isFile && triFileI.readText(StandardCharsets.UTF_8) == newTriI &&
                        jnlFileI.isFile && jnlFileI.readText(StandardCharsets.UTF_8) == newJnlI,
                    "resI1=${resI1.status} resI2=${resI2.status}/ver=${resI2.verificationRequired} resI3=${resI3.status} rep=${repFileI.exists()} tri=${triFileI.exists()} jnl=${jnlFileI.exists()}",
                )

                // Explicit verified-digest resolution deletes ONLY the digest-matched old journal and keeps the new Library B journal & report/triage
                val resResolvedI = BackupArchiveEngine.resolveUnverifiedCommittedCleanup(
                    filesDir = devR1i,
                    resolution = BackupArchiveEngine.UnverifiedLegacyCleanupResolution.DELETE_ONLY_VERIFIED_DIGESTS,
                    verifiedStaleFileDigests = mapOf(
                        "media_imports/11111111-1111-4111-8111-111111111111.json" to oldJnlShaI,
                        // Wrong digest for the new journal must NEVER delete it!
                        "media_imports/77777777-7777-4777-8777-777777777777.json" to "0".repeat(64),
                    ),
                )
                check(
                    "C6i-2: Explicit DELETE_ONLY_VERIFIED_DIGESTS removes only exact-digest old journal and preserves new Library B journal, report, and triage",
                    resResolvedI.status == BackupArchiveEngine.TxRecoveryStatus.CLEANED_COMMITTED &&
                        resResolvedI.completedCleanly &&
                        !txFileI.exists() &&
                        !oldJnlFileI.exists() &&
                        jnlFileI.isFile && jnlFileI.readText(StandardCharsets.UTF_8) == newJnlI &&
                        repFileI.isFile && repFileI.readText(StandardCharsets.UTF_8) == newRepI &&
                        triFileI.isFile && triFileI.readText(StandardCharsets.UTF_8) == newTriI,
                    "status=${resResolvedI.status} oldExists=${oldJnlFileI.exists()} newJnl=${jnlFileI.exists()} rep=${repFileI.exists()}",
                )
            }

            // 6j. Retry-time digest read failure (hash:* hook) MUST NOT delete file; once hash read recovers after same-name replacement, new file is preserved
            run {
                val devR1j = File(root, "c6j_retry_hash_fail").apply { mkdirs() }
                seedLibrary(devR1j, "libA", withVault = false, withImportArtifacts = true)
                val oldTriageBytes = File(devR1j, "import_triage_state.json").readBytes()
                val rbDirJ = File(root, "c6j_rb").apply { mkdirs() }
                val txFileJ = File(devR1j, BackupArchiveEngine.RESTORE_TX_FILE_NAME)
                txFileJ.writeText(
                    """{"sessionId":"er1_s6j","phase":"COMMITTED","rollbackDir":"${rbDirJ.absolutePath.replace("\\", "\\\\")}","replaceVault":false,"touchedItems":[],"backedUpItems":[]}""",
                    StandardCharsets.UTF_8,
                )
                // Boot 1: delete fails on import_triage_state.json, digest captured cleanly
                val rJ1 = BackupArchiveEngine.recoverIncompleteRestoreDetailed(
                    filesDir = devR1j,
                    cleanupFailureHook = { label -> label == "delete:import_triage_state.json" },
                )
                // Boot 2: digest read fails -> MUST NOT delete even though delete hook is removed!
                val rJ2 = BackupArchiveEngine.recoverIncompleteRestoreDetailed(
                    filesDir = devR1j,
                    cleanupFailureHook = { label -> label == "hash:import_triage_state.json" },
                )
                val intactAfterHashFail = File(devR1j, "import_triage_state.json").isFile &&
                    File(devR1j, "import_triage_state.json").readBytes().contentEquals(oldTriageBytes)
                // Replace with new Library B triage record, then Boot 3 without hooks -> preserves new Library B triage and settles cleanly
                val newTriJ = """{"version":1,"batches":[{"id":"t_libB_replaced_j","createdAtMs":8000,"photos":["photo_libB_1","photo_libB_2"],"completed":["photo_libB_1"]}]}"""
                File(devR1j, "import_triage_state.json").writeText(newTriJ, StandardCharsets.UTF_8)
                val rJ3 = BackupArchiveEngine.recoverIncompleteRestoreDetailed(filesDir = devR1j)
                check(
                    "C6j: Retry-time SHA-256 read failure blocks deletion (fail-closed); subsequent same-name replacement is preserved and converges",
                    rJ1.status == BackupArchiveEngine.TxRecoveryStatus.COMMITTED_CLEANUP_PENDING &&
                        rJ2.status == BackupArchiveEngine.TxRecoveryStatus.COMMITTED_CLEANUP_PENDING &&
                        !rJ2.completedCleanly &&
                        "hash:import_triage_state.json" in rJ2.failedItems &&
                        intactAfterHashFail &&
                        rJ3.status == BackupArchiveEngine.TxRecoveryStatus.CLEANED_COMMITTED &&
                        rJ3.completedCleanly &&
                        !txFileJ.exists() &&
                        File(devR1j, "import_triage_state.json").readText(StandardCharsets.UTF_8) == newTriJ,
                    "rJ1=${rJ1.status} rJ2=${rJ2.status}/${rJ2.failedItems} intact=$intactAfterHashFail rJ3=${rJ3.status}",
                )
            }

            // 6k. Captured media_imports failure + brand-new journal added in media_imports/ -> retry deletes ONLY old digest-matched journal and preserves new journal
            run {
                val devR1k = File(root, "c6k_new_journal_in_dir").apply { mkdirs() }
                seedLibrary(devR1k, "libA", withVault = false, withImportArtifacts = true)
                val oldJnlK = File(devR1k, "media_imports/11111111-1111-4111-8111-111111111111.json")
                val rbDirK = File(root, "c6k_rb").apply { mkdirs() }
                val txFileK = File(devR1k, BackupArchiveEngine.RESTORE_TX_FILE_NAME)
                txFileK.writeText(
                    """{"sessionId":"er1_s6k","phase":"COMMITTED","rollbackDir":"${rbDirK.absolutePath.replace("\\", "\\\\")}","replaceVault":false,"touchedItems":[],"backedUpItems":[]}""",
                    StandardCharsets.UTF_8,
                )
                val rK1 = BackupArchiveEngine.recoverIncompleteRestoreDetailed(
                    filesDir = devR1k,
                    cleanupFailureHook = { label -> label == "delete:media_imports/11111111-1111-4111-8111-111111111111.json" },
                )
                val newJnlKContent = """{"operationId":"88888888-8888-4888-8888-888888888888","batchId":"b_new_k","state":"ready","status":"success","items":[{"index":0,"record":{"photoId":"photo_libB_1","assetPath":"/data/user_photos/libB_still.photo"}}]}"""
                val newJnlK = File(devR1k, "media_imports/88888888-8888-4888-8888-888888888888.json").apply { writeText(newJnlKContent, StandardCharsets.UTF_8) }
                val rK2 = BackupArchiveEngine.recoverIncompleteRestoreDetailed(filesDir = devR1k)
                check(
                    "C6k: Captured journal delete failure + new journal added in media_imports/ deletes only old journal and preserves new journal content & refs",
                    rK1.status == BackupArchiveEngine.TxRecoveryStatus.COMMITTED_CLEANUP_PENDING &&
                        rK2.status == BackupArchiveEngine.TxRecoveryStatus.CLEANED_COMMITTED &&
                        rK2.completedCleanly &&
                        !txFileK.exists() &&
                        !oldJnlK.exists() &&
                        newJnlK.isFile &&
                        newJnlK.readText(StandardCharsets.UTF_8) == newJnlKContent &&
                        JSONObject(newJnlK.readText(StandardCharsets.UTF_8)).optString("operationId") == "88888888-8888-4888-8888-888888888888",
                    "rK1=${rK1.status} rK2=${rK2.status} oldExists=${oldJnlK.exists()} newExists=${newJnlK.exists()}",
                )
            }

            // 6l. State record write failure: (1) txFile write fails while sidecar succeeds; (2) BOTH txFile & sidecar writes fail (same-process fallback AND simulated cross-process restart with pre-gate Library B records)
            run {
                // 6l-1: txFile write fails, sidecar write succeeds -> Library B records protected
                val devR1l1 = File(root, "c6l1_tx_write_fail").apply { mkdirs() }
                seedLibrary(devR1l1, "libB", withVault = false, withImportArtifacts = true)
                val rbDirL1 = File(root, "c6l1_rb").apply { mkdirs() }
                val txFileL1 = File(devR1l1, BackupArchiveEngine.RESTORE_TX_FILE_NAME)
                txFileL1.writeText(
                    """{"sessionId":"er1_s6l1","phase":"COMMITTED","rollbackDir":"${rbDirL1.absolutePath.replace("\\", "\\\\")}","replaceVault":false,"touchedItems":[],"backedUpItems":[]}""",
                    StandardCharsets.UTF_8,
                )
                val rL1a = BackupArchiveEngine.recoverIncompleteRestoreDetailed(
                    filesDir = devR1l1,
                    cleanupFailureHook = { label -> label == "delete:rollback_dir" || label == "write:restore_tx.json" },
                )
                val newRepL1 = """{"version":1,"batches":[{"batchId":"b_l1","targetAlbumId":"alb_libB","createdAtMs":9000,"finished":true,"items":[{"state":"imported","photoId":"photo_libB_1"}],"chunks":[]}]}"""
                File(devR1l1, "import_report_history.json").writeText(newRepL1, StandardCharsets.UTF_8)
                val rL1b = BackupArchiveEngine.recoverIncompleteRestoreDetailed(filesDir = devR1l1)
                check(
                    "C6l-1: txFile write failure falls back to sidecar progress and protects Library B records on retry",
                    rL1a.status == BackupArchiveEngine.TxRecoveryStatus.COMMITTED_CLEANUP_PENDING &&
                        !rL1a.statePersistenceFailed &&
                        rL1b.status == BackupArchiveEngine.TxRecoveryStatus.CLEANED_COMMITTED &&
                        !txFileL1.exists() &&
                        File(devR1l1, "import_report_history.json").readText(StandardCharsets.UTF_8) == newRepL1,
                    "rL1a=${rL1a.status}/persistFail=${rL1a.statePersistenceFailed} rL1b=${rL1b.status}",
                )

                // 6l-2: BOTH txFile & sidecar writes fail (same process) -> explicit statePersistenceFailed + writeGateRequired + in-memory guard protects minimal new journal
                val devR1l2 = File(root, "c6l2_dual_write_fail_same_proc").apply { mkdirs() }
                seedLibrary(devR1l2, "libB", withVault = false, withImportArtifacts = true)
                val rbDirL2 = File(root, "c6l2_rb").apply { mkdirs() }
                val txFileL2 = File(devR1l2, BackupArchiveEngine.RESTORE_TX_FILE_NAME)
                txFileL2.writeText(
                    """{"sessionId":"er1_s6l2","phase":"COMMITTED","rollbackDir":"${rbDirL2.absolutePath.replace("\\", "\\\\")}","replaceVault":false,"touchedItems":[],"backedUpItems":[]}""",
                    StandardCharsets.UTF_8,
                )
                val rL2a = BackupArchiveEngine.recoverIncompleteRestoreDetailed(
                    filesDir = devR1l2,
                    cleanupFailureHook = { label ->
                        label == "delete:restore_tx.json" ||
                            label == "write:restore_tx.json" ||
                            label == "write:.restore_tx_cleanup_state.json"
                    },
                )
                val newRepL2 = """{"version":1,"batches":[{"batchId":"b_l2","targetAlbumId":"alb_libB","createdAtMs":9100,"finished":true,"items":[],"chunks":[]}]}"""
                val newJnlL2 = """{"operationId":"91919191-9191-4919-8919-919191919191","state":"ready","items":[]}"""
                File(devR1l2, "import_report_history.json").writeText(newRepL2, StandardCharsets.UTF_8)
                File(File(devR1l2, "media_imports").apply { mkdirs() }, "91919191-9191-4919-8919-919191919191.json").writeText(newJnlL2, StandardCharsets.UTF_8)
                val rL2b = BackupArchiveEngine.recoverIncompleteRestoreDetailed(filesDir = devR1l2)
                check(
                    "C6l-2: Dual state write failure + tx delete failure reports statePersistenceFailed & writeGateRequired and protects new records on retry",
                    rL2a.status == BackupArchiveEngine.TxRecoveryStatus.COMMITTED_CLEANUP_PENDING &&
                        rL2a.statePersistenceFailed &&
                        rL2a.writeGateRequired &&
                        !rL2a.completedCleanly &&
                        BackupArchiveEngine.requiresImportWriteGate(devR1l2) &&
                        rL2b.status == BackupArchiveEngine.TxRecoveryStatus.COMMITTED_CLEANUP_PENDING &&
                        !rL2b.completedCleanly &&
                        File(devR1l2, "import_report_history.json").readText(StandardCharsets.UTF_8) == newRepL2 &&
                        File(devR1l2, "media_imports/91919191-9191-4919-8919-919191919191.json").readText(StandardCharsets.UTF_8) == newJnlL2,
                    "rL2a=${rL2a.status}/persistFail=${rL2a.statePersistenceFailed}/gate=${rL2a.writeGateRequired} rL2b=${rL2b.status}",
                )

                // 6l-3: Dual state write failure + simulated cross-process restart (in-memory cleared!) + pre-gate Library B report/triage/journal -> proven new Library B records preserved via library diff & timestamp
                val devR1l3 = File(root, "c6l3_dual_write_fail_cross_proc").apply { mkdirs() }
                seedLibrary(devR1l3, "libB", withVault = false, withImportArtifacts = true)
                val rbDirL3 = File(root, "c6l3_rb").apply { mkdirs() }
                seedLibrary(rbDirL3, "libA", withVault = false, withImportArtifacts = false)
                val txFileL3 = File(devR1l3, BackupArchiveEngine.RESTORE_TX_FILE_NAME)
                txFileL3.writeText(
                    """{"sessionId":"er1_s6l3","phase":"COMMITTED","rollbackDir":"${rbDirL3.absolutePath.replace("\\", "\\\\")}","replaceVault":false,"updatedAtMs":4000,"touchedItems":[],"backedUpItems":[]}""",
                    StandardCharsets.UTF_8,
                )
                val rL3a = BackupArchiveEngine.recoverIncompleteRestoreDetailed(
                    filesDir = devR1l3,
                    cleanupFailureHook = { label ->
                        label == "list:filesDir" ||
                            label == "list:media_imports" ||
                            label == "write:restore_tx.json" ||
                            label == "write:.restore_tx_cleanup_state.json"
                    },
                )
                // Simulate real Android process restart clearing in-memory fallback map
                BackupArchiveEngine.clearInMemoryCleanupStateForTestsOnly()
                // Write valid new Library B report, triage, and journal created after tx commit
                val libBPhotoL3 = File(devR1l3, "user_photos/libB_still.photo").absolutePath.replace("\\", "\\\\")
                val newRepL3 = """{"version":1,"batches":[{"batchId":"b_l3_new","targetAlbumId":"alb_libB","createdAtMs":9500,"finished":true,"items":[{"state":"imported","photoId":"photo_libB_1"}],"chunks":[{"operationId":"92929292-9292-4929-8929-929292929292","chunkIndex":0,"attemptId":1,"indices":[0],"committed":true,"ackPending":false}]}]}"""
                val newTriL3 = """{"version":1,"batches":[{"id":"t_l3_new","createdAtMs":9500,"photos":["photo_libB_1"],"completed":[]}]}"""
                val newJnlL3 = """{"operationId":"92929292-9292-4929-8929-929292929292","batchId":"b_l3_new","state":"ready","status":"success","items":[{"index":0,"record":{"photoId":"photo_libB_1","assetPath":"$libBPhotoL3"}}]}"""
                File(devR1l3, "import_report_history.json").writeText(newRepL3, StandardCharsets.UTF_8)
                File(devR1l3, "import_triage_state.json").writeText(newTriL3, StandardCharsets.UTF_8)
                File(File(devR1l3, "media_imports").apply { mkdirs() }, "92929292-9292-4929-8929-929292929292.json").writeText(newJnlL3, StandardCharsets.UTF_8)

                val rL3b = BackupArchiveEngine.recoverIncompleteRestoreDetailed(filesDir = devR1l3)
                val rL3c = BackupArchiveEngine.recoverIncompleteRestoreDetailed(filesDir = devR1l3)
                val rL3Resolved = BackupArchiveEngine.resolveUnverifiedCommittedCleanup(
                    filesDir = devR1l3,
                    resolution = BackupArchiveEngine.UnverifiedLegacyCleanupResolution.KEEP_ALL_UNVERIFIED,
                )
                check(
                    "C6l-3: Even after dual write failure + cross-process restart (in-memory cleared), Library B report/triage/journal are detected & preserved, then settled cleanly via explicit resolution",
                    rL3a.statePersistenceFailed &&
                        rL3b.status == BackupArchiveEngine.TxRecoveryStatus.COMMITTED_CLEANUP_PENDING &&
                        rL3b.verificationRequired &&
                        !rL3b.completedCleanly &&
                        rL3c.status == BackupArchiveEngine.TxRecoveryStatus.COMMITTED_CLEANUP_PENDING &&
                        rL3Resolved.status == BackupArchiveEngine.TxRecoveryStatus.CLEANED_COMMITTED &&
                        rL3Resolved.completedCleanly &&
                        !txFileL3.exists() &&
                        File(devR1l3, "import_report_history.json").readText(StandardCharsets.UTF_8) == newRepL3 &&
                        File(devR1l3, "import_triage_state.json").readText(StandardCharsets.UTF_8) == newTriL3 &&
                        File(devR1l3, "media_imports/92929292-9292-4929-8929-929292929292.json").readText(StandardCharsets.UTF_8) == newJnlL3,
                    "rL3a.persistFail=${rL3a.statePersistenceFailed} rL3b=${rL3b.status}/ver=${rL3b.verificationRequired} rL3Resolved=${rL3Resolved.status} rep=${File(devR1l3, "import_report_history.json").exists()} tri=${File(devR1l3, "import_triage_state.json").exists()} jnl=${File(devR1l3, "media_imports/92929292-9292-4929-8929-929292929292.json").exists()}",
                )
            }

            run {
                val dir = File(root, "gate_replay").apply { mkdirs() }
                val tx = File(dir, "restore_tx.json")
                for (bad in listOf("{", """{"phase":"UNKNOWN"}""")) {
                    tx.writeText(bad)
                    val outcome = BackupArchiveEngine.recoverIncompleteRestoreDetailed(filesDir = dir)
                    check("Invalid transaction retained: " + bad.length,
                        outcome.status == BackupArchiveEngine.TxRecoveryStatus.ROLLBACK_INCOMPLETE &&
                            BackupArchiveEngine.requiresImportWriteGate(dir) && tx.readText() == bad,
                        "status=" + outcome.status)
                }
                for (phase in listOf("ROLLED_BACK", "COMMITTED")) {
                    tx.writeText("""{"phase":"$phase","rootCaptureState":"CAPTURED","mediaImportsCaptureState":"CAPTURED"}""")
                    check("Safe imports after " + phase, !BackupArchiveEngine.requiresImportWriteGate(dir), phase)
                }
            }

            // 6f. Legacy tx where old report, journal, and blocking tmp dir failed deletion, then Library B replaces them with same-name files -> fingerprint & type guards protect all new files
            run {
                val devR1f = File(root, "c6f_overwrite_guard").apply { mkdirs() }
                seedLibrary(devR1f, "libA", withVault = false, withImportArtifacts = true)
                val blockingDirF = File(devR1f, "import_triage_state.json.tmp").apply {
                    delete()
                    mkdirs()
                    File(this, "lock.dat").writeText("block", StandardCharsets.UTF_8)
                }
                val rbDirF = File(root, "c6f_rb").apply { mkdirs() }
                val txFileF = File(devR1f, BackupArchiveEngine.RESTORE_TX_FILE_NAME)
                txFileF.writeText(
                    """{"sessionId":"er1_s6f","phase":"COMMITTED","rollbackDir":"${rbDirF.absolutePath.replace("\\", "\\\\")}","replaceVault":false,"touchedItems":[],"backedUpItems":[]}""",
                    StandardCharsets.UTF_8,
                )
                val r1 = BackupArchiveEngine.recoverIncompleteRestoreDetailed(
                    filesDir = devR1f,
                    cleanupFailureHook = { label ->
                        label == "delete:import_report_history.json" ||
                            label == "delete:media_imports/11111111-1111-4111-8111-111111111111.json"
                    },
                )
                val newBReport = """{"version":1,"batches":[{"batchId":"b_overwritten_by_libB","targetAlbumId":"alb_libB","createdAtMs":8500,"finished":true,"items":[{"state":"imported","photoId":"photo_libB_1"}],"chunks":[{"operationId":"11111111-1111-4111-8111-111111111111","chunkIndex":0,"attemptId":1,"indices":[0],"committed":true,"ackPending":false}]}]}"""
                val newBJournal = """{"operationId":"11111111-1111-4111-8111-111111111111","batchId":"b_overwritten_by_libB","state":"ready","status":"success","items":[{"index":0,"record":{"photoId":"photo_libB_1"}}]}"""
                val newTmpFile = """{"version":1,"batches":[{"id":"t_tmp_file_new"}]}"""
                File(devR1f, "import_report_history.json").writeText(newBReport, StandardCharsets.UTF_8)
                File(devR1f, "media_imports/11111111-1111-4111-8111-111111111111.json").writeText(newBJournal, StandardCharsets.UTF_8)
                blockingDirF.deleteRecursively()
                File(devR1f, "import_triage_state.json.tmp").writeText(newTmpFile, StandardCharsets.UTF_8)

                val r2 = BackupArchiveEngine.recoverIncompleteRestoreDetailed(filesDir = devR1f)
                check(
                    "C6f: Fingerprint & type guards protect same-name replaced report, journal, and file-replacing-dir with exact content & refs",
                    r1.status == BackupArchiveEngine.TxRecoveryStatus.COMMITTED_CLEANUP_PENDING &&
                        r2.status == BackupArchiveEngine.TxRecoveryStatus.CLEANED_COMMITTED &&
                        r2.completedCleanly &&
                        !txFileF.exists() &&
                        File(devR1f, "import_report_history.json").readText(StandardCharsets.UTF_8) == newBReport &&
                        File(devR1f, "media_imports/11111111-1111-4111-8111-111111111111.json").readText(StandardCharsets.UTF_8) == newBJournal &&
                        File(devR1f, "import_triage_state.json.tmp").isFile &&
                        File(devR1f, "import_triage_state.json.tmp").readText(StandardCharsets.UTF_8) == newTmpFile,
                    "r1=${r1.status} r2=${r2.status} rep=${File(devR1f, "import_report_history.json").exists()} jnl=${File(devR1f, "media_imports/11111111-1111-4111-8111-111111111111.json").exists()} tmp=${File(devR1f, "import_triage_state.json.tmp").isFile}",
                )
            }

            // 6g. New transaction SWAP_FILES crash -> cold-start rollback restores quarantined Library A import artifacts intact;
            // ROLLED_BACK cleanup failure returns ROLLED_BACK_CLEANUP_PENDING and converges cleanly on retry.
            run {
                val devR1g = File(root, "c6g_swap_crash_rb_cleanup").apply { mkdirs() }
                val hashesG = seedLibrary(devR1g, "libA", withVault = true, withImportArtifacts = true)
                val origRep = File(devR1g, "import_report_history.json").readBytes()
                val origTri = File(devR1g, "import_triage_state.json").readBytes()
                val origJnl = File(devR1g, "media_imports/11111111-1111-4111-8111-111111111111.json").readBytes()
                val rbDirG = File(root, "c6g_rb")

                BackupArchiveEngine.commitRestoreArchive(
                    archiveFile = archiveB,
                    filesDir = devR1g,
                    sandboxDir = File(root, "c6g_sb"),
                    rollbackDir = rbDirG,
                    availableSpaceBytes = 512L * 1024L * 1024L,
                    imageValidator = { it.isFile && it.length() > 4 },
                    replaceLocalVault = false,
                    sessionId = "er1_s6g",
                    simulateCrashBeforeCommit = true,
                )
                val txFileG = File(devR1g, BackupArchiveEngine.RESTORE_TX_FILE_NAME)
                val midPhase = JSONObject(txFileG.readText(StandardCharsets.UTF_8)).optString("phase")
                val midIsLibB = sha256(File(devR1g, "user_photos/libB_still.photo")) == hashesB["still"]

                var cacheOnlyCalls = 0
                var destructiveCalls = 0
                val rbPending = BackupArchiveEngine.recoverIncompleteRestoreDetailed(
                    filesDir = devR1g,
                    onInvalidateStateWal = { destructiveCalls++ },
                    onInvalidateWalCacheOnly = { cacheOnlyCalls++ },
                    cleanupFailureHook = { label -> label == "delete:rollback_dir" },
                )
                check(
                    "C6g-1: SWAP_FILES cold rollback restores Library A media + quarantined import artifacts, returns ROLLED_BACK_CLEANUP_PENDING on rollbackDir delete fail",
                    midPhase == BackupArchiveEngine.TX_PHASE_SWAP_FILES &&
                        midIsLibB &&
                        rbPending.status == BackupArchiveEngine.TxRecoveryStatus.ROLLED_BACK_CLEANUP_PENDING &&
                        rbPending.isRolledBack &&
                        !rbPending.completedCleanly &&
                        destructiveCalls == 0 &&
                        cacheOnlyCalls == 1 &&
                        sha256(File(devR1g, "user_photos/libA_still.photo")) == hashesG["still"] &&
                        File(devR1g, "import_report_history.json").readBytes().contentEquals(origRep) &&
                        File(devR1g, "import_triage_state.json").readBytes().contentEquals(origTri) &&
                        File(devR1g, "media_imports/11111111-1111-4111-8111-111111111111.json").readBytes().contentEquals(origJnl),
                    "midPhase=$midPhase status=${rbPending.status} destructive=$destructiveCalls cacheOnly=$cacheOnlyCalls",
                )

                val rbDone = BackupArchiveEngine.recoverIncompleteRestoreDetailed(
                    filesDir = devR1g,
                    onInvalidateStateWal = { destructiveCalls++ },
                    onInvalidateWalCacheOnly = { cacheOnlyCalls++ },
                )
                check(
                    "C6g-2: Retry cleans ROLLED_BACK_CLEANUP_PENDING to ROLLED_BACK with Library A artifacts intact",
                    rbDone.status == BackupArchiveEngine.TxRecoveryStatus.ROLLED_BACK &&
                        rbDone.completedCleanly &&
                        !txFileG.exists() &&
                        !rbDirG.exists() &&
                        destructiveCalls == 0 &&
                        File(devR1g, "import_report_history.json").readBytes().contentEquals(origRep) &&
                        File(devR1g, "import_triage_state.json").readBytes().contentEquals(origTri) &&
                        File(devR1g, "media_imports/11111111-1111-4111-8111-111111111111.json").readBytes().contentEquals(origJnl),
                    "status=${rbDone.status} txExists=${txFileG.exists()} rbExists=${rbDirG.exists()}",
                )
            }
        } finally {
            println("SUMMARY: passed=$passed failed=$failed")
        }
        if (failed > 0) {
            kotlin.system.exitProcess(1)
        }
    }
}
'@
    [IO.File]::WriteAllText($testKt, $testSource, [Text.UTF8Encoding]::new($false))

    $outJar = Join-Path $temp 'v125_e_google_test.jar'
    $sources = @(
        $jsonStubKt,
        $stubsKt,
        $stubSqliteKt,
        $stubMediaKt,
        $errorClassifierSource,
        $parserSource,
        $backupPolicySource,
        $wye1CryptoSource,
        $backupEngineSource,
        $lanProgressSource,
        $testKt
    )

    & java -cp $compiler org.jetbrains.kotlin.cli.jvm.K2JVMCompiler -no-stdlib -classpath $stdlib -d $outJar @sources
    if ($LASTEXITCODE -ne 0) { throw "kotlinc failed with exit code $LASTEXITCODE" }

    $workDir = Join-Path $temp 'work'
    New-Item -ItemType Directory $workDir | Out-Null
    & java -cp "$outJar;$stdlib" V125EGoogleBackupMigrationNativeTest $workDir
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
} finally {
    Remove-Item -Recurse -Force $temp -ErrorAction SilentlyContinue
}
