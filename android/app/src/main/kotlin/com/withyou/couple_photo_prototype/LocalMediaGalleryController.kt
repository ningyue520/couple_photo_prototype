package com.withyou.couple_photo_prototype

import android.Manifest
import android.app.Activity
import android.content.ContentUris
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Matrix
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.MediaStore
import android.provider.Settings
import android.util.LruCache
import android.util.Size
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import androidx.exifinterface.media.ExifInterface
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.BufferedInputStream
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileInputStream
import java.nio.ByteBuffer
import java.nio.charset.StandardCharsets
import java.util.concurrent.Executors

/**
 * 阳光桌面极净内置全分类相册选择器原生通道控制器（`couple_photo_prototype/local_gallery`）。
 *
 * 能力：
 * - 完整聚合手机所有 MediaStore 相册分类（含微信/QQ/小红书/自建相册/相机/截屏/下载等）
 * - 高速分页与硬件缩略图加载（API 29+ `ContentResolver.loadThumbnail` + 向下兼容兜底）
 * - 后台异步动图/实况批量探测（GIF / WebP / APNG / Motion Photo），带 `mediaId + dateModified` 内存缓存
 */
class LocalMediaGalleryController(
    private val activity: Activity,
) {
    companion object {
        const val METHOD_CHANNEL = "couple_photo_prototype/local_gallery"
        const val REQUEST_GALLERY_PERMISSION = 7610
        const val ALL_BUCKET_ID = "__all__"
        const val ALL_BUCKET_NAME = "全部照片"

        private const val PREFS_NAME = "withyou_local_gallery_prefs"
        private const val KEY_PERMISSION_REQUESTED = "gallery_permission_requested"
        private const val MAX_BATCH_PROBE = 100
        private const val THUMB_JPEG_QUALITY = 80
        private const val KIND_CACHE_CAPACITY = 4096

        private val queryExecutor = Executors.newSingleThreadExecutor()
        private val thumbExecutor = Executors.newFixedThreadPool(4)
        private val probeExecutor = Executors.newFixedThreadPool(2)
        private val mainHandler = Handler(Looper.getMainLooper())
        private val animatedKindCache = object : LruCache<String, CachedMediaKind>(KIND_CACHE_CAPACITY) {}
    }

    private data class CachedMediaKind(
        val dateModifiedSec: Long,
        val kind: String,
    )

    private data class BucketAccumulator(
        val id: String,
        val name: String,
        var count: Int,
        val coverId: String,
        val coverUri: String,
        val latestModifiedSec: Long,
    )

    private data class MediaProbeTarget(
        val id: String,
        val uri: Uri,
        val dateModifiedSec: Long,
        val mimeType: String,
        val sizeBytes: Long,
        val dataPath: String?,
    )

    private var pendingPermissionResult: MethodChannel.Result? = null
    @Volatile
    private var disposed = false

    fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "checkPermission" -> result.success(mapOf("status" to currentPermissionStatus()))
            "requestPermission" -> handleRequestPermission(result)
            "openAppSettings" -> handleOpenAppSettings(result)
            "listBuckets" -> handleListBuckets(result)
            "listMedia" -> {
                val bucketId = call.argument<String>("bucketId")
                val offset = (call.argument<Number>("offset")?.toInt() ?: 0).coerceAtLeast(0)
                val limit = (call.argument<Number>("limit")?.toInt() ?: 60).coerceIn(1, 200)
                handleListMedia(bucketId, offset, limit, result)
            }
            "listMediaInRange" -> {
                val startMs = call.argument<Number>("startMs")?.toLong() ?: 0L
                val endMs = call.argument<Number>("endMs")?.toLong() ?: System.currentTimeMillis()
                val includeScreenshots = call.argument<Boolean>("includeScreenshots") ?: false
                val limit = (call.argument<Number>("limit")?.toInt() ?: 120).coerceIn(1, 300)
                handleListMediaInRange(startMs, endMs, includeScreenshots, limit, result)
            }
            "loadThumbnail" -> {
                val id = call.argument<String>("id")?.trim()
                val width = (call.argument<Number>("width")?.toInt() ?: 256).coerceIn(64, 720)
                val height = (call.argument<Number>("height")?.toInt() ?: 256).coerceIn(64, 720)
                handleLoadThumbnail(id, width, height, result)
            }
            "probeAnimatedBatch" -> {
                val rawIds = call.argument<List<*>>("ids")
                    ?.mapNotNull { it?.toString()?.trim()?.takeIf { s -> s.isNotEmpty() } }
                    ?.take(MAX_BATCH_PROBE)
                    ?: emptyList()
                handleProbeAnimatedBatch(rawIds, result)
            }
            else -> result.notImplemented()
        }
    }

    fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ): Boolean {
        if (requestCode != REQUEST_GALLERY_PERMISSION) return false
        val pending = pendingPermissionResult ?: return true
        pendingPermissionResult = null
        val status = currentPermissionStatus()
        pending.success(mapOf("status" to status))
        return true
    }

    fun dispose() {
        disposed = true
        pendingPermissionResult?.let {
            try {
                it.success(mapOf("status" to "denied"))
            } catch (_: Exception) {
            }
        }
        pendingPermissionResult = null
    }

    private fun prefs() = activity.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)

    private fun primaryReadPermission(): String =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            Manifest.permission.READ_MEDIA_IMAGES
        } else {
            Manifest.permission.READ_EXTERNAL_STORAGE
        }

    private fun currentPermissionStatus(): String {
        val primary = primaryReadPermission()
        if (ContextCompat.checkSelfPermission(activity, primary) == PackageManager.PERMISSION_GRANTED) {
            return "granted"
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            val limitedGranted = ContextCompat.checkSelfPermission(
                activity,
                Manifest.permission.READ_MEDIA_VISUAL_USER_SELECTED,
            ) == PackageManager.PERMISSION_GRANTED
            if (limitedGranted) {
                return "limited"
            }
        }
        val askedBefore = prefs().getBoolean(KEY_PERMISSION_REQUESTED, false)
        val shouldShowRationale = ActivityCompat.shouldShowRequestPermissionRationale(activity, primary)
        return if (askedBefore && !shouldShowRationale) "permanently_denied" else "denied"
    }

    private fun handleRequestPermission(result: MethodChannel.Result) {
        val current = currentPermissionStatus()
        if (current == "granted") {
            result.success(mapOf("status" to "granted"))
            return
        }
        if (pendingPermissionResult != null) {
            result.success(mapOf("status" to current))
            return
        }
        val permissionsToRequest = when {
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE -> arrayOf(
                Manifest.permission.READ_MEDIA_IMAGES,
                Manifest.permission.READ_MEDIA_VISUAL_USER_SELECTED,
            )
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU -> arrayOf(
                Manifest.permission.READ_MEDIA_IMAGES,
            )
            else -> arrayOf(
                Manifest.permission.READ_EXTERNAL_STORAGE,
            )
        }
        prefs().edit().putBoolean(KEY_PERMISSION_REQUESTED, true).apply()
        pendingPermissionResult = result
        try {
            ActivityCompat.requestPermissions(activity, permissionsToRequest, REQUEST_GALLERY_PERMISSION)
        } catch (_: Exception) {
            pendingPermissionResult = null
            result.success(mapOf("status" to currentPermissionStatus()))
        }
    }

    private fun handleOpenAppSettings(result: MethodChannel.Result) {
        try {
            val intent = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
                data = Uri.fromParts("package", activity.packageName, null)
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            activity.startActivity(intent)
            result.success(true)
        } catch (_: Exception) {
            result.success(false)
        }
    }

    private fun buildBaseSelection(): String {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            "(${MediaStore.Images.Media.IS_PENDING} = 0 OR ${MediaStore.Images.Media.IS_PENDING} IS NULL)"
        } else {
            "(${MediaStore.Images.Media.SIZE} > 0 OR ${MediaStore.Images.Media.SIZE} IS NULL)"
        }
    }

    private fun handleListBuckets(result: MethodChannel.Result) {
        queryExecutor.execute {
            val bucketsPayload = try {
                queryBucketsSync()
            } catch (error: SecurityException) {
                ErrorClassifier.DiagnosticRing.record("local_gallery", "list_buckets", ErrorClassifier.CODE_PERMISSION_DENIED)
                emptyList()
            } catch (error: Exception) {
                ErrorClassifier.DiagnosticRing.record("local_gallery", "list_buckets", ErrorClassifier.classify(error))
                emptyList()
            }
            postResult(result, mapOf("buckets" to bucketsPayload))
        }
    }

    private fun queryBucketsSync(): List<Map<String, Any?>> {
        val resolver = activity.contentResolver
        val projection = arrayOf(
            MediaStore.Images.Media._ID,
            MediaStore.Images.Media.BUCKET_ID,
            MediaStore.Images.Media.BUCKET_DISPLAY_NAME,
            MediaStore.Images.Media.DATE_MODIFIED,
        )
        val sortOrder = "${MediaStore.Images.Media.DATE_MODIFIED} DESC, ${MediaStore.Images.Media._ID} DESC"
        val map = LinkedHashMap<String, BucketAccumulator>()
        var totalCount = 0
        var allCoverId: String? = null
        var allCoverUri: String? = null

        resolver.query(
            MediaStore.Images.Media.EXTERNAL_CONTENT_URI,
            projection,
            buildBaseSelection(),
            null,
            sortOrder,
        )?.use { cursor ->
            val idIdx = cursor.getColumnIndexOrThrow(MediaStore.Images.Media._ID)
            val bucketIdIdx = cursor.getColumnIndex(MediaStore.Images.Media.BUCKET_ID)
            val bucketNameIdx = cursor.getColumnIndex(MediaStore.Images.Media.BUCKET_DISPLAY_NAME)
            val dateModIdx = cursor.getColumnIndex(MediaStore.Images.Media.DATE_MODIFIED)

            while (cursor.moveToNext()) {
                val mediaId = cursor.getLong(idIdx)
                val idStr = mediaId.toString()
                val uriStr = ContentUris.withAppendedId(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, mediaId).toString()
                val dateModSec = if (dateModIdx >= 0 && !cursor.isNull(dateModIdx)) cursor.getLong(dateModIdx) else 0L

                if (totalCount == 0) {
                    allCoverId = idStr
                    allCoverUri = uriStr
                }
                totalCount++

                val rawBucketId = if (bucketIdIdx >= 0 && !cursor.isNull(bucketIdIdx)) {
                    cursor.getString(bucketIdIdx)?.trim()
                } else {
                    null
                }
                val bucketId = rawBucketId?.takeIf { it.isNotEmpty() } ?: "__unknown__"
                val rawBucketName = if (bucketNameIdx >= 0 && !cursor.isNull(bucketNameIdx)) {
                    cursor.getString(bucketNameIdx)?.trim()
                } else {
                    null
                }
                val bucketName = rawBucketName?.takeIf { it.isNotEmpty() } ?: "未命名相册"

                val existing = map[bucketId]
                if (existing == null) {
                    map[bucketId] = BucketAccumulator(
                        id = bucketId,
                        name = bucketName,
                        count = 1,
                        coverId = idStr,
                        coverUri = uriStr,
                        latestModifiedSec = dateModSec,
                    )
                } else {
                    existing.count++
                }
            }
        }

        val out = mutableListOf<Map<String, Any?>>()
        out.add(
            mapOf(
                "id" to ALL_BUCKET_ID,
                "name" to ALL_BUCKET_NAME,
                "count" to totalCount,
                "coverId" to allCoverId,
                "coverUri" to allCoverUri,
            ),
        )

        val sortedBuckets = map.values.sortedWith(
            compareByDescending<BucketAccumulator> { it.count }
                .thenByDescending { it.latestModifiedSec },
        )
        for (bucket in sortedBuckets) {
            out.add(
                mapOf(
                    "id" to bucket.id,
                    "name" to bucket.name,
                    "count" to bucket.count,
                    "coverId" to bucket.coverId,
                    "coverUri" to bucket.coverUri,
                ),
            )
        }
        return out
    }

    private fun handleListMedia(
        bucketId: String?,
        offset: Int,
        limit: Int,
        result: MethodChannel.Result,
    ) {
        queryExecutor.execute {
            val payload = try {
                queryMediaPageSync(bucketId, offset, limit)
            } catch (error: SecurityException) {
                ErrorClassifier.DiagnosticRing.record("local_gallery", "list_media", ErrorClassifier.CODE_PERMISSION_DENIED)
                mapOf("items" to emptyList<Any>(), "hasMore" to false)
            } catch (error: Exception) {
                ErrorClassifier.DiagnosticRing.record("local_gallery", "list_media", ErrorClassifier.classify(error))
                mapOf("items" to emptyList<Any>(), "hasMore" to false)
            }
            postResult(result, payload)
        }
    }

    private fun queryMediaPageSync(
        bucketId: String?,
        offset: Int,
        limit: Int,
    ): Map<String, Any> {
        val resolver = activity.contentResolver
        val normalizedBucket = bucketId?.trim()?.takeIf { it.isNotEmpty() && it != ALL_BUCKET_ID }
        val baseSelection = buildBaseSelection()
        val selection: String
        val selectionArgs: Array<String>?
        if (normalizedBucket == null) {
            selection = baseSelection
            selectionArgs = null
        } else if (normalizedBucket == "__unknown__") {
            selection = "$baseSelection AND (${MediaStore.Images.Media.BUCKET_ID} IS NULL OR ${MediaStore.Images.Media.BUCKET_ID} = '')"
            selectionArgs = null
        } else {
            selection = "$baseSelection AND ${MediaStore.Images.Media.BUCKET_ID} = ?"
            selectionArgs = arrayOf(normalizedBucket)
        }

        val projection = mutableListOf(
            MediaStore.Images.Media._ID,
            MediaStore.Images.Media.DISPLAY_NAME,
            MediaStore.Images.Media.MIME_TYPE,
            MediaStore.Images.Media.WIDTH,
            MediaStore.Images.Media.HEIGHT,
            MediaStore.Images.Media.DATE_MODIFIED,
            MediaStore.Images.Media.DATE_TAKEN,
            MediaStore.Images.Media.SIZE,
        ).apply {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                add(MediaStore.Images.Media.ORIENTATION)
            }
        }.toTypedArray()

        val sortOrder = "${MediaStore.Images.Media.DATE_MODIFIED} DESC, ${MediaStore.Images.Media._ID} DESC"
        val items = mutableListOf<Map<String, Any?>>()
        var hasMore = false

        resolver.query(
            MediaStore.Images.Media.EXTERNAL_CONTENT_URI,
            projection,
            selection,
            selectionArgs,
            sortOrder,
        )?.use { cursor ->
            if (offset > 0 && !cursor.moveToPosition(offset - 1)) {
                return mapOf("items" to emptyList<Any>(), "hasMore" to false)
            }
            val idIdx = cursor.getColumnIndexOrThrow(MediaStore.Images.Media._ID)
            val nameIdx = cursor.getColumnIndex(MediaStore.Images.Media.DISPLAY_NAME)
            val mimeIdx = cursor.getColumnIndex(MediaStore.Images.Media.MIME_TYPE)
            val widthIdx = cursor.getColumnIndex(MediaStore.Images.Media.WIDTH)
            val heightIdx = cursor.getColumnIndex(MediaStore.Images.Media.HEIGHT)
            val modIdx = cursor.getColumnIndex(MediaStore.Images.Media.DATE_MODIFIED)
            val takenIdx = cursor.getColumnIndex(MediaStore.Images.Media.DATE_TAKEN)
            val sizeIdx = cursor.getColumnIndex(MediaStore.Images.Media.SIZE)
            val orientIdx = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                cursor.getColumnIndex(MediaStore.Images.Media.ORIENTATION)
            } else {
                -1
            }

            while (cursor.moveToNext()) {
                if (items.size >= limit) {
                    hasMore = true
                    break
                }
                val mediaId = cursor.getLong(idIdx)
                val idStr = mediaId.toString()
                val uriStr = ContentUris.withAppendedId(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, mediaId).toString()
                val displayName = if (nameIdx >= 0 && !cursor.isNull(nameIdx)) cursor.getString(nameIdx) ?: "" else ""
                val mimeType = if (mimeIdx >= 0 && !cursor.isNull(mimeIdx)) {
                    cursor.getString(mimeIdx)?.trim()?.lowercase() ?: "image/jpeg"
                } else {
                    "image/jpeg"
                }
                var width = if (widthIdx >= 0 && !cursor.isNull(widthIdx)) cursor.getInt(widthIdx) else 0
                var height = if (heightIdx >= 0 && !cursor.isNull(heightIdx)) cursor.getInt(heightIdx) else 0
                val orientation = if (orientIdx >= 0 && !cursor.isNull(orientIdx)) cursor.getInt(orientIdx) else 0
                if ((orientation == 90 || orientation == 270) && width > 0 && height > 0) {
                    val tmp = width
                    width = height
                    height = tmp
                }
                val dateModifiedSec = if (modIdx >= 0 && !cursor.isNull(modIdx)) cursor.getLong(modIdx) else 0L
                val dateTakenMs = if (takenIdx >= 0 && !cursor.isNull(takenIdx)) {
                    val raw = cursor.getLong(takenIdx)
                    when {
                        raw in 1_000_000_000L..9_999_999_999L -> raw * 1000L
                        raw >= 100_000_000_000L -> raw
                        else -> null
                    }
                } else {
                    null
                }
                val sizeBytes = if (sizeIdx >= 0 && !cursor.isNull(sizeIdx)) {
                    cursor.getLong(sizeIdx).coerceAtLeast(0L)
                } else {
                    0L
                }
                val cached = animatedKindCache.get(idStr)
                val quickKind = when {
                    cached != null && cached.dateModifiedSec == dateModifiedSec -> cached.kind
                    mimeType == "image/gif" -> MotionPhotoParser.MEDIA_TYPE_ANIMATED_GIF
                    else -> MotionPhotoParser.MEDIA_TYPE_STILL
                }

                items.add(
                    mapOf(
                        "id" to idStr,
                        "uri" to uriStr,
                        "displayName" to displayName,
                        "mimeType" to mimeType,
                        "width" to width,
                        "height" to height,
                        "dateModifiedSec" to dateModifiedSec,
                        "dateTakenMs" to dateTakenMs,
                        "sizeBytes" to sizeBytes,
                        "quickMediaKind" to quickKind,
                    ),
                )
            }
        }

        return mapOf(
            "items" to items,
            "hasMore" to hasMore,
        )
    }

    private fun handleListMediaInRange(
        startMs: Long,
        endMs: Long,
        includeScreenshots: Boolean,
        limit: Int,
        result: MethodChannel.Result,
    ) {
        if (endMs < startMs) {
            result.success(mapOf("items" to emptyList<Any>(), "totalCount" to 0))
            return
        }
        queryExecutor.execute {
            val payload = try {
                queryMediaInRangeSync(startMs, endMs, includeScreenshots, limit)
            } catch (error: SecurityException) {
                ErrorClassifier.DiagnosticRing.record(
                    "local_gallery",
                    "list_media_in_range",
                    ErrorClassifier.CODE_PERMISSION_DENIED,
                )
                mapOf("items" to emptyList<Any>(), "totalCount" to 0)
            } catch (error: Exception) {
                ErrorClassifier.DiagnosticRing.record(
                    "local_gallery",
                    "list_media_in_range",
                    ErrorClassifier.classify(error),
                )
                mapOf("items" to emptyList<Any>(), "totalCount" to 0)
            }
            postResult(result, payload)
        }
    }

    private fun queryMediaInRangeSync(
        startMs: Long,
        endMs: Long,
        includeScreenshots: Boolean,
        limit: Int,
    ): Map<String, Any> {
        val resolver = activity.contentResolver
        val baseSelection = buildBaseSelection()
        // 宽松下界预过滤（往前多留 1 天缓冲兼容秒/毫秒与时区差异），避免全库扫描数万张历史旧照
        val marginMs = 86_400_000L
        val lowerMs = (startMs - marginMs).coerceAtLeast(0L)
        val lowerSec = (lowerMs / 1000L).coerceAtLeast(0L)
        val selection = "$baseSelection AND (" +
            "${MediaStore.Images.Media.DATE_TAKEN} >= ? OR " +
            "${MediaStore.Images.Media.DATE_ADDED} >= ? OR " +
            "${MediaStore.Images.Media.DATE_MODIFIED} >= ?)"
        val selectionArgs = arrayOf(
            lowerMs.toString(),
            lowerSec.toString(),
            lowerSec.toString(),
        )

        val projection = mutableListOf(
            MediaStore.Images.Media._ID,
            MediaStore.Images.Media.DISPLAY_NAME,
            MediaStore.Images.Media.MIME_TYPE,
            MediaStore.Images.Media.WIDTH,
            MediaStore.Images.Media.HEIGHT,
            MediaStore.Images.Media.DATE_MODIFIED,
            MediaStore.Images.Media.DATE_ADDED,
            MediaStore.Images.Media.DATE_TAKEN,
            MediaStore.Images.Media.SIZE,
            MediaStore.Images.Media.BUCKET_DISPLAY_NAME,
        ).apply {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                add(MediaStore.Images.Media.ORIENTATION)
                add(MediaStore.Images.Media.RELATIVE_PATH)
            }
        }.toTypedArray()

        val sortOrder = "${MediaStore.Images.Media.DATE_MODIFIED} DESC, ${MediaStore.Images.Media._ID} DESC"
        data class RangeCandidate(
            val effectiveMs: Long,
            val mediaId: Long,
            val payload: Map<String, Any?>,
        )
        val matched = mutableListOf<RangeCandidate>()
        var totalCount = 0

        resolver.query(
            MediaStore.Images.Media.EXTERNAL_CONTENT_URI,
            projection,
            selection,
            selectionArgs,
            sortOrder,
        )?.use { cursor ->
            val idIdx = cursor.getColumnIndexOrThrow(MediaStore.Images.Media._ID)
            val nameIdx = cursor.getColumnIndex(MediaStore.Images.Media.DISPLAY_NAME)
            val mimeIdx = cursor.getColumnIndex(MediaStore.Images.Media.MIME_TYPE)
            val widthIdx = cursor.getColumnIndex(MediaStore.Images.Media.WIDTH)
            val heightIdx = cursor.getColumnIndex(MediaStore.Images.Media.HEIGHT)
            val modIdx = cursor.getColumnIndex(MediaStore.Images.Media.DATE_MODIFIED)
            val addedIdx = cursor.getColumnIndex(MediaStore.Images.Media.DATE_ADDED)
            val takenIdx = cursor.getColumnIndex(MediaStore.Images.Media.DATE_TAKEN)
            val sizeIdx = cursor.getColumnIndex(MediaStore.Images.Media.SIZE)
            val bucketNameIdx = cursor.getColumnIndex(MediaStore.Images.Media.BUCKET_DISPLAY_NAME)
            val orientIdx = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                cursor.getColumnIndex(MediaStore.Images.Media.ORIENTATION)
            } else {
                -1
            }
            val relPathIdx = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                cursor.getColumnIndex(MediaStore.Images.Media.RELATIVE_PATH)
            } else {
                -1
            }

            while (cursor.moveToNext()) {
                val dateTakenMs = if (takenIdx >= 0 && !cursor.isNull(takenIdx)) {
                    val raw = cursor.getLong(takenIdx)
                    when {
                        raw in 1_000_000_000L..9_999_999_999L -> raw * 1000L
                        raw >= 100_000_000_000L -> raw
                        else -> null
                    }
                } else {
                    null
                }
                val dateAddedSec = if (addedIdx >= 0 && !cursor.isNull(addedIdx)) cursor.getLong(addedIdx) else 0L
                val dateModifiedSec = if (modIdx >= 0 && !cursor.isNull(modIdx)) cursor.getLong(modIdx) else 0L
                val effectiveMs = dateTakenMs
                    ?: (if (dateAddedSec > 0L) dateAddedSec * 1000L else null)
                    ?: (if (dateModifiedSec > 0L) dateModifiedSec * 1000L else null)
                    ?: continue

                if (effectiveMs < startMs || effectiveMs > endMs) {
                    continue
                }

                val displayName = if (nameIdx >= 0 && !cursor.isNull(nameIdx)) cursor.getString(nameIdx) ?: "" else ""
                val bucketName = if (bucketNameIdx >= 0 && !cursor.isNull(bucketNameIdx)) {
                    cursor.getString(bucketNameIdx)?.trim()
                } else {
                    null
                }
                val relPath = if (relPathIdx >= 0 && !cursor.isNull(relPathIdx)) {
                    cursor.getString(relPathIdx)?.trim()
                } else {
                    null
                }
                val isScreenshot = VisionLabelMapper.isScreenshotMedia(bucketName, displayName, relPath)
                if (!includeScreenshots && isScreenshot) {
                    continue
                }

                totalCount++
                // 为保证按 effectiveMs 精准倒序，最多缓存 3 倍 limit 候选后裁剪
                if (matched.size >= limit * 3) {
                    continue
                }

                val mediaId = cursor.getLong(idIdx)
                val idStr = mediaId.toString()
                val uriStr = ContentUris.withAppendedId(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, mediaId).toString()
                val mimeType = if (mimeIdx >= 0 && !cursor.isNull(mimeIdx)) {
                    cursor.getString(mimeIdx)?.trim()?.lowercase() ?: "image/jpeg"
                } else {
                    "image/jpeg"
                }
                var width = if (widthIdx >= 0 && !cursor.isNull(widthIdx)) cursor.getInt(widthIdx) else 0
                var height = if (heightIdx >= 0 && !cursor.isNull(heightIdx)) cursor.getInt(heightIdx) else 0
                val orientation = if (orientIdx >= 0 && !cursor.isNull(orientIdx)) cursor.getInt(orientIdx) else 0
                if ((orientation == 90 || orientation == 270) && width > 0 && height > 0) {
                    val tmp = width
                    width = height
                    height = tmp
                }
                val sizeBytes = if (sizeIdx >= 0 && !cursor.isNull(sizeIdx)) {
                    cursor.getLong(sizeIdx).coerceAtLeast(0L)
                } else {
                    0L
                }
                val cached = animatedKindCache.get(idStr)
                val quickKind = when {
                    cached != null && cached.dateModifiedSec == dateModifiedSec -> cached.kind
                    mimeType == "image/gif" -> MotionPhotoParser.MEDIA_TYPE_ANIMATED_GIF
                    else -> MotionPhotoParser.MEDIA_TYPE_STILL
                }

                matched.add(
                    RangeCandidate(
                        effectiveMs = effectiveMs,
                        mediaId = mediaId,
                        payload = mapOf(
                            "id" to idStr,
                            "uri" to uriStr,
                            "displayName" to displayName,
                            "mimeType" to mimeType,
                            "width" to width,
                            "height" to height,
                            "dateModifiedSec" to dateModifiedSec,
                            "dateTakenMs" to (dateTakenMs ?: effectiveMs),
                            "sizeBytes" to sizeBytes,
                            "bucketName" to (bucketName ?: ""),
                            "isScreenshot" to isScreenshot,
                            "quickMediaKind" to quickKind,
                        ),
                    ),
                )
            }
        }

        val sortedItems = matched
            .sortedWith(
                compareByDescending<RangeCandidate> { it.effectiveMs }
                    .thenByDescending { it.mediaId },
            )
            .take(limit)
            .map { it.payload }

        return mapOf(
            "items" to sortedItems,
            "totalCount" to totalCount,
        )
    }

    private fun handleLoadThumbnail(
        id: String?,
        width: Int,
        height: Int,
        result: MethodChannel.Result,
    ) {
        val mediaId = id?.toLongOrNull()
        if (mediaId == null || mediaId <= 0L) {
            result.success(null)
            return
        }
        thumbExecutor.execute {
            val bytes = try {
                loadThumbnailBytesSync(mediaId, width, height)
            } catch (_: Throwable) {
                null
            }
            postResult(result, bytes)
        }
    }

    private fun loadThumbnailBytesSync(mediaId: Long, width: Int, height: Int): ByteArray? {
        val uri = ContentUris.withAppendedId(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, mediaId)
        var bitmap: Bitmap? = null
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                bitmap = try {
                    activity.contentResolver.loadThumbnail(uri, Size(width, height), null)
                } catch (_: Exception) {
                    null
                }
            } else {
                @Suppress("DEPRECATION")
                bitmap = try {
                    MediaStore.Images.Thumbnails.getThumbnail(
                        activity.contentResolver,
                        mediaId,
                        MediaStore.Images.Thumbnails.MINI_KIND,
                        BitmapFactory.Options().apply { inPreferredConfig = Bitmap.Config.RGB_565 },
                    )
                } catch (_: Exception) {
                    null
                }
            }

            if (bitmap == null) {
                bitmap = decodeSampledBitmapFallback(uri, width, height)
            }
            val resolved = bitmap ?: return null
            val out = ByteArrayOutputStream()
            val ok = resolved.compress(Bitmap.CompressFormat.JPEG, THUMB_JPEG_QUALITY, out)
            return if (ok) out.toByteArray() else null
        } finally {
            try {
                bitmap?.recycle()
            } catch (_: Exception) {
            }
        }
    }

    private fun decodeSampledBitmapFallback(uri: Uri, reqWidth: Int, reqHeight: Int): Bitmap? {
        val resolver = activity.contentResolver
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        resolver.openInputStream(uri)?.use { stream ->
            BitmapFactory.decodeStream(stream, null, bounds)
        } ?: return null
        if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return null

        var inSampleSize = 1
        val targetMax = maxOf(reqWidth, reqHeight).coerceAtLeast(64)
        val rawMax = maxOf(bounds.outWidth, bounds.outHeight)
        while (rawMax / (inSampleSize * 2) >= targetMax) {
            inSampleSize *= 2
        }

        val decodeOpts = BitmapFactory.Options().apply {
            this.inSampleSize = inSampleSize
            inPreferredConfig = Bitmap.Config.RGB_565
        }
        val decoded = resolver.openInputStream(uri)?.use { stream ->
            BitmapFactory.decodeStream(stream, null, decodeOpts)
        } ?: return null

        val orientation = try {
            resolver.openInputStream(uri)?.use { stream ->
                ExifInterface(stream).getAttributeInt(
                    ExifInterface.TAG_ORIENTATION,
                    ExifInterface.ORIENTATION_NORMAL,
                )
            } ?: ExifInterface.ORIENTATION_NORMAL
        } catch (_: Exception) {
            ExifInterface.ORIENTATION_NORMAL
        }

        val matrix = Matrix()
        when (orientation) {
            ExifInterface.ORIENTATION_ROTATE_90 -> matrix.postRotate(90f)
            ExifInterface.ORIENTATION_ROTATE_180 -> matrix.postRotate(180f)
            ExifInterface.ORIENTATION_ROTATE_270 -> matrix.postRotate(270f)
            ExifInterface.ORIENTATION_FLIP_HORIZONTAL -> matrix.postScale(-1f, 1f)
            ExifInterface.ORIENTATION_FLIP_VERTICAL -> matrix.postScale(1f, -1f)
            ExifInterface.ORIENTATION_TRANSPOSE -> {
                matrix.postRotate(90f)
                matrix.postScale(-1f, 1f)
            }
            ExifInterface.ORIENTATION_TRANSVERSE -> {
                matrix.postRotate(270f)
                matrix.postScale(-1f, 1f)
            }
        }
        if (matrix.isIdentity) return decoded
        return try {
            val rotated = Bitmap.createBitmap(decoded, 0, 0, decoded.width, decoded.height, matrix, true)
            if (rotated !== decoded) decoded.recycle()
            rotated
        } catch (_: Throwable) {
            decoded
        }
    }

    private fun handleProbeAnimatedBatch(ids: List<String>, result: MethodChannel.Result) {
        if (ids.isEmpty()) {
            result.success(mapOf("kinds" to emptyMap<String, String>()))
            return
        }
        probeExecutor.execute {
            val kinds = try {
                probeBatchSync(ids)
            } catch (_: Exception) {
                emptyMap()
            }
            postResult(result, mapOf("kinds" to kinds))
        }
    }

    private fun probeBatchSync(ids: List<String>): Map<String, String> {
        val numericIds = ids.mapNotNull { it.toLongOrNull() }.distinct()
        if (numericIds.isEmpty()) return emptyMap()

        val targets = queryProbeTargets(numericIds)
        val resultKinds = LinkedHashMap<String, String>(targets.size)

        for (target in targets) {
            val cached = animatedKindCache.get(target.id)
            if (cached != null && cached.dateModifiedSec == target.dateModifiedSec) {
                resultKinds[target.id] = cached.kind
                continue
            }
            val detected = detectMediaKind(target)
            animatedKindCache.put(target.id, CachedMediaKind(target.dateModifiedSec, detected))
            resultKinds[target.id] = detected
        }
        return resultKinds
    }

    private fun queryProbeTargets(mediaIds: List<Long>): List<MediaProbeTarget> {
        val placeholders = mediaIds.joinToString(",") { "?" }
        val args = mediaIds.map { it.toString() }.toTypedArray()
        @Suppress("DEPRECATION")
        val projection = arrayOf(
            MediaStore.Images.Media._ID,
            MediaStore.Images.Media.DATE_MODIFIED,
            MediaStore.Images.Media.MIME_TYPE,
            MediaStore.Images.Media.SIZE,
            MediaStore.Images.Media.DATA,
        )
        val targets = mutableListOf<MediaProbeTarget>()
        try {
            activity.contentResolver.query(
                MediaStore.Images.Media.EXTERNAL_CONTENT_URI,
                projection,
                "${MediaStore.Images.Media._ID} IN ($placeholders)",
                args,
                null,
            )?.use { cursor ->
                val idIdx = cursor.getColumnIndexOrThrow(MediaStore.Images.Media._ID)
                val modIdx = cursor.getColumnIndex(MediaStore.Images.Media.DATE_MODIFIED)
                val mimeIdx = cursor.getColumnIndex(MediaStore.Images.Media.MIME_TYPE)
                val sizeIdx = cursor.getColumnIndex(MediaStore.Images.Media.SIZE)
                @Suppress("DEPRECATION")
                val dataIdx = cursor.getColumnIndex(MediaStore.Images.Media.DATA)

                while (cursor.moveToNext()) {
                    val mediaId = cursor.getLong(idIdx)
                    val idStr = mediaId.toString()
                    val uri = ContentUris.withAppendedId(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, mediaId)
                    val dateMod = if (modIdx >= 0 && !cursor.isNull(modIdx)) cursor.getLong(modIdx) else 0L
                    val mime = if (mimeIdx >= 0 && !cursor.isNull(mimeIdx)) {
                        cursor.getString(mimeIdx)?.trim()?.lowercase() ?: ""
                    } else {
                        ""
                    }
                    val sizeBytes = if (sizeIdx >= 0 && !cursor.isNull(sizeIdx)) cursor.getLong(sizeIdx) else 0L
                    val dataPath = if (dataIdx >= 0 && !cursor.isNull(dataIdx)) cursor.getString(dataIdx) else null
                    targets.add(MediaProbeTarget(idStr, uri, dateMod, mime, sizeBytes, dataPath))
                }
            }
        } catch (_: Exception) {
        }
        return targets
    }

    private fun detectMediaKind(target: MediaProbeTarget): String {
        val directPath = target.dataPath?.trim()
        if (!directPath.isNullOrEmpty()) {
            val file = File(directPath)
            if (file.isFile && file.canRead() && file.length() >= 12L) {
                return MotionPhotoParser.probeMediaKind(file)
            }
        }
        return probeViaContentResolver(target)
    }

    /**
     * Scoped Storage 兜底探测（当 DATA 路径不可读时通过 ContentResolver 零落盘探测 GIF/APNG/WebP/实况）。
     */
    private fun probeViaContentResolver(target: MediaProbeTarget): String {
        val resolver = activity.contentResolver
        return try {
            val header = resolver.openInputStream(target.uri)?.use { stream ->
                val buf = ByteArray(12)
                var readTotal = 0
                while (readTotal < buf.size) {
                    val n = stream.read(buf, readTotal, buf.size - readTotal)
                    if (n <= 0) break
                    readTotal += n
                }
                if (readTotal == buf.size) buf else null
            } ?: return MotionPhotoParser.MEDIA_TYPE_STILL

            // GIF
            if (header[0] == 'G'.code.toByte() && header[1] == 'I'.code.toByte() && header[2] == 'F'.code.toByte()) {
                val animated = resolver.openInputStream(target.uri)?.use {
                    MotionPhotoParser.isAnimatedGif(BufferedInputStream(it, 8192))
                } ?: false
                return if (animated) MotionPhotoParser.MEDIA_TYPE_ANIMATED_GIF else MotionPhotoParser.MEDIA_TYPE_STILL
            }
            // PNG / APNG
            if ((header[0].toInt() and 0xFF) == 0x89 && header[1] == 'P'.code.toByte() &&
                header[2] == 'N'.code.toByte() && header[3] == 'G'.code.toByte()
            ) {
                val animated = resolver.openInputStream(target.uri)?.use {
                    MotionPhotoParser.isAnimatedPng(BufferedInputStream(it, 8192))
                } ?: false
                return if (animated) MotionPhotoParser.MEDIA_TYPE_ANIMATED_PNG else MotionPhotoParser.MEDIA_TYPE_STILL
            }
            // WebP / JPEG / HEIC：通过 FileChannel 随机访问探测
            resolver.openFileDescriptor(target.uri, "r")?.use { pfd ->
                val procFd = File("/proc/self/fd/${pfd.fd}")
                if (procFd.canRead() && procFd.length() >= 12L) {
                    return MotionPhotoParser.probeMediaKind(procFd)
                }
                FileInputStream(pfd.fileDescriptor).channel.use { channel ->
                    val size = channel.size()
                    if (size < 20L) return MotionPhotoParser.MEDIA_TYPE_STILL
                    // WebP 快速通道探测
                    if (header[0] == 'R'.code.toByte() && header[1] == 'I'.code.toByte() &&
                        header[8] == 'W'.code.toByte() && header[9] == 'E'.code.toByte()
                    ) {
                        val scanLen = minOf(size, 256L * 1024L).toInt()
                        val buf = ByteBuffer.allocate(scanLen)
                        channel.read(buf, 0L)
                        val text = String(buf.array(), StandardCharsets.ISO_8859_1)
                        val hasAnim = text.contains("ANIM")
                        val firstAnmf = text.indexOf("ANMF")
                        val secondAnmf = if (firstAnmf >= 0) text.indexOf("ANMF", firstAnmf + 4) else -1
                        return if (hasAnim && secondAnmf > firstAnmf) {
                            MotionPhotoParser.MEDIA_TYPE_ANIMATED_WEBP
                        } else {
                            MotionPhotoParser.MEDIA_TYPE_STILL
                        }
                    }
                    // JPEG / HEIC 实况快速特征检测
                    val headLen = minOf(size, 64L * 1024L).toInt()
                    val headBuf = ByteBuffer.allocate(headLen)
                    channel.read(headBuf, 0L)
                    val headText = String(headBuf.array(), StandardCharsets.ISO_8859_1)
                    if (headText.contains("MotionPhoto", ignoreCase = true) ||
                        headText.contains("MicroVideo", ignoreCase = true) ||
                        headText.contains("LivePhoto", ignoreCase = true)
                    ) {
                        return MotionPhotoParser.MEDIA_TYPE_MOTION_PHOTO
                    }
                    val tailLen = minOf(size, 128L * 1024L).toInt()
                    val tailBuf = ByteBuffer.allocate(tailLen)
                    channel.read(tailBuf, size - tailLen.toLong())
                    val tailText = String(tailBuf.array(), StandardCharsets.ISO_8859_1)
                    if (tailText.contains("MotionPhoto_Data") ||
                        (tailText.contains("ftyp") && tailText.contains("moov"))
                    ) {
                        return MotionPhotoParser.MEDIA_TYPE_MOTION_PHOTO
                    }
                }
            }
            MotionPhotoParser.MEDIA_TYPE_STILL
        } catch (_: Exception) {
            MotionPhotoParser.MEDIA_TYPE_STILL
        }
    }

    private fun postResult(result: MethodChannel.Result, value: Any?) {
        mainHandler.post {
            if (!disposed) {
                try {
                    result.success(value)
                } catch (_: Exception) {
                }
            }
        }
    }
}
