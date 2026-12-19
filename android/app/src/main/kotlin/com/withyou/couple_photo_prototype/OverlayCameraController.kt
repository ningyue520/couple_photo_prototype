package com.withyou.couple_photo_prototype

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Matrix
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.system.Os
import android.view.OrientationEventListener
import android.view.Surface
import androidx.camera.core.Camera
import androidx.camera.core.CameraSelector
import androidx.camera.core.FocusMeteringAction
import androidx.camera.core.ImageCapture
import androidx.camera.core.ImageCaptureException
import androidx.camera.core.Preview
import androidx.camera.core.SurfaceOrientedMeteringPointFactory
import androidx.camera.core.resolutionselector.AspectRatioStrategy
import androidx.camera.core.resolutionselector.ResolutionSelector
import androidx.camera.lifecycle.ProcessCameraProvider
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import androidx.exifinterface.media.ExifInterface
import androidx.fragment.app.FragmentActivity
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.view.TextureRegistry
import java.io.BufferedInputStream
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.security.MessageDigest
import java.util.UUID
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.math.roundToInt

/**
 * 相机变焦与曝光补偿安全钳制纯函数数学层（零 Android 依赖，支持 JVM 单测）。
 */
object OverlayCameraMath {
    fun clampZoomRatio(requested: Float, minZoom: Float, maxZoom: Float): Float {
        val safeMin = if (minZoom.isFinite() && minZoom > 0f) minZoom else 1f
        val safeMax = if (maxZoom.isFinite() && maxZoom >= safeMin) maxZoom else safeMin
        if (!requested.isFinite() || requested <= 0f) return safeMin
        return requested.coerceIn(safeMin, safeMax)
    }

    fun clampExposureIndex(requestedIndex: Int, minIndex: Int, maxIndex: Int): Int {
        val lo = minOf(minIndex, maxIndex)
        val hi = maxOf(minIndex, maxIndex)
        return requestedIndex.coerceIn(lo, hi)
    }

    fun evToExposureIndex(ev: Double, step: Double, minIndex: Int, maxIndex: Int): Int {
        val lo = minOf(minIndex, maxIndex)
        val hi = maxOf(minIndex, maxIndex)
        if (!ev.isFinite() || !step.isFinite() || step <= 0.0) {
            return 0.coerceIn(lo, hi)
        }
        val rawIndex = (ev / step).roundToInt()
        return rawIndex.coerceIn(lo, hi)
    }

    fun exposureIndexToEv(index: Int, step: Double): Double {
        if (!step.isFinite() || step <= 0.0) return 0.0
        return kotlin.math.round(index.toDouble() * step * 1000.0) / 1000.0
    }
}

/**
 * 「跨时空同框」CameraX 1.4.2 原生叠影相机与合成通道控制器。
 *
 * - 通道：`couple_photo_prototype/camera` + `couple_photo_prototype/camera_events`
 * - Preview.SurfaceProvider -> Flutter TextureRegistry.SurfaceTextureEntry 零拷贝直出纹理
 * - 监听 `setTransformationInfoListener` 实时推送旋转角与前摄镜像，杜绝横倒/拉伸
 * - `onHostPaused()` 自动 `unbindAll()` 释放硬件防发热；退出自动清理 `cacheDir/camera_cache/`
 */
