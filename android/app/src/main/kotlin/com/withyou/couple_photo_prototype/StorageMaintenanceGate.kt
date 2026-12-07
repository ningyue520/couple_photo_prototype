package com.withyou.couple_photo_prototype

import java.lang.reflect.Method
import java.util.UUID
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.locks.ReentrantReadWriteLock

/** 排他维护冻结期间发起共享写/删/导操作时抛出的结构化异常。 */
class StorageFrozenException(
    message: String = "Storage is frozen for exclusive maintenance.",
) : IllegalStateException(message), CodedError {
    override val errorCode: String = ErrorClassifier.CODE_RESTORE_IN_PROGRESS
}

/**
 * 跨原生控制器（storage / media_import / audio_import / backup / vault / voice / vision / widget / couple_sync / qr_scanner）
 * 排他读写闸门。
 *
 * - 常规写盘、导入、删图、暗室加解密、同步落盘与选图解码均走 [withSharedAccess]（可并发共享，但在排他冻结期被拒）。
 * - 离线恢复原子切换等维护操作走 [withExclusiveAccess]（阻塞排干在途共享访问，期间拒绝新共享请求）。
 * - Dart 侧通过 [enterExclusiveFreezeLease] / [exitExclusiveFreeze] 持有带租约 `leaseId`、`ownerId` 与单调时钟 TTL
 *   的跨通道逻辑冻结，并在 Activity/Engine 销毁时通过 [releaseAllForOwner] 自动回收，彻底杜绝异常中断导致的永久锁死。
 */
class StorageMaintenanceGate {
    companion object {
        private const val SHARED_TRY_TIMEOUT_MS = 150L
        private const val EXCLUSIVE_WAIT_TIMEOUT_MS = 10_000L
        const val DEFAULT_FREEZE_TTL_MS = 10L * 60_000L
        const val MIN_FREEZE_TTL_MS = 5_000L
        const val MAX_FREEZE_TTL_MS = 30L * 60_000L
        const val DEFAULT_OWNER_ID = "default"

        private val elapsedRealtimeMethod: Method? by lazy {
            try {
                Class.forName("android.os.SystemClock").getMethod("elapsedRealtime")
            } catch (_: Throwable) {
                null
            }
        }
    }

    private data class FreezeLease(
        val leaseId: String,
        val ownerId: String,
        val expiresAtMonoMs: Long,
    )

    private val rwLock = ReentrantReadWriteLock(true)
    private val leaseLock = Any()
    private val activeLeases = LinkedHashMap<String, FreezeLease>()
    private val exclusiveRunning = AtomicBoolean(false)

    private fun monotonicNowMs(): Long {
        val m = elapsedRealtimeMethod
        if (m != null) {
            try {
                val res = m.invoke(null)
                if (res is Long) return res
            } catch (_: Throwable) {
            }
        }
        // 纯 JVM 单测环境无 android.os.SystemClock 实现，安全回落 nanoTime
        return System.nanoTime() / 1_000_000L
    }

    private fun pruneExpiredLeasesLocked(nowMonoMs: Long) {
        if (activeLeases.isEmpty()) return
        val it = activeLeases.entries.iterator()
        while (it.hasNext()) {
            if (nowMonoMs >= it.next().value.expiresAtMonoMs) {
                it.remove()
            }
        }
    }

    private fun hasActiveLease(): Boolean {
        synchronized(leaseLock) {
            pruneExpiredLeasesLocked(monotonicNowMs())
            return activeLeases.isNotEmpty()
        }
    }

    val isExclusiveActive: Boolean
        get() = exclusiveRunning.get() || hasActiveLease()

