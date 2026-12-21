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
