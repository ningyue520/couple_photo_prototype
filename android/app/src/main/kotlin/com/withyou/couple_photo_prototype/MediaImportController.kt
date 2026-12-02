package com.withyou.couple_photo_prototype

import android.app.Activity
import android.content.Intent
import android.graphics.BitmapFactory
import android.media.ExifInterface
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.provider.MediaStore
import androidx.core.content.FileProvider
import io.flutter.plugin.common.MethodChannel
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.UUID
import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit

/** Imports private photo copies and keeps completed results until acknowledged. */
class MediaImportController(private val activity: Activity) {
    companion object {
        const val PICK_REQUEST = 4101
        const val CAPTURE_REQUEST = 4102
        private const val MAX_IMPORT_PHOTOS = 30
        private const val STATE_OPERATION = "media_operation_id"
        private val worker = ThreadPoolExecutor(1, 1, 0, TimeUnit.SECONDS, ArrayBlockingQueue(8))
        private val main = Handler(Looper.getMainLooper())
        private val callbacks = mutableMapOf<String, Triple<MethodChannel.Result, Boolean, Boolean>>()
        private val running = mutableSetOf<String>()
        private val lock = Any()
    }

    private val filesDir = activity.filesDir
    private val photosDir = File(filesDir, "user_photos").apply { mkdirs() }
    private val journalDir = File(filesDir, "media_imports").apply { mkdirs() }
    private var activeId: String? = null

    fun restore(savedState: Bundle?) {
        val id = savedState?.getString(STATE_OPERATION)
        activeId = id?.takeIf { readJournal(it)?.optString("state") == "awaiting" }
    }

    fun save(outState: Bundle) {
        activeId?.let { outState.putString(STATE_OPERATION, it) }
    }

    fun pick(result: MethodChannel.Result, detailed: Boolean) = launch(result, detailed, false)
    fun capture(result: MethodChannel.Result, detailed: Boolean) = launch(result, detailed, true)