    /**
     * 供 Dart 端在 `commitRestore` 前发起排他冻结，返回唯一租约 `leaseId`（失败返回 `null`）。
     * 租约绑定 [ownerId] 与 [ttlMs]，支持可重入多租约并行并按 `leaseId` 精准释放。
     */
    fun enterExclusiveFreezeLease(
        ownerId: String = DEFAULT_OWNER_ID,
        ttlMs: Long = DEFAULT_FREEZE_TTL_MS,
    ): String? {
        val safeOwner = ownerId.trim().ifEmpty { DEFAULT_OWNER_ID }
        val safeTtl = ttlMs.coerceIn(MIN_FREEZE_TTL_MS, MAX_FREEZE_TTL_MS)
        val leaseId = "fz_${UUID.randomUUID().toString().replace("-", "")}"
        val now = monotonicNowMs()
        synchronized(leaseLock) {
            pruneExpiredLeasesLocked(now)
            activeLeases[leaseId] = FreezeLease(
                leaseId = leaseId,
                ownerId = safeOwner,
                expiresAtMonoMs = now + safeTtl,
            )
        }
        // 尝试短暂获取并释放写锁以确保所有已进入临界区的共享操作已排干
        val writeLock = rwLock.writeLock()
        val drained = try {
            writeLock.tryLock(EXCLUSIVE_WAIT_TIMEOUT_MS, TimeUnit.MILLISECONDS)
        } catch (_: InterruptedException) {
            Thread.currentThread().interrupt()
            false
        }
        if (drained) {
            writeLock.unlock()
            return leaseId
        }
        // 未能排干则回滚本次租约避免永久锁死
        exitExclusiveFreeze(leaseId)
        return null
    }

    /** 兼容旧调用与单测的布尔返回重载。 */
    fun enterExclusiveFreeze(): Boolean = enterExclusiveFreezeLease() != null

    /**
     * 释放冻结租约：
     * - 传入非空 [leaseId] 时仅精准移除该租约（防止无关方误调提前解冻）；
     * - 传入 `null` 时向后兼容：优先移除最后一条无主默认租约，若仅剩 1 条租约且无冲突则移除以兼容旧调用方。
     */
    fun exitExclusiveFreeze(leaseId: String? = null) {
        synchronized(leaseLock) {
            pruneExpiredLeasesLocked(monotonicNowMs())
            if (activeLeases.isEmpty()) return
            val cleanId = leaseId?.trim()?.takeIf { it.isNotEmpty() }
            if (cleanId != null) {
                activeLeases.remove(cleanId)
                return
            }
            val defaultKey = activeLeases.entries.lastOrNull { it.value.ownerId == DEFAULT_OWNER_ID }?.key
                ?: activeLeases.keys.lastOrNull()
            if (defaultKey != null) {
                activeLeases.remove(defaultKey)
            }
        }
    }

    /** 宿主 Activity/Engine 销毁时释放该宿主名下全部未释放的冻结租约，彻底杜绝进程级永久锁死。 */
    fun releaseAllForOwner(ownerId: String): Int {
        val safeOwner = ownerId.trim()
        if (safeOwner.isEmpty()) return 0
        synchronized(leaseLock) {
            pruneExpiredLeasesLocked(monotonicNowMs())
            var removed = 0
            val it = activeLeases.entries.iterator()
            while (it.hasNext()) {
                if (it.next().value.ownerId == safeOwner) {
                    it.remove()
                    removed++
                }
            }
            return removed
        }
    }

    /**
     * 共享访问临界区：冻结或独占维护期直接快速失败抛出 [StorageFrozenException]。
     */
    fun <T> withSharedAccess(block: () -> T): T {
        if (isExclusiveActive) {
            throw StorageFrozenException()
        }
        val readLock = rwLock.readLock()
        val acquired = try {
            readLock.tryLock(SHARED_TRY_TIMEOUT_MS, TimeUnit.MILLISECONDS)
        } catch (_: InterruptedException) {
            Thread.currentThread().interrupt()
            false
        }
        if (!acquired) {
            throw StorageFrozenException()
        }
        try {
            if (isExclusiveActive) {
                throw StorageFrozenException()
            }
            return block()
        } finally {
            readLock.unlock()
        }
    }

    /**
     * 独占维护临界区（用于离线恢复原子切换等排他事务）：
     * 等待在途共享访问全部退出后持有写锁，执行期间新共享请求全部快速拒绝。
     */
    fun <T> withExclusiveAccess(block: () -> T): T {
        val writeLock = rwLock.writeLock()
        val acquired = try {
            writeLock.tryLock(EXCLUSIVE_WAIT_TIMEOUT_MS, TimeUnit.MILLISECONDS)
        } catch (_: InterruptedException) {
            Thread.currentThread().interrupt()
            false
        }
        if (!acquired) {
            throw StorageFrozenException("Timed out waiting for exclusive storage maintenance lock.")
        }
        val prevExclusive = exclusiveRunning.getAndSet(true)
        try {
            return block()
        } finally {
            exclusiveRunning.set(prevExclusive)
            writeLock.unlock()
        }
    }
}
