package com.withyou.couple_photo_prototype

import java.io.File
import java.io.OutputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream
import org.json.JSONObject

/** Read the same library and ritual references as the export snapshot without creating any files. */
internal fun BackupArchiveEngine.preflightLanMigration(
    root: File, reader: ((String) -> ByteArray?)?, history: String?,
): Map<String, Any> {
    fun read(name: String) = reader?.invoke(name) ?: readHealthyStateBytesStrict(root, name)
    val missing = linkedSetOf<String>()
    val originals = linkedMapOf<String, File>()
    val library = materializeMigrationPaths(read(ENTRY_LIBRARY), root, originals, missing)
    val rituals = materializeMigrationPaths(read(ENTRY_RITUALS), root, originals, missing)
    val memories = mergeMigrationExchangeHistory(
        mergeMemoriesDeltaFileIntoBytes(read(ENTRY_MEMORIES), File(root, "memories_state.delta.ndjson")), history,
    )
    val refs = collectReferencedMediaAndAudioNames(library, rituals)
    val photos = File(root, "user_photos")
    val audio = File(root, "user_audio")
    val media = refs?.first?.map { originals[it] ?: File(photos, it) }
        ?: photos.listFiles().orEmpty().filter { isAllowedMediaFileName(it.name) }
    val music = refs?.second?.map { File(audio, it) }
        ?: audio.listFiles().orEmpty().filter { isAllowedAudioFileName(it.name) }
    val voice = collectReferencedVoiceFileNames(library, memories, rituals).map { File(root, "user_voice/$it") }
    val vault = collectVaultExportFilesFromDir(root)
    val secretFiles = vault?.let { it.primaryMediaFiles + it.decoyMediaFiles }.orEmpty()
    val state = listOfNotNull(library, memories, rituals, vault?.headerBytes, vault?.primaryStateBytes, vault?.decoyStateBytes)
    val motion = media.count { it.name.endsWith(".motion.mp4") }
    return mapOf(
        "albums" to (library?.let { JSONObject(String(it, Charsets.UTF_8)).optJSONArray("albums")?.length() } ?: 0),
        "originals" to (media.size - motion),
        "motion" to motion,
        "voice" to voice.size,
        "vault" to secretFiles.count { it.name.endsWith(".wyvm") && !it.name.endsWith(".motion.wyvm") && !it.name.endsWith(".voice.wyvm") },
        "totalBytes" to ((media + music + voice + secretFiles).sumOf { it.length() } + state.sumOf { it.size.toLong() }),
        "missing" to missing.toList(),
        "available" to originals.values.filter { it.name.endsWith(".bin") }.map { it.nameWithoutExtension },
    )
}

/** Counters describe uncompressed payload, excluding the manifest and encryption framing. */
internal class LanMigrationProgress(
    private val now: () -> Long,
    private val emit: (Map<String, Long>) -> Unit,
) {
    private var files = 0L
    private var bytes = 0L
    private var count = 0L
    private var size = 0L
    private var last = now()
    private var baseline = 0L
    private var rate = 0L

    fun totals(items: Int, length: Long) {
        count = items.toLong()
        size = length
    }

    // Standard ZIP extra fields are ignored by older readers and covered by WYE1 authentication.
    fun output(target: OutputStream) = object : ZipOutputStream(target) {
        private var payload = false
        override fun putNextEntry(entry: ZipEntry) {
            payload = entry.name != BackupArchiveEngine.ENTRY_MANIFEST
            if (files == 0L && payload) {
                entry.extra = ByteBuffer.allocate(16).order(ByteOrder.LITTLE_ENDIAN)
                    .putShort(0x5957).putShort(12).putInt(count.toInt()).putLong(size).array()
            }
            super.putNextEntry(entry)
        }
        override fun write(data: ByteArray, offset: Int, length: Int) {
            super.write(data, offset, length)
            if (payload) advance(length)
        }
        override fun closeEntry() {
            super.closeEntry()
            if (payload) item()
            payload = false
        }
    }

    fun readTotals(extra: ByteArray?) {
        if (extra == null || files != 0L) return
        val input = ByteBuffer.wrap(extra).order(ByteOrder.LITTLE_ENDIAN)
        while (input.remaining() >= 4) {
            val id = input.short.toInt() and 65535
            val length = input.short.toInt() and 65535
            if (length > input.remaining()) return
            if (id == 0x5957 && length == 12) {
                val items = input.int
                val total = input.long
                if (items in 1..1_000_000 && total > 0) totals(items, total)
                return
            }
            input.position(input.position() + length)
        }
    }

    fun item() { files++; advance(0) }
    fun advance(delta: Int, terminal: Boolean = false) {
        bytes += delta
        val time = now()
        val elapsed = time - last
        if (elapsed < 200 && !terminal) return
        if (elapsed >= 200) rate = (bytes - baseline) * 1000 / elapsed
        baseline = bytes
        last = time
        emit(mapOf(
            "transferredFiles" to files, "totalFiles" to count,
            "transferredBytes" to bytes, "totalBytes" to size, "bytesPerSec" to rate,
        ))
    }
}
