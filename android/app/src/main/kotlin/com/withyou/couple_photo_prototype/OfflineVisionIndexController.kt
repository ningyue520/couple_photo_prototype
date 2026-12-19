package com.withyou.couple_photo_prototype

import android.app.Activity
import android.content.Intent
import android.content.IntentFilter
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.Uri
import android.os.BatteryManager
import android.os.Handler
import android.os.Looper
import android.os.Process
import androidx.exifinterface.media.ExifInterface
import com.google.android.gms.tasks.Tasks
import com.google.mlkit.vision.common.InputImage
import com.google.mlkit.vision.face.FaceDetection
import com.google.mlkit.vision.face.FaceDetector
import com.google.mlkit.vision.face.FaceDetectorOptions
import com.google.mlkit.vision.label.ImageLabeler
import com.google.mlkit.vision.label.ImageLabeling
import com.google.mlkit.vision.label.defaults.ImageLabelerOptions
import io.flutter.FlutterInjector
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileInputStream
import java.io.InputStream
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean

/**
 * 100% 离线端侧智能识图与 SQLite WAL/FTS 检索原生通道控制器（`couple_photo_prototype/vision_index`）。
 *
 * 性能与隐私红线：
 * - 基于 ML Kit Bundled（`image-labeling:17.0.9` + `face-detection:16.1.7`），全链路零联网、零遥测；
 * - 低优单线程串行推理（并发 = 1）、下采样 `<= 480px RGB_565` 并立即 `recycle()`、80ms 节流、
 *   电量 `< 20%`（未充电）或显式暂停时平滑跳过返回 `skipped = true`；
 * - 动态图/实况照仅取静帧首帧；老旧机型初始化异常时捕获并优雅降级 `supported = false`；
 * - 严禁接触暗室/密文/回收站/路径穿越；同时兼容应用私有文件、`assets/` 与相册 `content://` URI。
 */
