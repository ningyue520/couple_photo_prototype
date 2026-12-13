package com.withyou.couple_photo_prototype

import android.os.Looper
import android.util.Log
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.ExecutorService
import java.util.concurrent.RejectedExecutionException
import com.withyou.couple_photo_prototype.CoupleSyncChannelController.ExclusiveBindingLockedException
import com.withyou.couple_photo_prototype.CoupleSyncChannelController.Companion.TAG
import com.withyou.couple_photo_prototype.CoupleSyncChannelController.Companion.MAX_INFLIGHT_EVENT_BYTES
import com.withyou.couple_photo_prototype.CoupleSyncChannelController.Companion.EVENT_BACKPRESSURE_WAIT_MAX_MS
import com.withyou.couple_photo_prototype.CoupleSyncChannelController.Companion.EVENT_BACKPRESSURE_POLL_SLICE_MS



// =========================================================================
// 内部通用封装：异步派发、流量记账、Keystore 主密钥包装与参数提取
// =========================================================================
internal fun CoupleSyncChannelController.handleTransportTraffic(transportKind: String, sent: Long, received: Long) {
    if (sent <= 0L && received <= 0L) return
    val nowMs = System.currentTimeMillis()
    if (!isDisposedFlag()) {
        runCatching {
            dbExecutor.execute {
                if (!isDisposedFlag()) {
                    runCatching {
                        withGateShared {
                            relationalDb.recordTraffic(transportKind, sent, received, nowMs)
                        }
                    }
                }
            }
        }
    }
    emitEvent(
        mapOf(
            "type" to if (transportKind == "lan") "lan_traffic" else "traffic",
            "transportKind" to transportKind,
            "category" to "op_log",
            "bytesSent" to sent,
            "bytesReceived" to received,
            "sentBytes" to sent,
            "receivedBytes" to received,
            "recordedAtMs" to nowMs,
        ),
    )
}

internal fun CoupleSyncChannelController.tryReserveInflightEventBytes(bytes: Long): Boolean {
    if (bytes <= 0L) return true
    while (true) {
        val cur = inflightEventBytes.get()
        if (cur + bytes > MAX_INFLIGHT_EVENT_BYTES) return false
        if (inflightEventBytes.compareAndSet(cur, cur + bytes)) return true
    }
}

internal fun CoupleSyncChannelController.releaseInflightEventBytes(bytes: Long) {
    if (bytes <= 0L) return
    inflightEventBytes.updateAndGet { cur -> (cur - bytes).coerceAtLeast(0L) }
}

internal fun CoupleSyncChannelController.isOnMainLooperSafe(): Boolean = runCatching {
    val myLooper = Looper::class.java.getMethod("myLooper").invoke(null)
    myLooper != null && myLooper === Looper.getMainLooper()
}.getOrDefault(false)


/**
 * P1-NET-03: 对大载荷 `lan_frame` 在后台读线程施加最高 200ms 的有界反向流控等待，
 * 既严守 `MAX_INFLIGHT_EVENT_BYTES`（32 MiB）OOM 红线，又避免高速连发大图分片被静默丢帧；
 * 主线程调用绝不 sleep，立判即返。
 */
internal fun CoupleSyncChannelController.tryReserveInflightEventBytesWithBackpressure(bytes: Long): Boolean {
    if (bytes <= 0L) return true
    if (tryReserveInflightEventBytes(bytes)) return true
    if (bytes > MAX_INFLIGHT_EVENT_BYTES || isOnMainLooperSafe()) return false
    val deadlineNanos = System.nanoTime() + EVENT_BACKPRESSURE_WAIT_MAX_MS * 1_000_000L
    while (!isDisposedFlag() && System.nanoTime() < deadlineNanos) {
        try {
            Thread.sleep(EVENT_BACKPRESSURE_POLL_SLICE_MS)
        } catch (_: InterruptedException) {
            Thread.currentThread().interrupt()
            return false
        }
        if (tryReserveInflightEventBytes(bytes)) return true
    }
    return false
}

