package com.withyou.couple_photo_prototype

import android.content.Context
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.media.AudioAttributes
import android.media.MediaPlayer
import android.media.SoundPool
import android.view.WindowManager
import io.flutter.FlutterInjector
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.io.File

class MainActivity : FlutterActivity() {
    private val wakelockChannel = "couple_photo_prototype/wakelock"
    private val tiltChannel = "couple_photo_prototype/tilt"
    private val soundChannel = "couple_photo_prototype/sound"
    private val storageChannel = "couple_photo_prototype/storage"

    private var sensorManager: SensorManager? = null
    private var tiltListener: SensorEventListener? = null

    private var ambientPlayer: MediaPlayer? = null
    private var soundPool: SoundPool? = null
    private val sfxIds = mutableMapOf<String, Int>()
    private var isMuted = false
    private var ambientStarted = false

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger

        // 1. 防息屏通道
        MethodChannel(messenger, wakelockChannel).setMethodCallHandler { call, result ->
            when (call.method) {
                "enable" -> {
                    window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                    result.success(null)
                }
                "disable" -> {
                    window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }

        // 2. 陀螺仪 / 重力倾斜视差通道
        EventChannel(messenger, tiltChannel).setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                val manager = getSystemService(Context.SENSOR_SERVICE) as? SensorManager
                sensorManager = manager
                val sensor = manager?.getDefaultSensor(Sensor.TYPE_GRAVITY)
                    ?: manager?.getDefaultSensor(Sensor.TYPE_ACCELEROMETER)
                if (manager == null || sensor == null || events == null) {
                    return
                }

                var filteredX = 0.0
                var filteredY = 0.0
                val listener = object : SensorEventListener {
                    override fun onSensorChanged(event: SensorEvent) {
                        // 手机竖持默认略微后倾 (~45°)，取相对于舒适手持倾角的偏转并做低通滤波
                        val rawX = (-event.values[0] / 5.5).coerceIn(-1.0, 1.0)
                        val rawY = ((event.values[1] - 4.5) / 5.5).coerceIn(-1.0, 1.0)
                        filteredX = filteredX * 0.84 + rawX * 0.16
                        filteredY = filteredY * 0.84 + rawY * 0.16
                        events.success(listOf(filteredX, filteredY))
                    }

                    override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) {}
                }
                tiltListener = listener
                manager.registerListener(listener, sensor, SensorManager.SENSOR_DELAY_GAME)
            }

            override fun onCancel(arguments: Any?) {
                unregisterTiltListener()
            }
        })

        // 3. 离线氛围音与短音效通道
        initSoundPool()
        MethodChannel(messenger, soundChannel).setMethodCallHandler { call, result ->
            when (call.method) {
                "startAmbient" -> {
                    startAmbientAudio()
                    result.success(null)
                }
                "pauseAmbient" -> {
                    try {
                        if (ambientPlayer?.isPlaying == true) {
                            ambientPlayer?.pause()
                        }
                    } catch (_: Exception) {
                    }
                    result.success(null)
                }
                "resumeAmbient" -> {
                    try {
                        if (ambientStarted && !isMuted && ambientPlayer != null && ambientPlayer?.isPlaying == false) {
                            ambientPlayer?.start()
                        }
                    } catch (_: Exception) {
                    }
                    result.success(null)
                }
                "stopAmbient" -> {
                    stopAmbientAudio()
                    result.success(null)
                }
                "setMuted" -> {
                    isMuted = call.argument<Boolean>("muted") ?: false
                    try {
                        if (isMuted) {
                            ambientPlayer?.setVolume(0f, 0f)
                        } else {
                            ambientPlayer?.setVolume(0.45f, 0.45f)
                            if (ambientStarted && ambientPlayer?.isPlaying == false) {
                                ambientPlayer?.start()
                            }
                        }
                    } catch (_: Exception) {
                    }
                    result.success(null)
                }
                "playSfx" -> {
                    val name = call.argument<String>("name")
                    if (!isMuted && name != null) {
                        val soundId = sfxIds[name]
                        if (soundId != null) {
                            val vol = if (name == "glass_tap") 0.35f else 0.52f
                            soundPool?.play(soundId, vol, vol, 1, 0, 1.0f)
                        }
                    }
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }

        // 4. 本地私有 JSON 存储通道（悄悄话与心动计数持久化）
        MethodChannel(messenger, storageChannel).setMethodCallHandler { call, result ->
            val file = File(filesDir, "memories_state.json")
            when (call.method) {
                "read" -> {
                    try {
                        if (file.exists()) {
                            result.success(file.readText(Charsets.UTF_8))
                        } else {
                            result.success(null)
                        }
                    } catch (_: Exception) {
                        result.success(null)
                    }
                }
                "write" -> {
                    val content = call.argument<String>("content") ?: "{}"
                    try {
                        file.writeText(content, Charsets.UTF_8)
                        result.success(true)
                    } catch (_: Exception) {
                        result.success(false)
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun assetKey(path: String): String {
        return FlutterInjector.instance().flutterLoader().getLookupKeyForAsset(path)
    }

    private fun initSoundPool() {
        if (soundPool != null) return
        val attrs = AudioAttributes.Builder()
            .setUsage(AudioAttributes.USAGE_MEDIA)
            .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
            .build()
        val pool = SoundPool.Builder()
            .setMaxStreams(4)
            .setAudioAttributes(attrs)
            .build()
        soundPool = pool

        val mapping = mapOf(
            "shutter" to "assets/audio/sfx_shutter.ogg",
            "sparkle" to "assets/audio/sfx_sparkle.ogg",
            "glass_tap" to "assets/audio/sfx_glass_tap.ogg",
        )
        for ((key, path) in mapping) {
            try {
                val afd = assets.openFd(assetKey(path))
                sfxIds[key] = pool.load(afd, 1)
                afd.close()
            } catch (_: Exception) {
            }
        }
    }

    private fun startAmbientAudio() {
        ambientStarted = true
        try {
            if (ambientPlayer == null) {
                val afd = assets.openFd(assetKey("assets/audio/seaside_ambient.ogg"))
                val player = MediaPlayer()
                player.setAudioAttributes(
                    AudioAttributes.Builder()
                        .setUsage(AudioAttributes.USAGE_MEDIA)
                        .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC)
                        .build()
                )
                player.setDataSource(afd.fileDescriptor, afd.startOffset, afd.length)
                afd.close()
                player.isLooping = true
                player.prepare()
                ambientPlayer = player
            } else {
                ambientPlayer?.seekTo(0)
            }
            val vol = if (isMuted) 0f else 0.45f
            ambientPlayer?.setVolume(vol, vol)
            if (!isMuted) {
                ambientPlayer?.start()
            }
        } catch (_: Exception) {
        }
    }

    private fun stopAmbientAudio() {
        ambientStarted = false
        try {
            ambientPlayer?.stop()
            ambientPlayer?.release()
        } catch (_: Exception) {
        } finally {
            ambientPlayer = null
        }
    }

    private fun unregisterTiltListener() {
        val listener = tiltListener
        if (listener != null) {
            sensorManager?.unregisterListener(listener)
            tiltListener = null
        }
    }

    override fun onDestroy() {
        unregisterTiltListener()
        stopAmbientAudio()
        soundPool?.release()
        soundPool = null
        sfxIds.clear()
        super.onDestroy()
    }
}