class OfflineVisionIndexController(
    private val activity: Activity,
    private val storageGate: StorageMaintenanceGate? = null,
) {
    companion object {
        const val METHOD_CHANNEL = "couple_photo_prototype/vision_index"
        private const val MAX_DECODE_EDGE = 480
        private const val THROTTLE_MS = 80L
        private const val LOW_BATTERY_THRESHOLD_PCT = 20
        private const val MLKIT_TASK_TIMEOUT_SEC = 5L
        private const val MAX_BATCH_SIZE = 120
    }

    private data class AnalyzeItemInput(
        val photoId: String,
        val path: String,
        val isAnimated: Boolean,
    )

    private data class DecodedVisionBitmap(
        val bitmap: Bitmap,
        val rotationDegrees: Int,
    )

    private val appContext = activity.applicationContext
    private val mainHandler = Handler(Looper.getMainLooper())
    private val searchIndexDelegate = lazy { LibrarySearchIndexDb(appContext) }
    private val searchIndexDb by searchIndexDelegate

    private val visionExecutor = Executors.newSingleThreadExecutor { runnable ->
        Thread({
            try {
                Process.setThreadPriority(Process.THREAD_PRIORITY_BACKGROUND)
            } catch (_: Throwable) {
            }
            runnable.run()
        }, "withyou-vision-worker").apply {
            isDaemon = true
            priority = Thread.MIN_PRIORITY
        }
    }

    private val indexDbExecutor = Executors.newSingleThreadExecutor { runnable ->
        Thread({
            try {
                Process.setThreadPriority(Process.THREAD_PRIORITY_BACKGROUND)
            } catch (_: Throwable) {
            }
            runnable.run()
        }, "withyou-search-db").apply {
            isDaemon = true
        }
    }

    private val ocrIdleLock = Any()
    private val idleActions = java.util.ArrayDeque<Pair<Long, () -> Unit>>()
    private val idleClose = object : Runnable {
        override fun run() {
            val action = synchronized(ocrIdleLock) {
                val pending = idleActions.peekFirst() ?: return
                // A new lease can replace the deadline after this callback was dequeued.
                if (android.os.SystemClock.uptimeMillis() < pending.first) return
                idleActions.removeFirst()
                idleActions.peekFirst()?.let { mainHandler.postAtTime(this, it.first) }
                pending.second
            }
            if (disposed.get()) return
            try {
                visionExecutor.execute { if (!disposed.get()) runCatching { action() } }
            } catch (_: java.util.concurrent.RejectedExecutionException) {
                // Disposal closes the recognizer on the vision executor.
            }
        }
    }

    private val ocrDelegate = lazy {
        OfflineOcrTextController(appContext.filesDir, searchIndexDb, storageGate, ::ocrPaused) { delay, action ->
            synchronized(ocrIdleLock) {
                if (!disposed.get()) {
                    // Keep the 10-second retry but schedule only one callback at a time.
                    if (delay <= 5_000L) {
                        mainHandler.removeCallbacks(idleClose)
                        idleActions.clear()
                    }
                    val deadline = android.os.SystemClock.uptimeMillis() + delay
                    idleActions.addLast(deadline to action)
                    if (idleActions.size == 1) mainHandler.postAtTime(idleClose, deadline)
                }
            }
        }
    }

    private fun ocrPaused(): Boolean = isPausedOrStopped() || storageGate?.isExclusiveActive == true ||
        isBatteryTooLowForInference() ||
        (android.os.Build.VERSION.SDK_INT >= 29 &&
            (appContext.getSystemService(android.os.PowerManager::class.java)?.currentThermalStatus ?: 0) >=
            android.os.PowerManager.THERMAL_STATUS_SEVERE)

    private val userPaused = AtomicBoolean(false)
    private val hostPaused = AtomicBoolean(false)
    private val disposed = AtomicBoolean(false)

    @Volatile
    private var mlKitInitAttempted = false
    @Volatile
    private var mlKitSupported = true
    private var imageLabeler: ImageLabeler? = null
    private var faceDetector: FaceDetector? = null

    // Worker writes only aggregate evidence. A snapshot never initializes ML Kit.
    @Volatile private var indexedCount = 0
    @Volatile private var lastFaceCount = 0
    @Volatile private var visionError: String? = null

    private fun getVisionHealthSnapshot() = mapOf(
        "mlKitSupported" to (mlKitSupported && indexedCount > 0),
        "indexedCount" to indexedCount,
        "faceCount" to lastFaceCount,
        "hasDetectedFace" to (lastFaceCount > 0),
        "errorCode" to visionError,
    )

    private fun resetEvidence() {
        indexedCount = 0
        lastFaceCount = 0
        visionError = null
    }

    fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "getVisionHealthSnapshot" -> result.success(getVisionHealthSnapshot())
            "getOcrCount" -> {
                if (disposed.get()) {
                    result.success(null)
                } else {
                    try {
                        indexDbExecutor.execute {
                            postResult(result, runCatching { withStorageReadAccess { searchIndexDb.ocrCount() } }.getOrNull())
                        }
                    } catch (_: java.util.concurrent.RejectedExecutionException) {
                        result.success(null)
                    }
                }
            }
            "analyzeOcrBatch" -> handleOcrBatch(call, result)
            "analyzeBatch" -> handleAnalyzeBatch(call, result)
            "pauseAnalysis" -> {
                userPaused.set(true)
                result.success(mapOf("ok" to true))
            }
            "resumeAnalysis" -> {
                userPaused.set(false)
                result.success(mapOf("ok" to true))
            }
            "syncSearchIndex" -> handleSyncSearchIndex(call, result)
            "querySearchIndex" -> handleQuerySearchIndex(call, result)
            else -> result.notImplemented()
        }
    }

    fun onHostResumed() {
        hostPaused.set(false)
    }

    fun onHostPaused() {
        hostPaused.set(true)
    }

    fun clearSearchIndex() {
        if (disposed.get()) return
        try {
            visionExecutor.execute { resetEvidence() }
        } catch (_: java.util.concurrent.RejectedExecutionException) {
        }
        try {
            indexDbExecutor.execute {
                try {
                    searchIndexDb.clearAll()
                } catch (_: Throwable) {
                }
            }
        } catch (_: java.util.concurrent.RejectedExecutionException) {
        }
    }

    fun dispose() {
        if (!disposed.compareAndSet(false, true)) return
        userPaused.set(true)
        hostPaused.set(true)
        synchronized(ocrIdleLock) {
            mainHandler.removeCallbacksAndMessages(null)
            idleActions.clear()
        }
        try {
            visionExecutor.execute {
                if (ocrDelegate.isInitialized()) ocrDelegate.value.close()
                try { imageLabeler?.close() } catch (_: Throwable) {}
                try { faceDetector?.close() } catch (_: Throwable) {}
                imageLabeler = null
                faceDetector = null
            }
        } catch (_: java.util.concurrent.RejectedExecutionException) {
        }
        visionExecutor.shutdown()
        try {
            indexDbExecutor.execute {
                try { if (searchIndexDelegate.isInitialized()) searchIndexDb.close() } catch (_: Throwable) {}
            }
        } catch (_: java.util.concurrent.RejectedExecutionException) {
        }
        indexDbExecutor.shutdown()
    }

    private fun isPausedOrStopped(): Boolean =
        disposed.get() || userPaused.get() || hostPaused.get()

    private fun <T> withStorageReadAccess(block: () -> T): T {
        val gate = storageGate ?: return block()
        return gate.withSharedAccess(block)
    }

    private fun handleOcrBatch(call: MethodCall, result: MethodChannel.Result) {
        val items = call.argument<List<*>>("items").orEmpty().take(MAX_BATCH_SIZE)
        if (disposed.get()) {
            result.success(mapOf("results" to emptyList<Any>(), "ocrSupported" to false))
            return
        }
        try {
            visionExecutor.execute {
                val results = items.mapNotNull { item ->
                    val map = item as? Map<*, *> ?: return@mapNotNull null
                    val id = (map["photoId"] as? String)?.trim()?.takeIf { it.isNotEmpty() } ?: return@mapNotNull null
                    try {
                        if (isPausedOrStopped()) {
                            mapOf("photoId" to id, "skipped" to true)
                        } else {
                            ocrDelegate.value.analyze(id, map["path"] as? String ?: "", map["sha256"] as? String ?: "")
                        }
                    } catch (_: Throwable) {
                        mapOf("photoId" to id, "skipped" to true, "ocrSupported" to false)
                    }
                }
                postResult(result, mapOf("results" to results, "ocrSupported" to results.none { it["ocrSupported"] == false }))
            }
        } catch (_: java.util.concurrent.RejectedExecutionException) {
            result.success(mapOf("results" to emptyList<Any>(), "ocrSupported" to false))
        }
    }

    private fun handleAnalyzeBatch(call: MethodCall, result: MethodChannel.Result) {
        val rawItems = call.argument<List<*>>("items") ?: emptyList<Any?>()
        val parsed = ArrayList<AnalyzeItemInput>(minOf(rawItems.size, MAX_BATCH_SIZE))
        for (raw in rawItems) {
            if (parsed.size >= MAX_BATCH_SIZE) break
            val map = raw as? Map<*, *> ?: continue
            val photoId = map["photoId"]?.toString()?.trim() ?: ""
            val path = map["path"]?.toString()?.trim() ?: ""
            if (photoId.isEmpty() || path.isEmpty()) continue
            val isAnimated = map["isAnimated"] == true
            parsed.add(AnalyzeItemInput(photoId = photoId, path = path, isAnimated = isAnimated))
        }

        if (parsed.isEmpty()) {
            result.success(
                mapOf(
                    "results" to emptyList<Any>(),
                    "supported" to mlKitSupported,
                ),
            )
            return
        }

        if (disposed.get()) {
            result.success(
                mapOf(
                    "results" to parsed.map { skippedPayload(it.photoId) },
                    "supported" to mlKitSupported,
                ),
            )
            return
        }

        val restart = call.argument<Boolean>("restartAnalysis") == true
        try {
            visionExecutor.execute {
                val payload = try {
                    if (restart) {
                        resetEvidence()
                        if (!mlKitSupported) {
                            runCatching { imageLabeler?.close() }
                            runCatching { faceDetector?.close() }
                            mlKitInitAttempted = false
                        }
                    }
                    analyzeBatchOnWorker(parsed)
                } catch (error: Throwable) {
                    visionError = "batch"
                    ErrorClassifier.DiagnosticRing.record(
                        "vision_index",
                        "analyze_batch",
                        ErrorClassifier.classify(error, ErrorClassifier.CODE_IO_ERROR),
                    )
                    mapOf(
                        "results" to parsed.map { skippedPayload(it.photoId) },
                        "supported" to false,
                    )
                }
                postResult(result, payload)
            }
        } catch (_: java.util.concurrent.RejectedExecutionException) {
            result.success(
                mapOf(
                    "results" to parsed.map { skippedPayload(it.photoId) },
                    "supported" to false,
                ),
            )
        }
    }

    private fun analyzeBatchOnWorker(items: List<AnalyzeItemInput>): Map<String, Any> {
        ensureDetectorsInitialized()
        if (!mlKitSupported) {
            return mapOf(
                "results" to items.map { skippedPayload(it.photoId) },
                "supported" to false,
            )
        }

        val results = ArrayList<Map<String, Any>>(items.size)
        for ((index, item) in items.withIndex()) {
            if (isPausedOrStopped() || storageGate?.isExclusiveActive == true || isBatteryTooLowForInference()) {
                if (visionError == null) visionError = "paused"
                results.add(skippedPayload(item.photoId))
                continue
            }

            if (!VisionLabelMapper.isAllowedVisionPath(item.path)) {
                visionError = "path"
                results.add(failedItem(item.photoId))
                continue
            }

            val analyzed = analyzeSinglePhoto(item)
            results.add(analyzed)

            if (index + 1 < items.size) {
                throttleBetweenPhotos()
            }
        }

        return mapOf(
            "results" to results,
            "supported" to mlKitSupported,
        )
    }

    private fun ensureDetectorsInitialized() {
        if (mlKitInitAttempted) return
        mlKitInitAttempted = true
        try {
            val labelerOptions = ImageLabelerOptions.Builder()
                .setConfidenceThreshold(VisionLabelMapper.DEFAULT_CONFIDENCE_THRESHOLD)
                .build()
            val faceOptions = FaceDetectorOptions.Builder()
                .setPerformanceMode(FaceDetectorOptions.PERFORMANCE_MODE_FAST)
                .setLandmarkMode(FaceDetectorOptions.LANDMARK_MODE_NONE)
                .setContourMode(FaceDetectorOptions.CONTOUR_MODE_NONE)
                .setClassificationMode(FaceDetectorOptions.CLASSIFICATION_MODE_NONE)
                .setMinFaceSize(0.08f)
                .build()
            imageLabeler = ImageLabeling.getClient(labelerOptions)
            faceDetector = FaceDetection.getClient(faceOptions)
            mlKitSupported = true
        } catch (error: Throwable) {
            visionError = "init"
            mlKitSupported = false
            runCatching { imageLabeler?.close() }
            imageLabeler = null
            faceDetector = null
            ErrorClassifier.DiagnosticRing.record(
                "vision_index",
                "mlkit_init",
                ErrorClassifier.classify(error, ErrorClassifier.CODE_DECODE_FAILED),
            )
        }
    }

    private fun analyzeSinglePhoto(item: AnalyzeItemInput): Map<String, Any> {
        val labeler = imageLabeler
        val detector = faceDetector
        if (labeler == null || detector == null) {
            return skippedPayload(item.photoId)
        }

        val decoded = try {
            decodeSampledBitmapForVision(item.path)
        } catch (_: StorageFrozenException) {
            visionError = "paused"
            return skippedPayload(item.photoId)
        } ?: run {
            visionError = "decode"
            return failedItem(item.photoId)
        }
        val bitmap = decoded.bitmap
        val bitmapRefs = java.util.concurrent.atomic.AtomicInteger(1)
        fun releaseBitmapRef() {
            if (bitmapRefs.decrementAndGet() == 0) {
                try {
                    if (!bitmap.isRecycled) {
                        bitmap.recycle()
                    }
                } catch (_: Throwable) {
                }
            }
        }
        try {
            val inputImage = InputImage.fromBitmap(bitmap, decoded.rotationDegrees)
            val rawLabels = try {
                val labelTask = labeler.process(inputImage)
                bitmapRefs.incrementAndGet()
                labelTask.addOnCompleteListener(java.util.concurrent.Executor { it.run() }) {
                    releaseBitmapRef()
                }
                val labels = Tasks.await(labelTask, MLKIT_TASK_TIMEOUT_SEC, TimeUnit.SECONDS)
                labels.map { VisionLabelMapper.RawLabel(text = it.text, confidence = it.confidence) }
            } catch (error: Throwable) {
                visionError = "label"
                if (isFatalMlKitUnavailableError(error)) {
                    mlKitSupported = false
                    return skippedPayload(item.photoId)
                }
                return failedItem(item.photoId)
            }

            val faces = try {
                val faceTask = detector.process(inputImage)
                bitmapRefs.incrementAndGet()
                faceTask.addOnCompleteListener(java.util.concurrent.Executor { it.run() }) {
                    releaseBitmapRef()
                }
                Tasks.await(faceTask, MLKIT_TASK_TIMEOUT_SEC, TimeUnit.SECONDS)
            } catch (error: Throwable) {
                visionError = "face"
                if (isFatalMlKitUnavailableError(error)) {
                    mlKitSupported = false
                    return skippedPayload(item.photoId)
                }
                return failedItem(item.photoId)
            }
            val faceCount = faces.size
            val uprightWidth = if (decoded.rotationDegrees == 90 || decoded.rotationDegrees == 270) {
                bitmap.height
            } else {
                bitmap.width
            }
            val uprightHeight = if (decoded.rotationDegrees == 90 || decoded.rotationDegrees == 270) {
                bitmap.width
            } else {
                bitmap.height
            }
            val faceFocus = VisionLabelMapper.computeFaceFocusAnchor(
                boxes = faces.map { face ->
                    val b = face.boundingBox
                    VisionLabelMapper.FaceBox(b.left, b.top, b.right, b.bottom)
                },
                imageWidth = uprightWidth,
                imageHeight = uprightHeight,
            )

            val autoTags = VisionLabelMapper.mapLabelsToClusterTags(
                labels = rawLabels,
                faceCount = faceCount,
                confidenceThreshold = VisionLabelMapper.DEFAULT_CONFIDENCE_THRESHOLD,
            )
            val resultMap = linkedMapOf<String, Any>(
                "photoId" to item.photoId,
                "autoTags" to autoTags,
                "fineTags" to VisionLabelMapper.mapLabelsToFineKeywords(rawLabels),
                "faceCount" to faceCount,
                "skipped" to false,
            )
            if (faceFocus != null) {
                resultMap["focusX"] = faceFocus.focusX
                resultMap["focusY"] = faceFocus.focusY
            }
            if (faceCount > 0) lastFaceCount = faceCount
            indexedCount++
            return resultMap
        } catch (error: Throwable) {
            visionError = "inference"
            if (isFatalMlKitUnavailableError(error)) {
                mlKitSupported = false
                return skippedPayload(item.photoId)
            }
            return failedItem(item.photoId)
        } finally {
            releaseBitmapRef()
        }
    }

    private fun isFatalMlKitUnavailableError(error: Throwable): Boolean {
        var cur: Throwable? = error
        while (cur != null) {
            if (cur is UnsatisfiedLinkError || cur is NoClassDefFoundError || cur is ClassNotFoundException) {
                return true
            }
            cur = cur.cause
        }
        return false
    }

    /**
     * 安全下采样解码（最大边 <= 480px，`RGB_565`），动态图天然仅解首帧。
     * 同时兼容：
     * 1. `content://` 手机相册 URI（供「扫描今日拍摄」零拷贝离线识图）；
     * 2. `assets/` Flutter 示例资源；
     * 3. 本地公开文件路径（对应用私有目录进行 `canonicalFile` 二次校验，严禁触碰暗室目录）。
     */
    private fun decodeSampledBitmapForVision(path: String): DecodedVisionBitmap? {
        return try {
            when {
                VisionLabelMapper.isContentUri(path) -> {
                    val uri = Uri.parse(path)
                    decodeSampledBitmapFromOpener { appContext.contentResolver.openInputStream(uri) }
                }
                VisionLabelMapper.isFlutterAssetPath(path) -> {
                    val lookupKey = FlutterInjector.instance().flutterLoader().getLookupKeyForAsset(path)
                    decodeSampledBitmapFromOpener { appContext.assets.open(lookupKey) }
                }
                else -> withStorageReadAccess {
                    val safeFile = resolveSafeLocalFile(path) ?: return@withStorageReadAccess null
                    decodeSampledBitmapFromOpener { FileInputStream(safeFile) }
                }
            }
        } catch (frozen: StorageFrozenException) {
            throw frozen
        } catch (_: Throwable) {
            null
        }
    }

    private fun decodeSampledBitmapFromOpener(openStream: () -> InputStream?): DecodedVisionBitmap? {
        // 第一趟仅读宽高尺寸
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        openStream()?.use { stream ->
            BitmapFactory.decodeStream(stream, null, bounds)
        } ?: return null

        if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return null

        var inSampleSize = 1
        val maxDim = maxOf(bounds.outWidth, bounds.outHeight)
        while (maxDim / (inSampleSize * 2) >= MAX_DECODE_EDGE) {
            inSampleSize *= 2
        }

        // 第二趟按 RGB_565 下采样解码（GIF/WebP/APNG/MotionPhoto 仅解静态首帧）
        val decodeOpts = BitmapFactory.Options().apply {
            this.inSampleSize = inSampleSize
            inPreferredConfig = Bitmap.Config.RGB_565
        }
        val bitmap = openStream()?.use { stream ->
            BitmapFactory.decodeStream(stream, null, decodeOpts)
        } ?: return null

        // 读取 EXIF 旋转角并交给 InputImage，避免额外创建旋转 Bitmap 拷贝
        val rotationDegrees = try {
            openStream()?.use { stream ->
                exifOrientationToDegrees(
                    ExifInterface(stream).getAttributeInt(
                        ExifInterface.TAG_ORIENTATION,
                        ExifInterface.ORIENTATION_NORMAL,
                    ),
                )
            } ?: 0
        } catch (_: Throwable) {
            0
        }

        return DecodedVisionBitmap(bitmap = bitmap, rotationDegrees = rotationDegrees)
    }

    private fun resolveSafeLocalFile(path: String): File? {
        return try {
            val file = File(path).canonicalFile
            if (!file.isFile || !file.canRead() || file.length() <= 0L) return null
            val canonicalPath = file.absolutePath.replace('\\', '/')
            if (!VisionLabelMapper.isAllowedVisionPath(canonicalPath)) return null

            // 如果文件位于本应用私有数据目录内，则仅放行公开图片目录（user_photos/、thumb_cache/、cache/），绝不放行暗室
            val appDataDir = appContext.filesDir.parentFile?.canonicalPath?.replace('\\', '/')
            if (appDataDir != null && canonicalPath.startsWith("$appDataDir/")) {
                val allowedPublicPhotos = File(appContext.filesDir, "user_photos").canonicalPath.replace('\\', '/')
                val allowedCacheDir = appContext.cacheDir.canonicalPath.replace('\\', '/')
                val inPublicPhotos = canonicalPath.startsWith("$allowedPublicPhotos/")
                val inCache = canonicalPath.startsWith("$allowedCacheDir/")
                if (!inPublicPhotos && !inCache) {
                    return null
                }
            }
            file
        } catch (_: Throwable) {
            null
        }
    }

    private fun exifOrientationToDegrees(orientation: Int): Int = when (orientation) {
        ExifInterface.ORIENTATION_ROTATE_90, ExifInterface.ORIENTATION_TRANSPOSE -> 90
        ExifInterface.ORIENTATION_ROTATE_180 -> 180
        ExifInterface.ORIENTATION_ROTATE_270, ExifInterface.ORIENTATION_TRANSVERSE -> 270
        else -> 0
    }

    private fun isBatteryTooLowForInference(): Boolean {
        return try {
            val statusIntent = appContext.registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
                ?: return false
            val level = statusIntent.getIntExtra(BatteryManager.EXTRA_LEVEL, -1)
            val scale = statusIntent.getIntExtra(BatteryManager.EXTRA_SCALE, -1)
            val status = statusIntent.getIntExtra(BatteryManager.EXTRA_STATUS, -1)
            val isCharging = status == BatteryManager.BATTERY_STATUS_CHARGING ||
                status == BatteryManager.BATTERY_STATUS_FULL
            if (isCharging || level < 0 || scale <= 0) return false
            val pct = (level * 100) / scale
            pct < LOW_BATTERY_THRESHOLD_PCT
        } catch (_: Throwable) {
            false
        }
    }

    private fun throttleBetweenPhotos() {
        var remaining = THROTTLE_MS
        while (remaining > 0L && !isPausedOrStopped()) {
            val step = minOf(remaining, 20L)
            try {
                Thread.sleep(step)
            } catch (_: InterruptedException) {
                return
            }
            remaining -= step
        }
    }

    // An unreadable item must not suspend every later batch like a lifecycle pause.
    private fun failedItem(photoId: String) = skippedPayload(photoId) + ("itemError" to true)

    private fun skippedPayload(photoId: String): Map<String, Any> = mapOf(
        "photoId" to photoId,
        "autoTags" to emptyList<String>(),
        "faceCount" to 0,
        "skipped" to true,
    )

    private fun handleSyncSearchIndex(call: MethodCall, result: MethodChannel.Result) {
        val rawUpserts = call.argument<List<*>>("upserts") ?: emptyList<Any?>()
        val rawRemovals = call.argument<List<*>>("removePhotoIds") ?: emptyList<Any?>()
        val rebuildAll = call.argument<Boolean>("rebuildAll") ?: false

        val upserts = ArrayList<SearchIndexTokenizer.SearchDocumentInput>(rawUpserts.size)
        for (raw in rawUpserts) {
            val map = raw as? Map<*, *> ?: continue
            val photoId = map["photoId"]?.toString()?.trim() ?: ""
            val albumId = map["albumId"]?.toString()?.trim() ?: ""
            if (photoId.isEmpty() || albumId.isEmpty()) continue
            upserts.add(
                SearchIndexTokenizer.SearchDocumentInput(
                    photoId = photoId,
                    albumId = albumId,
                    dateLabel = map["dateLabel"]?.toString() ?: "",
                    takenAtMs = (map["takenAtMs"] as? Number)?.toLong() ?: 0L,
                    caption = map["caption"]?.toString() ?: "",
                    location = map["location"]?.toString() ?: "",
                    weatherTag = map["weatherTag"]?.toString() ?: "",
                    whispersText = map["whispersText"]?.toString() ?: "",
                    autoTagsText = map["autoTagsText"]?.toString() ?: "",
                    faceCount = (map["faceCount"] as? Number)?.toInt() ?: 0,
                    sha256 = map["sha256"]?.toString() ?: "",
                    dHash = map["dHash"]?.toString() ?: "",
                    hasWhisper = map["hasWhisper"] == true,
                    hasVoice = map["hasVoice"] == true,
                    isMutualHeart = map["isMutualHeart"] == true,
                    isMotion = map["isMotion"] == true,
                    fineLabels = (map["fineTags"] as? List<*>)?.filterIsInstance<String>()
                        ?.take(128)?.joinToString(" ") { it.take(32) }.orEmpty(),
                    customTags = (map["customTags"] as? List<*>)?.filterIsInstance<String>()
                        ?.take(12)?.joinToString(" ") { it.trim().take(128) }.orEmpty(),
                    resolvedCity = map["resolvedCity"]?.toString()?.trim() ?: "",
                ),
            )
        }
        val removeIds = rawRemovals.mapNotNull { it?.toString()?.trim()?.takeIf { s -> s.isNotEmpty() } }

        if (disposed.get()) {
            result.success(mapOf("ok" to false, "indexedCount" to 0, "engine" to "plain"))
            return
        }

        try {
            indexDbExecutor.execute {
                val payload = try {
                    val res = withStorageReadAccess {
                        searchIndexDb.syncSearchIndex(upserts, removeIds, rebuildAll)
                    }
                    mapOf(
                        "ok" to res.ok,
                        "indexedCount" to res.indexedCount,
                        "engine" to res.engine.wireName,
                    )
                } catch (error: Throwable) {
                    ErrorClassifier.DiagnosticRing.record(
                        "vision_index",
                        "sync_search_index",
                        ErrorClassifier.classify(error, ErrorClassifier.CODE_IO_ERROR),
                    )
                    mapOf(
                        "ok" to false,
                        "indexedCount" to 0,
                        "engine" to "plain",
                    )
                }
                postResult(result, payload)
            }
        } catch (_: java.util.concurrent.RejectedExecutionException) {
            result.success(mapOf("ok" to false, "indexedCount" to 0, "engine" to "plain"))
        }
    }

    private fun handleQuerySearchIndex(call: MethodCall, result: MethodChannel.Result) {
        val query = call.argument<String>("query") ?: ""
        val limit = (call.argument<Number>("limit")?.toInt() ?: 60).coerceIn(1, 200)
        val rawFacets = call.argument<Map<*, *>>("facets")
        val facets = SearchIndexTokenizer.SearchFacetFilter(
            hasWhisper = (rawFacets?.get("hasWhisper") ?: call.argument<Boolean>("hasWhisper")) == true,
            hasVoice = (rawFacets?.get("hasVoice") ?: call.argument<Boolean>("hasVoice")) == true,
            isMutualHeart = (rawFacets?.get("isMutualHeart") ?: call.argument<Boolean>("isMutualHeart")) == true,
            isMotion = (rawFacets?.get("isMotion") ?: call.argument<Boolean>("isMotion")) == true,
            city = (rawFacets?.get("city") ?: call.argument<String>("city"))?.toString()?.trim(),
        )

        if (disposed.get() || (query.isBlank() && facets.isEmpty)) {
            result.success(mapOf("matches" to emptyList<Any>(), "engine" to "plain"))
            return
        }

        try {
            indexDbExecutor.execute {
                val payload = try {
                    val res = withStorageReadAccess {
                        searchIndexDb.querySearchIndex(query, limit, facets)
                    }
                    mapOf(
                        "matches" to res.matches.map {
                            mapOf(
                                "photoId" to it.photoId,
                                "albumId" to it.albumId,
                                "matchedField" to it.matchedField,
                                "ocrMatchedTermIndexes" to it.ocrMatchedTermIndexes,
                                "indexedSha256" to it.indexedSha256,
                            )
                        },
                        "engine" to res.engine.wireName,
                    )
                } catch (error: Throwable) {
                    ErrorClassifier.DiagnosticRing.record(
                        "vision_index",
                        "query_search_index",
                        ErrorClassifier.classify(error, ErrorClassifier.CODE_IO_ERROR),
                    )
                    mapOf(
                        "matches" to emptyList<Any>(),
                        "engine" to "plain",
                    )
                }
                postResult(result, payload)
            }
        } catch (_: java.util.concurrent.RejectedExecutionException) {
            result.success(mapOf("matches" to emptyList<Any>(), "engine" to "plain"))
        }
    }

    private fun postResult(result: MethodChannel.Result, value: Any?) {
        // Replies belong to the caller, not to the cancellable idle handler.
        activity.runOnUiThread {
            runCatching {
                if (disposed.get()) result.error("cancelled", "Vision controller disposed", null)
                else result.success(value)
            }
        }
    }
}
