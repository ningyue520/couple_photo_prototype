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

            // === Case 4: Cold-start recovery of COMMITTED tx also cleans leftover old import artifacts ===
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
            }

            // 6e. Directory enumeration failure (listFiles == null) MUST NOT skip cache invalidation or report CLEANED_COMMITTED
            run {
                val devR1e = File(root, "c6e_enum_fail").apply { mkdirs() }
                seedLibrary(devR1e, "libA", withVault = false, withImportArtifacts = true)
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
                val resRecovered = BackupArchiveEngine.recoverIncompleteRestoreDetailed(
                    filesDir = devR1e,
                    onInvalidateStateWal = { walCalls++ },
                )
                check(
                    "C6e-2: Once directory listing succeeds, leftover old journals are cleared and tx converges to CLEANED_COMMITTED",
                    resRecovered.status == BackupArchiveEngine.TxRecoveryStatus.CLEANED_COMMITTED &&
                        resRecovered.completedCleanly &&
                        !txFileE.exists() &&
                        walCalls == 1 &&
                        File(devR1e, "media_imports").listFiles()?.isEmpty() != false,
                    "status=${resRecovered.status} txExists=${txFileE.exists()} walCalls=$walCalls",
                )
            }

            // 6f. Legacy tx where old import_report_history.json failed deletion, then Library B overwrites it with new content -> fingerprint guard protects new report
            run {
                val devR1f = File(root, "c6f_overwrite_guard").apply { mkdirs() }
                seedLibrary(devR1f, "libA", withVault = false, withImportArtifacts = true)
                val rbDirF = File(root, "c6f_rb").apply { mkdirs() }
                val txFileF = File(devR1f, BackupArchiveEngine.RESTORE_TX_FILE_NAME)
                txFileF.writeText(
                    """{"sessionId":"er1_s6f","phase":"COMMITTED","rollbackDir":"${rbDirF.absolutePath.replace("\\", "\\\\")}","replaceVault":false,"touchedItems":[],"backedUpItems":[]}""",
                    StandardCharsets.UTF_8,
                )
                val r1 = BackupArchiveEngine.recoverIncompleteRestoreDetailed(
                    filesDir = devR1f,
                    cleanupFailureHook = { label -> label == "delete:import_report_history.json" },
                )
                val newBReport = """{"version":1,"batches":[{"batchId":"b_overwritten_by_libB","targetAlbumId":"alb_libB"}]}"""
                File(devR1f, "import_report_history.json").writeText(newBReport, StandardCharsets.UTF_8)
                val r2 = BackupArchiveEngine.recoverIncompleteRestoreDetailed(filesDir = devR1f)
                check(
                    "C6f: Fingerprint guard prevents deleting import_report_history.json after Library B overwrote it with new content",
                    r1.status == BackupArchiveEngine.TxRecoveryStatus.COMMITTED_CLEANUP_PENDING &&
                        r2.status == BackupArchiveEngine.TxRecoveryStatus.CLEANED_COMMITTED &&
                        !txFileF.exists() &&
                        File(devR1f, "import_report_history.json").readText(StandardCharsets.UTF_8) == newBReport,
                    "r1=${r1.status} r2=${r2.status} exists=${File(devR1f, "import_report_history.json").exists()}",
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