    private fun launch(result: MethodChannel.Result, detailed: Boolean, capture: Boolean) {
        if (activeId != null) {
            if (detailed) result.success(envelope(null, "failure", listOf(itemError(0, "busy"))))
            else result.error("busy", "A media operation is already in progress.", null)
            return
        }
        val id = UUID.randomUUID().toString()
        val file = File(photosDir, "$id.capture.part.jpg")
        val journal = JSONObject().put("operationId", id).put("state", "awaiting")
            .put("capture", capture).put("items", JSONArray())
        try {
            writeJournal(id, journal)
            activeId = id
            synchronized(lock) { callbacks[id] = Triple(result, detailed, capture) }
            val intent = if (capture) {
                val uri = FileProvider.getUriForFile(activity, "${activity.packageName}.fileprovider", file)
                Intent(MediaStore.ACTION_IMAGE_CAPTURE).apply {
                    putExtra(MediaStore.EXTRA_OUTPUT, uri)
                    addFlags(Intent.FLAG_GRANT_WRITE_URI_PERMISSION or Intent.FLAG_GRANT_READ_URI_PERMISSION)
                }
            } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                Intent(MediaStore.ACTION_PICK_IMAGES).apply {
                    putExtra(MediaStore.EXTRA_PICK_IMAGES_MAX, MAX_IMPORT_PHOTOS)
                }
            } else documentIntent()
            @Suppress("DEPRECATION")
            try { activity.startActivityForResult(intent, if (capture) CAPTURE_REQUEST else PICK_REQUEST) }
            catch (error: Exception) {
                if (capture || Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) throw error
                @Suppress("DEPRECATION")
                activity.startActivityForResult(documentIntent(), PICK_REQUEST)
            }
        } catch (_: Exception) {
            file.delete()
            journalFile(id).delete()
            activeId = null
            synchronized(lock) { callbacks.remove(id) }
            if (detailed) result.success(envelope(null, "failure", listOf(itemError(0, "unavailable"))))
            else result.error(if (capture) "camera_unavailable" else "picker_unavailable", "Media unavailable", null)
        }
    }

    private fun documentIntent() = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
        addCategory(Intent.CATEGORY_OPENABLE)
        type = "image/*"
        putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
    }

    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != PICK_REQUEST && requestCode != CAPTURE_REQUEST) return false
        val id = activeId ?: return true
        activeId = null
        val capture = requestCode == CAPTURE_REQUEST
        val captureFile = File(photosDir, "$id.capture.part.jpg")
        if (resultCode != Activity.RESULT_OK) {
            captureFile.delete()
            finish(id, "cancelled", emptyList())
            return true
        }
        val uris = mutableListOf<Uri>()
        if (!capture && data != null) {
            val clip = data.clipData
            if (clip != null) for (i in 0 until clip.itemCount) clip.getItemAt(i).uri?.let(uris::add)
            else data.data?.let(uris::add)
        }
        try {
            synchronized(lock) { running.add(id) }
            checkpoint(id, emptyList())
            worker.execute {
                val items = mutableListOf<Map<String, Any>>()
                try {
                    if (capture) { items.add(importFile(id, 0, captureFile, null)); checkpoint(id, items) }
                    else if (uris.isEmpty()) items.add(itemError(0, "missing_data"))
                    else uris.forEachIndexed { index, uri ->
                        if (index < MAX_IMPORT_PHOTOS) {
                            items.add(importFile(id, index, null, uri))
                            checkpoint(id, items)
                        } else {
                            items.add(itemError(index, "selection_limit"))
                        }
                    }
                    val successes = items.count { it.containsKey("record") }
                    finish(id, when { successes == items.size -> "success"; successes > 0 -> "partial"; else -> "failure" }, items)
                } catch (_: Exception) {
                    main.post { synchronized(lock) { callbacks.remove(id) }?.first?.error("journal_failed", "Could not save import result", null) }
                } finally {
                    synchronized(lock) { running.remove(id) }
                }
            }
        } catch (_: RejectedExecutionException) {
            synchronized(lock) { running.remove(id) }
            captureFile.delete()
            finish(id, "failure", listOf(itemError(0, "busy")))
        } catch (_: Exception) {
            synchronized(lock) { running.remove(id) }
            captureFile.delete()
            synchronized(lock) { callbacks.remove(id) }?.first?.error("journal_failed", "Could not save import result", null)
        }
        return true
    }

    private fun importFile(id: String, index: Int, capture: File?, uri: Uri?): Map<String, Any> {
        val temporary = capture ?: File(photosDir, "$id.$index.part")
        val finalFile = File(photosDir, "$id.$index.photo")
        var committed = false
        var error = "copy_failed"
        try {
            if (uri != null) {
                error = "open_failed"
                val input = activity.contentResolver.openInputStream(uri) ?: return itemError(index, error)
                error = "copy_failed"
                input.use { source -> temporary.outputStream().use { source.copyTo(it) } }
            }
            error = "invalid_image"
            val options = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeFile(temporary.absolutePath, options)
            if (options.outWidth <= 0 || options.outHeight <= 0) return itemError(index, error)
            error = "commit_failed"
            if (!temporary.renameTo(finalFile)) return itemError(index, error)
            committed = true
            val record = recordForFile(finalFile) ?: run {
                finalFile.delete()
                return itemError(index, "invalid_image")
            }
            return mapOf("index" to index, "record" to record)
        } catch (_: Exception) {
            return itemError(index, error)
        } finally {
            if (!committed) temporary.delete()
        }
    }

    private fun recordForFile(file: File): Map<String, Any>? {
        val options = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(file.absolutePath, options)
        if (options.outWidth <= 0 || options.outHeight <= 0) return null
        var width = options.outWidth
        var height = options.outHeight
        try {
            val orientation = ExifInterface(file.absolutePath).getAttributeInt(ExifInterface.TAG_ORIENTATION, ExifInterface.ORIENTATION_NORMAL)
            if (orientation in listOf(ExifInterface.ORIENTATION_ROTATE_90, ExifInterface.ORIENTATION_ROTATE_270, ExifInterface.ORIENTATION_TRANSPOSE, ExifInterface.ORIENTATION_TRANSVERSE)) {
                val previous = width; width = height; height = previous
            }
        } catch (_: Exception) { }
        val timestamp = file.lastModified().takeIf { it > 0 } ?: System.currentTimeMillis()
        val date = Date(timestamp)
        return mapOf("path" to file.absolutePath, "width" to width, "height" to height,
            "aspectHint" to if (width >= height) "landscape" else "portrait",
            "dateLabel" to SimpleDateFormat("yyyy.MM.dd", Locale.US).format(date),
            "timeLabel" to SimpleDateFormat("HH:mm", Locale.US).format(date), "createdAtMs" to timestamp)
    }

    private fun checkpoint(id: String, items: List<Map<String, Any>>) {
        synchronized(lock) {
            val journal = readJournal(id) ?: return
            journal.put("state", "working").put("items", JSONArray(items))
            writeJournal(id, journal)
        }
    }

    private fun finish(id: String, status: String, items: List<Map<String, Any>>) {
        val value = envelope(id, status, items)
        synchronized(lock) {
            if (status == "success" || status == "partial") {
                writeJournal(id, JSONObject(value).put("state", "ready"))
            } else journalFile(id).delete()
        }
        main.post {
            val callback = synchronized(lock) { callbacks.remove(id) } ?: return@post
            if (callback.second) callback.first.success(value)
            else {
                val records = items.mapNotNull { it["record"] }
                if (status == "failure") callback.first.error("import_failed", "Media import failed", null)
                else if (callback.third) callback.first.success(records.firstOrNull())
                else callback.first.success(records)
            }
        }
    }

    private fun itemError(index: Int, code: String): Map<String, Any> = mapOf("index" to index, "errorCode" to code)
    private fun envelope(id: String?, status: String, items: List<Map<String, Any>>): Map<String, Any?> =
        mapOf("operationId" to id, "status" to status, "items" to items)

    fun pending(result: MethodChannel.Result) {
        submit(result) {
            synchronized(lock) {
                journalDir.listFiles()?.filter { it.extension == "json" }?.mapNotNull { file ->
                    val json = readJournal(file.nameWithoutExtension) ?: return@mapNotNull null
                    if (json.optString("state") == "working" && !running.contains(file.nameWithoutExtension)) {
                        val saved = json.optJSONArray("items") ?: JSONArray()
                        val known = (0 until saved.length()).mapNotNull { saved.optJSONObject(it)?.optInt("index") }.toMutableSet()
                        val prefix = "${file.nameWithoutExtension}."
                        photosDir.listFiles()?.filter { it.name.startsWith(prefix) && it.name.endsWith(".photo") }?.forEach { photo ->
                            val index = photo.name.removePrefix(prefix).removeSuffix(".photo").toIntOrNull()
                            if (index != null && index !in known) {
                                val record = recordForFile(photo)
                                if (record != null) { saved.put(JSONObject(mapOf("index" to index, "record" to record))); known.add(index) }
                            }
                        }
                        val isCapture = json.optBoolean("capture")
                        val capture = File(photosDir, "${file.nameWithoutExtension}.capture.part.jpg")
                        if (isCapture && 0 !in known && capture.isFile) {
                            val item = importFile(file.nameWithoutExtension, 0, capture, null)
                            saved.put(JSONObject(item))
                            known.add(0)
                        }
                        photosDir.listFiles()?.filter { it.name.startsWith("${file.nameWithoutExtension}.") && (it.name.endsWith(".part") || it.name.endsWith(".part.jpg")) }?.forEach { it.delete() }
                        if (saved.length() > 0 && (0 until saved.length()).any { saved.optJSONObject(it)?.has("record") == true }) {
                            if (!isCapture) {
                                saved.put(JSONObject().put("index", (known.maxOrNull() ?: -1) + 1).put("errorCode", "interrupted"))
                            }
                            json.put("status", if (isCapture) "success" else "partial")
                                .put("state", "ready").put("items", saved)
                            writeJournal(file.nameWithoutExtension, json)
                        } else {
                            file.delete()
                        }
                    }
                    if (json.optString("state") != "ready") return@mapNotNull null
                    recoverableEnvelope(json)
                } ?: emptyList()
            }
        }
    }

    private fun recoverableEnvelope(journal: JSONObject): Map<String, Any?>? {
        val items = journal.optJSONArray("items") ?: return null
        val available = (0 until items.length()).mapNotNull { index ->
            val item = items.optJSONObject(index) ?: return@mapNotNull null
            val record = item.optJSONObject("record")
            if (record == null || File(record.optString("path")).isFile) {
                jsonToMap(item)
            } else {
                itemError(item.optInt("index"), "missing_file")
            }
        }
        val count = available.count { it.containsKey("record") }
        if (count == 0) return null
        return mapOf(
            "operationId" to journal.optString("operationId"),
            "status" to if (count == available.size) "success" else "partial",
            "items" to available,
        )
    }

    fun acknowledge(id: String?, result: MethodChannel.Result) {
        submit(result) {
            if (id == null || !validId(id)) false
            else synchronized(lock) {
                val file = journalFile(id)
                !file.exists() || (readJournal(id)?.optString("state") == "ready" && file.delete())
            }
        }
    }

    fun delete(path: String?, result: MethodChannel.Result) {
        submit(result) {
            try { val file = File(path ?: "").canonicalFile; file.parentFile == photosDir.canonicalFile && (!file.exists() || (file.isFile && file.delete())) }
            catch (_: Exception) { false }
        }
    }

    private fun submit(result: MethodChannel.Result, operation: () -> Any?) {
        try {
            worker.execute {
                try { val value = operation(); main.post { result.success(value) } }
                catch (_: Exception) { main.post { result.error("media_error", "Media operation failed", null) } }
            }
        } catch (_: RejectedExecutionException) { result.error("busy", "Media worker is busy", null) }
    }

    private fun validId(id: String) = try { UUID.fromString(id).toString() == id } catch (_: Exception) { false }
    private fun journalFile(id: String) = File(journalDir, "$id.json")
    private fun readJournal(id: String): JSONObject? = try {
        if (!validId(id)) null else JSONObject(journalFile(id).readText())
    } catch (_: Exception) { null }
    private fun writeJournal(id: String, json: JSONObject) {
        val temp = File(journalDir, "$id.tmp")
        temp.outputStream().use { it.write(json.toString().toByteArray(Charsets.UTF_8)); it.fd.sync() }
        android.system.Os.rename(temp.absolutePath, journalFile(id).absolutePath)
    }
    private fun jsonToMap(json: JSONObject): Map<String, Any?> = json.keys().asSequence().associateWith { key -> jsonValue(json.get(key)) }
    private fun jsonValue(value: Any?): Any? = when (value) {
        JSONObject.NULL -> null
        is JSONObject -> jsonToMap(value)
        is JSONArray -> (0 until value.length()).map { jsonValue(value.get(it)) }
        else -> value
    }
}