internal fun CoupleSyncChannelController.emitEvent(payload: Map<String, Any?>) {
    val snapshotSink: EventChannel.EventSink
    val snapshotToken: Long
    synchronized(eventSinkLock) {
        snapshotSink = eventSink ?: return
        snapshotToken = activeEventToken
    }
    // R1-S-04 + P1-NET-03: 对 EventChannel 大载荷帧施加 32 MiB 在途字节背压上限 + 后台线程最高 200ms 反向流控等待；
    // 小型控制事件（解绑/连断/鉴权诊断状态通知）不受数据帧背压丢弃。
    val reservedBytes = (payload["payloadBytes"] as? ByteArray)?.size?.toLong() ?: 0L
    if (reservedBytes > 0L && !tryReserveInflightEventBytesWithBackpressure(reservedBytes)) {
        val dropped = droppedBackpressureEvents.incrementAndGet()
        if (dropped == 1L || dropped % 16L == 0L) {
            Log.w(TAG, "Dropped LAN frame event due to 32MiB EventChannel backpressure (dropped=$dropped)")
        }
        return
    }
    val posted = mainHandler.post {
        try {
            if (isDisposedFlag()) return@post
            val stillValid = synchronized(eventSinkLock) {
                eventSink === snapshotSink && activeEventToken == snapshotToken
            }
            if (stillValid) {
                runCatching { snapshotSink.success(payload) }
            }
        } finally {
            releaseInflightEventBytes(reservedBytes)
        }
    }
    if (!posted) {
        releaseInflightEventBytes(reservedBytes)
    }
}

internal fun CoupleSyncChannelController.runAsync(

    executor: ExecutorService,

    result: MethodChannel.Result,

    block: () -> Any?,
) {
    if (isDisposedFlag()) {
        replyError(result, "DISPOSED", "CoupleSyncChannelController has been disposed")
        return
    }
    try {
        executor.execute {
            try {
                val value = block()
                mainHandler.post {
                    runCatching { result.success(value) }
                }
            } catch (locked: ExclusiveBindingLockedException) {
                Log.w(TAG, "Exclusive binding lock rejected call: ${locked.message}")
                replyError(result, "EXCLUSIVE_BINDING_LOCKED", locked.message ?: "Exclusive binding lock active")
            } catch (skew: LanSyncServerController.ClockSkewAuthException) {
                Log.w(TAG, "LAN handshake rejected by CLOCK_SKEW on ${skew.host}:${skew.port}")
                val details = LinkedHashMap<String, Any?>()
                details["authError"] = skew.authError
                if (skew.serverTsMs != null) {
                    details["serverTsMs"] = skew.serverTsMs
                }
                details["localTsMs"] = skew.localTsMs
                details["host"] = skew.host
                details["port"] = skew.port
                replyError(
                    result,
                    "SECURITY_BLOCKED",
                    skew.message ?: "LAN handshake rejected due to CLOCK_SKEW",
                    details,
                )
            } catch (sec: SecurityException) {
                Log.w(TAG, "Security rejection: ${sec.message}")
                replyError(result, "SECURITY_BLOCKED", sec.message ?: "Blocked by sync security guard")
            } catch (arg: IllegalArgumentException) {
                replyError(result, "INVALID_ARGUMENT", arg.message ?: "Invalid argument")
            } catch (t: Throwable) {
                if (t is CodedError && t.errorCode == ErrorClassifier.CODE_RESTORE_IN_PROGRESS) {
                    replyError(result, ErrorClassifier.CODE_RESTORE_IN_PROGRESS, t.message ?: "Storage frozen")
                } else {
                    val safeMsg = t.javaClass.simpleName
                    Log.w(TAG, "CoupleSync call failed: $safeMsg")
                    replyError(result, "SYNC_NATIVE_ERROR", safeMsg)
                }
            }
        }
    } catch (_: RejectedExecutionException) {
        replyError(result, "DISPOSED", "CoupleSyncChannelController executor rejected task")
    }
}

internal fun CoupleSyncChannelController.replyError(
    result: MethodChannel.Result,
    code: String,
    message: String,
    details: Any? = null,
) {
    mainHandler.post {
        runCatching { result.error(code, message, details) }
    }
}

internal fun CoupleSyncChannelController.requireBytesArg(call: MethodCall, rawKey: String, base64Key: String): ByteArray =
    optionalBytesArg(call, rawKey, base64Key)
        ?: throw IllegalArgumentException("Missing byte argument: $rawKey / $base64Key")

internal fun CoupleSyncChannelController.optionalBytesArg(call: MethodCall, rawKey: String, base64Key: String): ByteArray? {
    val raw = call.argument<Any>(rawKey)
    when (raw) {
        is ByteArray -> return raw.copyOf()
        is String -> if (raw.isNotEmpty()) {
            return decodeFlexibleBase64OrNull(raw)
                ?: throw IllegalArgumentException("Malformed base64 for $rawKey")
        }
    }
    val b64 = call.argument<String>(base64Key)
    if (!b64.isNullOrEmpty()) {
        return decodeFlexibleBase64OrNull(b64)
            ?: throw IllegalArgumentException("Malformed base64 for $base64Key")
    }
    return null
}

internal fun CoupleSyncChannelController.decodeFlexibleBase64OrNull(raw: String): ByteArray? =
    CoupleSyncChannelSpec.decodeFlexibleBase64OrNull(raw)