class OverlayCameraController(
    private val activity: FragmentActivity,
    private val storageGate: StorageMaintenanceGate,
) {
    companion object {
        const val METHOD_CHANNEL = "couple_photo_prototype/camera"
        const val EVENT_CHANNEL = "couple_photo_prototype/camera_events"
        const val REQUEST_CAMERA_PERMISSION = 7612

        private const val PREFS_NAME = "withyou_camera_prefs"
        private const val KEY_PERMISSION_REQUESTED = "camera_permission_requested"
        private const val SPACE_SAVER_TRIGGER_EDGE = 4096
        private const val SPACE_SAVER_TARGET_EDGE = 3840
        private const val COPY_BUFFER_SIZE = 32 * 1024
        private const val SPACE_SAFETY_MARGIN_BYTES = 24L * 1024L * 1024L

        private val PRESERVED_EXIF_TAGS = listOf(
            ExifInterface.TAG_DATETIME_ORIGINAL,
            ExifInterface.TAG_DATETIME_DIGITIZED,
            ExifInterface.TAG_DATETIME,
            ExifInterface.TAG_OFFSET_TIME_ORIGINAL,
            ExifInterface.TAG_OFFSET_TIME,
            ExifInterface.TAG_MAKE,
            ExifInterface.TAG_MODEL,
            ExifInterface.TAG_FOCAL_LENGTH_IN_35MM_FILM,
            ExifInterface.TAG_FOCAL_LENGTH,
            ExifInterface.TAG_F_NUMBER,
            ExifInterface.TAG_EXPOSURE_TIME,
            ExifInterface.TAG_PHOTOGRAPHIC_SENSITIVITY,
        )

        private val ioExecutor = Executors.newSingleThreadExecutor()
        private val composeExecutor = Executors.newSingleThreadExecutor()
        private val mainHandler = Handler(Looper.getMainLooper())
    }

    private var textureRegistry: TextureRegistry? = null
    @Volatile
    private var eventSink: EventChannel.EventSink? = null
    private var pendingPermissionResult: MethodChannel.Result? = null

    private var cameraProvider: ProcessCameraProvider? = null
    private var activeCamera: Camera? = null
    @Volatile
    private var activeImageCapture: ImageCapture? = null
    private var activeSurfaceProducer: TextureRegistry.SurfaceProducer? = null
    private var activeTextureEntry: TextureRegistry.SurfaceTextureEntry? = null
    private var activeSurface: Surface? = null
    private var orientationEventListener: OrientationEventListener? = null
    private var activeLensFacing: String = "back"
    private var activeAspectRatio: String = "4_3"
    private var activeFlashMode: Int = ImageCapture.FLASH_MODE_OFF
    private var lastBufferWidth: Int = 1200
    private var lastBufferHeight: Int = 1600
    private var lastRotationDegrees: Int = 0
    private var lastSensorOrientation: Int = 90
    private var activeHandlesCropAndRotation: Boolean = true

    private val captureInFlight = AtomicBoolean(false)
    private val cameraSessionGeneration = java.util.concurrent.atomic.AtomicLong(0L)
    @Volatile
    private var disposed = false

    fun attachTextureRegistry(registry: TextureRegistry) {
        textureRegistry = registry
    }

    fun setEventSink(sink: EventChannel.EventSink?) {
        eventSink = sink
    }

    fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        if (disposed) {
            result.error("disposed", "OverlayCameraController is disposed.", null)
            return
        }
        when (call.method) {
            "checkPermission" -> result.success(permissionPayload())
            "requestPermission" -> handleRequestPermission(result)
            "openCamera" -> {
                val lens = normalizeLensFacing(call.argument<String>("lensFacing"))
                val aspect = normalizeAspectRatio(call.argument<String>("aspectRatio"))
                handleOpenOrSwitchCamera(lens, aspect, result)
            }
            "switchLens" -> {
                val lens = normalizeLensFacing(call.argument<String>("lensFacing"))
                handleOpenOrSwitchCamera(lens, activeAspectRatio, result)
            }
            "setFlashMode" -> {
                val mode = call.argument<String>("mode")?.trim()?.lowercase() ?: "off"
                activeFlashMode = when (mode) {
                    "auto" -> ImageCapture.FLASH_MODE_AUTO
                    "on" -> ImageCapture.FLASH_MODE_ON
                    else -> ImageCapture.FLASH_MODE_OFF
                }
                val capture = activeImageCapture
                if (capture != null) {
                    capture.flashMode = activeFlashMode
                    result.success(mapOf("ok" to true))
                } else {
                    result.success(mapOf("ok" to false))
                }
            }
            "setZoom", "setZoomRatio" -> {
                val ratio = (call.argument<Number>("ratio") ?: call.argument<Number>("zoomRatio"))?.toFloat()
                val camera = activeCamera
                if (camera == null || ratio == null || !ratio.isFinite()) {
                    result.success(
                        mapOf(
                            "ok" to false,
                            "zoomRatio" to 1.0,
                            "minZoom" to 1.0,
                            "maxZoom" to 1.0,
                        ),
                    )
                    return
                }
                val zoomState = camera.cameraInfo.zoomState.value
                val minZ = zoomState?.minZoomRatio ?: 1f
                val maxZ = (zoomState?.maxZoomRatio ?: 1f).coerceAtLeast(minZ)
                val clamped = OverlayCameraMath.clampZoomRatio(ratio, minZ, maxZ)
                try {
                    camera.cameraControl.setZoomRatio(clamped)
                    result.success(
                        mapOf(
                            "ok" to true,
                            "zoomRatio" to clamped.toDouble(),
                            "minZoom" to minZ.toDouble(),
                            "maxZoom" to maxZ.toDouble(),
                        ),
                    )
                } catch (_: Exception) {
                    result.success(
                        mapOf(
                            "ok" to false,
                            "zoomRatio" to (zoomState?.zoomRatio ?: 1f).toDouble(),
                            "minZoom" to minZ.toDouble(),
                            "maxZoom" to maxZ.toDouble(),
                        ),
                    )
                }
            }
            "setExposureCompensation" -> {
                val camera = activeCamera
                if (camera == null) {
                    result.success(
                        mapOf(
                            "ok" to false,
                            "index" to 0,
                            "ev" to 0.0,
                            "minIndex" to 0,
                            "maxIndex" to 0,
                            "step" to 0.0,
                            "minEv" to 0.0,
                            "maxEv" to 0.0,
                        ),
                    )
                    return
                }
                val expState = camera.cameraInfo.exposureState
                val range = expState.exposureCompensationRange
                val minIdx = range.lower
                val maxIdx = range.upper
                val step = expState.exposureCompensationStep.toDouble()
                val minEv = OverlayCameraMath.exposureIndexToEv(minIdx, step)
                val maxEv = OverlayCameraMath.exposureIndexToEv(maxIdx, step)
                if (!expState.isExposureCompensationSupported) {
                    result.success(
                        mapOf(
                            "ok" to false,
                            "index" to 0,
                            "ev" to 0.0,
                            "minIndex" to minIdx,
                            "maxIndex" to maxIdx,
                            "step" to step,
                            "minEv" to minEv,
                            "maxEv" to maxEv,
                        ),
                    )
                    return
                }
                val explicitIndex = call.argument<Number>("index")?.toInt()
                val explicitEv = call.argument<Number>("ev")?.toDouble()
                if (explicitIndex == null && (explicitEv == null || !explicitEv.isFinite())) {
                    result.success(
                        mapOf(
                            "ok" to false,
                            "index" to expState.exposureCompensationIndex,
                            "ev" to OverlayCameraMath.exposureIndexToEv(expState.exposureCompensationIndex, step),
                            "minIndex" to minIdx,
                            "maxIndex" to maxIdx,
                            "step" to step,
                            "minEv" to minEv,
                            "maxEv" to maxEv,
                        ),
                    )
                    return
                }
                val targetIndex = if (explicitIndex != null) {
                    OverlayCameraMath.clampExposureIndex(explicitIndex, minIdx, maxIdx)
                } else {
                    OverlayCameraMath.evToExposureIndex(explicitEv!!, step, minIdx, maxIdx)
                }
                try {
                    camera.cameraControl.setExposureCompensationIndex(targetIndex)
                    result.success(
                        mapOf(
                            "ok" to true,
                            "index" to targetIndex,
                            "ev" to OverlayCameraMath.exposureIndexToEv(targetIndex, step),
                            "minIndex" to minIdx,
                            "maxIndex" to maxIdx,
                            "step" to step,
                            "minEv" to minEv,
                            "maxEv" to maxEv,
                        ),
                    )
                } catch (_: Exception) {
                    val curIdx = expState.exposureCompensationIndex
                    result.success(
                        mapOf(
                            "ok" to false,
                            "index" to curIdx,
                            "ev" to OverlayCameraMath.exposureIndexToEv(curIdx, step),
                            "minIndex" to minIdx,
                            "maxIndex" to maxIdx,
                            "step" to step,
                            "minEv" to minEv,
                            "maxEv" to maxEv,
                        ),
                    )
                }
            }
            "getCameraCapabilities" -> {
                val camera = activeCamera
                if (camera == null) {
                    result.success(
                        mapOf(
                            "ok" to false,
                            "minZoom" to 1.0,
                            "maxZoom" to 1.0,
                            "zoomRatio" to 1.0,
                            "exposureSupported" to false,
                            "minExposureIndex" to 0,
                            "maxExposureIndex" to 0,
                            "exposureIndex" to 0,
                            "exposureStep" to 0.0,
                            "minEv" to 0.0,
                            "maxEv" to 0.0,
                            "ev" to 0.0,
                            "hasFlash" to false,
                        ),
                    )
                    return
                }
                val zoomState = camera.cameraInfo.zoomState.value
                val minZ = (zoomState?.minZoomRatio ?: 1f).toDouble()
                val maxZ = (zoomState?.maxZoomRatio ?: 1f).toDouble().coerceAtLeast(minZ)
                val curZ = (zoomState?.zoomRatio ?: 1f).toDouble().coerceIn(minZ, maxZ)
                val expState = camera.cameraInfo.exposureState
                val expSupported = expState.isExposureCompensationSupported
                val expRange = expState.exposureCompensationRange
                val minExpIdx = if (expSupported) expRange.lower else 0
                val maxExpIdx = if (expSupported) expRange.upper else 0
                val curExpIdx = if (expSupported) expState.exposureCompensationIndex else 0
                val expStep = if (expSupported) expState.exposureCompensationStep.toDouble() else 0.0
                result.success(
                    mapOf(
                        "ok" to true,
                        "minZoom" to minZ,
                        "maxZoom" to maxZ,
                        "zoomRatio" to curZ,
                        "exposureSupported" to expSupported,
                        "minExposureIndex" to minExpIdx,
                        "maxExposureIndex" to maxExpIdx,
                        "exposureIndex" to curExpIdx,
                        "exposureStep" to expStep,
                        "minEv" to OverlayCameraMath.exposureIndexToEv(minExpIdx, expStep),
                        "maxEv" to OverlayCameraMath.exposureIndexToEv(maxExpIdx, expStep),
                        "ev" to OverlayCameraMath.exposureIndexToEv(curExpIdx, expStep),
                        "hasFlash" to camera.cameraInfo.hasFlashUnit(),
                    ),
                )
            }
            "focusAt" -> {
                val x = call.argument<Number>("x")?.toFloat()
                val y = call.argument<Number>("y")?.toFloat()
                val camera = activeCamera
                if (camera == null || x == null || y == null || !x.isFinite() || !y.isFinite()) {
                    result.success(mapOf("ok" to false))
                    return
                }
                try {
                    val factory = SurfaceOrientedMeteringPointFactory(1f, 1f)
                    val point = factory.createPoint(x.coerceIn(0f, 1f), y.coerceIn(0f, 1f))
                    val action = FocusMeteringAction.Builder(point, FocusMeteringAction.FLAG_AF or FocusMeteringAction.FLAG_AE)
                        .setAutoCancelDuration(3L, TimeUnit.SECONDS)
                        .build()
                    camera.cameraControl.startFocusAndMetering(action)
                    result.success(mapOf("ok" to true))
                } catch (_: Exception) {
                    result.success(mapOf("ok" to false))
                }
            }
            "buildEdgeOutline" -> {
                val sourcePath = call.argument<String>("sourcePath")?.trim().orEmpty()
                val maxEdge = (call.argument<Number>("maxEdge")?.toInt()
                    ?: OverlayComposeMath.DEFAULT_OUTLINE_MAX_EDGE).coerceIn(128, 1024)
                handleBuildEdgeOutline(sourcePath, maxEdge, result)
            }
            "capturePhoto" -> {
                val mirrorHorizontal = call.argument<Boolean>("mirrorHorizontal") ?: false
                val spaceSaver = call.argument<Boolean>("spaceSaver") ?: false
                handleCapturePhoto(mirrorHorizontal, spaceSaver, result)
            }
            "composeRemotePair" -> {
                val leftPath = call.argument<String>("leftPath")?.trim().orEmpty()
                val rightPath = call.argument<String>("rightPath")?.trim().orEmpty()
                val mode = call.argument<String>("mode") ?: OverlayComposeMath.MODE_SPLIT
                val featherWidthRatio = call.argument<Number>("featherWidthRatio")?.toDouble()
                val leftLabel = call.argument<String>("leftLabel")
                val rightLabel = call.argument<String>("rightLabel")
                val saveToLibrary = call.argument<Boolean>("saveToLibrary") ?: true
                handleComposeRemotePair(
                    leftPath = leftPath,
                    rightPath = rightPath,
                    mode = mode,
                    featherWidthRatio = featherWidthRatio,
                    leftLabel = leftLabel,
                    rightLabel = rightLabel,
                    saveToLibrary = saveToLibrary,
                    result = result,
                )
            }
            "closeCamera" -> {
                releaseCamera(clearCache = true)
                result.success(mapOf("ok" to true))
            }
            else -> result.notImplemented()
        }
    }

    fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ): Boolean {
        if (requestCode != REQUEST_CAMERA_PERMISSION) return false
        val pending = pendingPermissionResult ?: return true
        pendingPermissionResult = null
        pending.success(permissionPayload())
        return true
    }

    /** 切后台或锁屏瞬间立刻解绑 CameraX 释放硬件，杜绝后台发热耗电。 */
    fun onHostPaused() {
        cameraSessionGeneration.incrementAndGet()
        disableOrientationListener()
        try {
            cameraProvider?.unbindAll()
        } catch (_: Exception) {
        }
        activeCamera = null
        activeImageCapture = null
    }

    fun dispose() {
        disposed = true
        eventSink = null
        pendingPermissionResult?.let {
            try {
                it.success(mapOf("granted" to false, "permanentlyDenied" to false))
            } catch (_: Exception) {
            }
        }
        pendingPermissionResult = null
        releaseCamera(clearCache = true)
    }

    private fun prefs() = activity.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)

    private fun hasCameraPermission(): Boolean =
        ContextCompat.checkSelfPermission(activity, Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED

    private fun permissionPayload(): Map<String, Boolean> {
        val granted = hasCameraPermission()
        if (granted) {
            return mapOf("granted" to true, "permanentlyDenied" to false)
        }
        val askedBefore = prefs().getBoolean(KEY_PERMISSION_REQUESTED, false)
        val shouldShowRationale = ActivityCompat.shouldShowRequestPermissionRationale(
            activity,
            Manifest.permission.CAMERA,
        )
        return mapOf(
            "granted" to false,
            "permanentlyDenied" to (askedBefore && !shouldShowRationale),
        )
    }

    private fun handleRequestPermission(result: MethodChannel.Result) {
        if (hasCameraPermission()) {
            result.success(mapOf("granted" to true, "permanentlyDenied" to false))
            return
        }
        if (pendingPermissionResult != null) {
            result.success(permissionPayload())
            return
        }
        prefs().edit().putBoolean(KEY_PERMISSION_REQUESTED, true).apply()
        pendingPermissionResult = result
        try {
            ActivityCompat.requestPermissions(
                activity,
                arrayOf(Manifest.permission.CAMERA),
                REQUEST_CAMERA_PERMISSION,
            )
        } catch (_: Exception) {
            pendingPermissionResult = null
            result.success(permissionPayload())
        }
    }

    private fun handleOpenOrSwitchCamera(
        requestedLens: String,
        requestedAspect: String,
        result: MethodChannel.Result,
    ) {
        if (!hasCameraPermission()) {
            result.error(ErrorClassifier.CODE_PERMISSION_DENIED, "Camera permission not granted", null)
            return
        }
        val registry = textureRegistry
        if (registry == null) {
            result.error("camera_unavailable", "Texture registry unavailable", null)
            return
        }
        val openGen = cameraSessionGeneration.incrementAndGet()
        val mainExecutor = ContextCompat.getMainExecutor(activity)
        val providerFuture = try {
            ProcessCameraProvider.getInstance(activity)
        } catch (error: Throwable) {
            val code = ErrorClassifier.classify(error, "camera_unavailable")
            result.error(code, "Camera provider unavailable", null)
            return
        }

        providerFuture.addListener(
            {
                if (disposed ||
                    openGen != cameraSessionGeneration.get() ||
                    activity.isFinishing ||
                    activity.isDestroyed
                ) {
                    result.error("cancelled", "Camera open superseded or host paused", null)
                    return@addListener
                }
                try {
                    val provider = providerFuture.get()
                    cameraProvider = provider

                    val hasBack = try { provider.hasCamera(CameraSelector.DEFAULT_BACK_CAMERA) } catch (_: Exception) { false }
                    val hasFront = try { provider.hasCamera(CameraSelector.DEFAULT_FRONT_CAMERA) } catch (_: Exception) { false }
                    if (!hasBack && !hasFront) {
                        result.error("camera_unavailable", "No camera available on this device", null)
                        return@addListener
                    }

                    val resolvedLens = when {
                        requestedLens == "front" && hasFront -> "front"
                        requestedLens == "back" && hasBack -> "back"
                        hasBack -> "back"
                        else -> "front"
                    }
                    activeLensFacing = resolvedLens
                    activeAspectRatio = requestedAspect

                    val selector = if (resolvedLens == "front") {
                        CameraSelector.DEFAULT_FRONT_CAMERA
                    } else {
                        CameraSelector.DEFAULT_BACK_CAMERA
                    }

                    val aspectStrategy = if (requestedAspect == "16_9") {
                        AspectRatioStrategy.RATIO_16_9_FALLBACK_AUTO_STRATEGY
                    } else {
                        AspectRatioStrategy.RATIO_4_3_FALLBACK_AUTO_STRATEGY
                    }
                    val resolutionSelector = ResolutionSelector.Builder()
                        .setAspectRatioStrategy(aspectStrategy)
                        .build()

                    val displaySurfaceRotation = currentDisplaySurfaceRotation()
                    val displayRotationDeg = surfaceRotationToDegrees(displaySurfaceRotation)

                    val surfaceProducer = activeSurfaceProducer ?: try {
                        registry.createSurfaceProducer().also { activeSurfaceProducer = it }
                    } catch (_: Throwable) {
                        null
                    }
                    val textureEntry = if (surfaceProducer == null) {
                        activeTextureEntry ?: registry.createSurfaceTexture().also { activeTextureEntry = it }
                    } else {
                        null
                    }
                    val textureId = surfaceProducer?.id() ?: textureEntry!!.id()
                    val handlesCropAndRotation = surfaceProducer?.handlesCropAndRotation() ?: true
                    activeHandlesCropAndRotation = handlesCropAndRotation

                    val preview = Preview.Builder()
                        .setResolutionSelector(resolutionSelector)
                        .setTargetRotation(displaySurfaceRotation)
                        .build()
                    val imageCapture = ImageCapture.Builder()
                        .setCaptureMode(ImageCapture.CAPTURE_MODE_MINIMIZE_LATENCY)
                        .setResolutionSelector(resolutionSelector)
                        .setTargetRotation(displaySurfaceRotation)
                        .setFlashMode(activeFlashMode)
                        .build()

                    preview.setSurfaceProvider(mainExecutor) { request ->
                        if (disposed || openGen != cameraSessionGeneration.get()) {
                            request.willNotProvideSurface()
                            return@setSurfaceProvider
                        }
                        val res = request.resolution
                        lastBufferWidth = res.width
                        lastBufferHeight = res.height

                        request.setTransformationInfoListener(mainExecutor) { info ->
                            if (disposed || openGen != cameraSessionGeneration.get()) {
                                return@setTransformationInfoListener
                            }
                            lastRotationDegrees = info.rotationDegrees
                            emitTransformEvent(
                                rotationDegrees = info.rotationDegrees,
                                isFrontMirror = activeLensFacing == "front",
                                bufferWidth = res.width,
                                bufferHeight = res.height,
                                handlesCropAndRotation = activeHandlesCropAndRotation,
                                sensorOrientation = lastSensorOrientation,
                                displayRotation = surfaceRotationToDegrees(currentDisplaySurfaceRotation()),
                                expectedGeneration = openGen,
                            )
                        }

                        if (surfaceProducer != null) {
                            surfaceProducer.setSize(res.width, res.height)
                            val producerSurface = surfaceProducer.surface
                            request.provideSurface(producerSurface, mainExecutor) {
                                // SurfaceProducer 负责自身 Surface 生命周期，勿在此重复 release
                            }
                        } else {
                            val st = textureEntry!!.surfaceTexture()
                            st.setDefaultBufferSize(res.width, res.height)
                            activeSurface?.release()
                            val surface = Surface(st)
                            activeSurface = surface
                            request.provideSurface(surface, mainExecutor) {
                                try {
                                    surface.release()
                                } catch (_: Exception) {
                                }
                                if (activeSurface === surface) {
                                    activeSurface = null
                                }
                            }
                        }
                    }

                    provider.unbindAll()
                    val boundCamera = provider.bindToLifecycle(activity, selector, preview, imageCapture)
                    activeCamera = boundCamera
                    activeImageCapture = imageCapture
                    enableOrientationListener()

                    val resInfo = preview.resolutionInfo
                    val previewWidth = resInfo?.resolution?.width ?: lastBufferWidth
                    val previewHeight = resInfo?.resolution?.height ?: lastBufferHeight
                    val sensorOrientation = boundCamera.cameraInfo.sensorRotationDegrees
                    val rotationDegrees = resInfo?.rotationDegrees ?: sensorOrientation
                    lastBufferWidth = previewWidth
                    lastBufferHeight = previewHeight
                    lastRotationDegrees = rotationDegrees
                    lastSensorOrientation = sensorOrientation

                    val zoomState = boundCamera.cameraInfo.zoomState.value
                    val minZoom = (zoomState?.minZoomRatio ?: 1.0f).toDouble()
                    val maxZoom = (zoomState?.maxZoomRatio ?: 1.0f).toDouble().coerceAtLeast(minZoom)
                    val hasFlash = boundCamera.cameraInfo.hasFlashUnit()

                    emitTransformEvent(
                        rotationDegrees = rotationDegrees,
                        isFrontMirror = resolvedLens == "front",
                        bufferWidth = previewWidth,
                        bufferHeight = previewHeight,
                        handlesCropAndRotation = handlesCropAndRotation,
                        sensorOrientation = sensorOrientation,
                        displayRotation = displayRotationDeg,
                        expectedGeneration = openGen,
                    )

                    result.success(
                        mapOf(
                            "textureId" to textureId,
                            "previewWidth" to previewWidth,
                            "previewHeight" to previewHeight,
                            "rotationDegrees" to rotationDegrees,
                            "handlesCropAndRotation" to handlesCropAndRotation,
                            "sensorOrientation" to sensorOrientation,
                            "displayRotation" to displayRotationDeg,
                            "isFrontMirror" to (resolvedLens == "front"),
                            "hasFront" to hasFront,
                            "hasBack" to hasBack,
                            "hasFlash" to hasFlash,
                            "minZoom" to minZoom,
                            "maxZoom" to maxZoom,
                        ),
                    )
                } catch (error: Throwable) {
                    val code = ErrorClassifier.classify(error, "camera_unavailable")
                    ErrorClassifier.DiagnosticRing.record("overlay_camera", "open", code)
                    result.error(code, "Could not bind camera", null)
                }
            },
            mainExecutor,
        )
    }

    private fun handleBuildEdgeOutline(
        sourcePath: String,
        maxEdge: Int,
        result: MethodChannel.Result,
    ) {
        if (sourcePath.isEmpty()) {
            result.success(mapOf("outlinePath" to null))
            return
        }
        val appContext = activity.applicationContext
        composeExecutor.execute {
            val outlinePath = try {
                OverlayComposeEngine.buildEdgeOutline(appContext, sourcePath, maxEdge)
            } catch (_: Throwable) {
                null
            }
            postResult(result, mapOf("outlinePath" to outlinePath))
        }
    }

    private fun handleCapturePhoto(
        mirrorHorizontal: Boolean,
        spaceSaver: Boolean,
        result: MethodChannel.Result,
    ) {
        if (storageGate.isExclusiveActive) {
            result.success(mapOf("ok" to false, "errorCode" to ErrorClassifier.CODE_RESTORE_IN_PROGRESS))
            return
        }
        val imageCapture = activeImageCapture
        if (imageCapture == null) {
            result.success(mapOf("ok" to false, "errorCode" to "camera_unavailable"))
            return
        }
        if (!captureInFlight.compareAndSet(false, true)) {
            result.success(mapOf("ok" to false, "errorCode" to ErrorClassifier.CODE_BUSY))
            return
        }

        val appContext = activity.applicationContext
        val cacheDir = OverlayComposeEngine.cameraCacheDir(appContext)
        val rawCaptureFile = File(cacheDir, "cam_${UUID.randomUUID()}.part.jpg")
        val outputOptions = ImageCapture.OutputFileOptions.Builder(rawCaptureFile).build()

        try {
            imageCapture.takePicture(
                outputOptions,
                ioExecutor,
                object : ImageCapture.OnImageSavedCallback {
                    override fun onImageSaved(outputFileResults: ImageCapture.OutputFileResults) {
                        val payload = try {
                            commitCapturedPhoto(
                                context = appContext,
                                rawCaptureFile = rawCaptureFile,
                                mirrorHorizontal = mirrorHorizontal,
                                spaceSaver = spaceSaver,
                            )
                        } catch (error: Throwable) {
                            val code = ErrorClassifier.classify(error, ErrorClassifier.CODE_IO_ERROR)
                            ErrorClassifier.DiagnosticRing.record("overlay_camera", "capture_commit", code)
                            mapOf("ok" to false, "errorCode" to code)
                        } finally {
                            rawCaptureFile.delete()
                            captureInFlight.set(false)
                        }
                        postResult(result, payload)
                    }

                    override fun onError(exception: ImageCaptureException) {
                        rawCaptureFile.delete()
                        captureInFlight.set(false)
                        val code = ErrorClassifier.classify(exception, "capture_failed")
                        ErrorClassifier.DiagnosticRing.record("overlay_camera", "capture", code)
                        postResult(result, mapOf("ok" to false, "errorCode" to code))
                    }
                },
            )
        } catch (error: Throwable) {
            rawCaptureFile.delete()
            captureInFlight.set(false)
            val code = ErrorClassifier.classify(error, "capture_failed")
            result.success(mapOf("ok" to false, "errorCode" to code))
        }
    }

    private fun commitCapturedPhoto(
        context: Context,
        rawCaptureFile: File,
        mirrorHorizontal: Boolean,
        spaceSaver: Boolean,
    ): Map<String, Any?> {
        if (!rawCaptureFile.isFile || rawCaptureFile.length() <= 0L) {
            return mapOf("ok" to false, "errorCode" to "invalid_image")
        }
        val photosDir = OverlayComposeEngine.userPhotosDir(context)
        val usable = photosDir.usableSpace
        if (usable > 0L && usable < SPACE_SAFETY_MARGIN_BYTES) {
            return mapOf("ok" to false, "errorCode" to ErrorClassifier.CODE_DISK_FULL)
        }

        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(rawCaptureFile.absolutePath, bounds)
        if (bounds.outWidth <= 0 || bounds.outHeight <= 0) {
            return mapOf("ok" to false, "errorCode" to "invalid_image")
        }

        val needsSpaceDownscale = spaceSaver && maxOf(bounds.outWidth, bounds.outHeight) > SPACE_SAVER_TRIGGER_EDGE
        val opId = "cam_${UUID.randomUUID()}"
        val partFile = File(photosDir, "$opId.part")
        val finalFile = File(photosDir, "$opId.photo")
        var committed = false

        try {
            var pixelsNormalized = false
            var sha256: String
            if (mirrorHorizontal || needsSpaceDownscale) {
                val transformed = reencodeCaptureWithTransform(
                    sourceFile = rawCaptureFile,
                    destPartFile = partFile,
                    mirrorHorizontal = mirrorHorizontal,
                    maxLongEdge = if (needsSpaceDownscale) SPACE_SAVER_TARGET_EDGE else Int.MAX_VALUE,
                )
                if (!transformed) {
                    sha256 = copyAndHashSynced(rawCaptureFile, partFile)
                } else {
                    pixelsNormalized = true
                    sha256 = ""
                }
            } else {
                sha256 = copyAndHashSynced(rawCaptureFile, partFile)
            }

            // 原图零损分支绝不覆写 EXIF 方向（resetOrientation = false），像素已转正分支才置 NORMAL
            val exifModified = OverlayComposeEngine.stampCurrentExif(
                jpegFile = partFile,
                resetOrientation = pixelsNormalized,
            )
            // 若发生转正重编码或 EXIF 写回修改，须基于最终落盘字节计算 SHA-256 保证 100% 一致
            if (sha256.isEmpty() || OverlayComposeMath.needsSha256RecomputeAfterExif(exifModified)) {
                sha256 = MediaFingerprintMath.computeSha256(partFile)
            }

            storageGate.withSharedAccess {
                Os.rename(partFile.absolutePath, finalFile.absolutePath)
            }
            committed = true

            val record = OverlayComposeEngine.buildPhotoRecordForFile(
                context = context,
                file = finalFile,
                precomputedSha256 = sha256,
            ) ?: run {
                finalFile.delete()
                return mapOf("ok" to false, "errorCode" to "invalid_image")
            }
            return mapOf("ok" to true, "record" to record)
        } finally {
            if (!committed) partFile.delete()
        }
    }

    private fun copyAndHashSynced(source: File, dest: File): String {
        val digest = MessageDigest.getInstance("SHA-256")
        val buffer = ByteArray(COPY_BUFFER_SIZE)
        BufferedInputStream(FileInputStream(source), COPY_BUFFER_SIZE).use { input ->
            FileOutputStream(dest).use { out ->
                while (true) {
                    val read = input.read(buffer)
                    if (read <= 0) break
                    out.write(buffer, 0, read)
                    digest.update(buffer, 0, read)
                }
                out.flush()
                try { out.fd.sync() } catch (_: Exception) {}
            }
        }
        return MediaFingerprintMath.toHex(digest.digest())
    }

    private fun reencodeCaptureWithTransform(
        sourceFile: File,
        destPartFile: File,
        mirrorHorizontal: Boolean,
        maxLongEdge: Int,
    ): Boolean {
        var decoded: Bitmap? = null
        var output: Bitmap? = null
        return try {
            val srcExif = try { ExifInterface(sourceFile.absolutePath) } catch (_: Exception) { null }
            val orientation = srcExif?.getAttributeInt(
                ExifInterface.TAG_ORIENTATION,
                ExifInterface.ORIENTATION_NORMAL,
            ) ?: ExifInterface.ORIENTATION_NORMAL
            val preserved = linkedMapOf<String, String>()
            if (srcExif != null) {
                for (tag in PRESERVED_EXIF_TAGS) {
                    srcExif.getAttribute(tag)?.trim()?.takeIf { it.isNotEmpty() }?.let { preserved[tag] = it }
                }
            }

            val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeFile(sourceFile.absolutePath, bounds)
            var inSampleSize = 1
            if (maxLongEdge < Int.MAX_VALUE) {
                val rawLong = maxOf(bounds.outWidth, bounds.outHeight)
                while (rawLong / (inSampleSize * 2) >= maxLongEdge) {
                    inSampleSize *= 2
                }
            }
            decoded = BitmapFactory.decodeFile(
                sourceFile.absolutePath,
                BitmapFactory.Options().apply {
                    this.inSampleSize = inSampleSize
                    inPreferredConfig = Bitmap.Config.ARGB_8888
                },
            ) ?: return false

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
            if (mirrorHorizontal) {
                matrix.postScale(-1f, 1f)
            }
            val curLong = maxOf(decoded.width, decoded.height)
            if (maxLongEdge < Int.MAX_VALUE && curLong > maxLongEdge) {
                val scale = maxLongEdge.toFloat() / curLong.toFloat()
                matrix.postScale(scale, scale)
            }

            output = if (matrix.isIdentity) {
                decoded
            } else {
                Bitmap.createBitmap(decoded, 0, 0, decoded.width, decoded.height, matrix, true)
            }
            FileOutputStream(destPartFile).use { out ->
                if (!output.compress(Bitmap.CompressFormat.JPEG, 93, out)) {
                    destPartFile.delete()
                    return false
                }
                out.flush()
                try { out.fd.sync() } catch (_: Exception) {}
            }
            try {
                val dstExif = ExifInterface(destPartFile.absolutePath)
                for ((k, v) in preserved) dstExif.setAttribute(k, v)
                dstExif.setAttribute(ExifInterface.TAG_ORIENTATION, ExifInterface.ORIENTATION_NORMAL.toString())
                dstExif.saveAttributes()
            } catch (_: Exception) {
            }
            true
        } catch (_: Throwable) {
            destPartFile.delete()
            false
        } finally {
            try {
                if (output != null && output !== decoded) output.recycle()
            } catch (_: Exception) {
            }
            try {
                decoded?.recycle()
            } catch (_: Exception) {
            }
        }
    }

    private fun handleComposeRemotePair(
        leftPath: String,
        rightPath: String,
        mode: String,
        featherWidthRatio: Double?,
        leftLabel: String?,
        rightLabel: String?,
        saveToLibrary: Boolean,
        result: MethodChannel.Result,
    ) {
        val appContext = activity.applicationContext
        composeExecutor.execute {
            val outcome = OverlayComposeEngine.composeRemotePair(
                context = appContext,
                storageGate = storageGate,
                leftPath = leftPath,
                rightPath = rightPath,
                mode = mode,
                featherWidthRatio = featherWidthRatio,
                leftLabel = leftLabel,
                rightLabel = rightLabel,
                saveToLibrary = saveToLibrary,
            )
            postResult(result, outcome.toMap())
        }
    }

    private fun releaseCamera(clearCache: Boolean) {
        cameraSessionGeneration.incrementAndGet()
        disableOrientationListener()
        try {
            cameraProvider?.unbindAll()
        } catch (_: Exception) {
        }
        activeCamera = null
        activeImageCapture = null
        try {
            activeSurface?.release()
        } catch (_: Exception) {
        }
        activeSurface = null
        try {
            activeSurfaceProducer?.release()
        } catch (_: Exception) {
        }
        activeSurfaceProducer = null
        try {
            activeTextureEntry?.release()
        } catch (_: Exception) {
        }
        activeTextureEntry = null
        if (clearCache) {
            val appContext = activity.applicationContext
            composeExecutor.execute {
                OverlayComposeEngine.clearCameraCache(appContext)
            }
        }
    }

    private fun currentDisplaySurfaceRotation(): Int {
        return try {
            val rotation = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                activity.display?.rotation
            } else {
                @Suppress("DEPRECATION")
                activity.windowManager.defaultDisplay?.rotation
            }
            rotation ?: Surface.ROTATION_0
        } catch (_: Exception) {
            Surface.ROTATION_0
        }
    }

    private fun surfaceRotationToDegrees(surfaceRotation: Int): Int = when (surfaceRotation) {
        Surface.ROTATION_90 -> 90
        Surface.ROTATION_180 -> 180
        Surface.ROTATION_270 -> 270
        else -> 0
    }

    private fun enableOrientationListener() {
        disableOrientationListener()
        val boundGen = cameraSessionGeneration.get()
        val listener = object : OrientationEventListener(activity) {
            override fun onOrientationChanged(orientation: Int) {
                if (disposed || orientation == ORIENTATION_UNKNOWN || boundGen != cameraSessionGeneration.get()) return
                val targetRotation = when {
                    orientation >= 45 && orientation < 135 -> Surface.ROTATION_270
                    orientation >= 135 && orientation < 225 -> Surface.ROTATION_180
                    orientation >= 225 && orientation < 315 -> Surface.ROTATION_90
                    else -> Surface.ROTATION_0
                }
                activeImageCapture?.targetRotation = targetRotation
            }
        }
        if (listener.canDetectOrientation()) {
            listener.enable()
            orientationEventListener = listener
        }
    }

    private fun disableOrientationListener() {
        try {
            orientationEventListener?.disable()
        } catch (_: Exception) {
        }
        orientationEventListener = null
    }

    private fun emitTransformEvent(
        rotationDegrees: Int,
        isFrontMirror: Boolean,
        bufferWidth: Int,
        bufferHeight: Int,
        handlesCropAndRotation: Boolean = activeHandlesCropAndRotation,
        sensorOrientation: Int = lastSensorOrientation,
        displayRotation: Int = surfaceRotationToDegrees(currentDisplaySurfaceRotation()),
        expectedGeneration: Long = cameraSessionGeneration.get(),
    ) {
        val payload = mapOf(
            "type" to "transform",
            "rotationDegrees" to rotationDegrees,
            "handlesCropAndRotation" to handlesCropAndRotation,
            "sensorOrientation" to sensorOrientation,
            "displayRotation" to displayRotation,
            "isFrontMirror" to isFrontMirror,
            "bufferWidth" to bufferWidth,
            "bufferHeight" to bufferHeight,
        )
        mainHandler.post {
            if (!disposed && expectedGeneration == cameraSessionGeneration.get()) {
                try {
                    eventSink?.success(payload)
                } catch (_: Exception) {
                }
            }
        }
    }

    private fun normalizeLensFacing(raw: String?): String =
        if (raw?.trim()?.lowercase() == "front") "front" else "back"

    private fun normalizeAspectRatio(raw: String?): String =
        if (raw?.trim()?.lowercase() == "16_9") "16_9" else "4_3"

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
