package com.withyou.couple_photo_prototype

import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.locks.ReentrantReadWriteLock

/** 排他维护冻结期间发起共享写/删/导操作时抛出的结构化异常。 */
class StorageFrozenException(
    message: String = "Storage is frozen for exclusive maintenance.",
) : IllegalStateException(message), CodedError {
    override val errorCode: String = ErrorClassifier.CODE_RESTORE_IN_PROGRESS
}

/**
 * 跨原生控制器（storage / media_import / audio_import / backup / vault）排他读写闸门。
 *
 * - 常规写盘、导入、删图、暗室加解密均走 [withSharedAccess]（可并发共享，但在排他冻结期被拒）。
 * - 离线恢复原子切换等维护操作走 [withExclusiveAccess]（阻塞排干在途共享访问，期间拒绝新共享请求）。
 * - Dart 侧通过 [enterExclusiveFreeze] / [exitExclusiveFreeze] 在恢复全流程中持有跨通道逻辑冻结。
 */
class StorageMaintenanceGate {
    companion object {
        private const val SHARED_TRY_TIMEOUT_MS = 150L
        private const val EXCLUSIVE_WAIT_TIMEOUT_MS = 10_000L
    }

    private val rwLock = ReentrantReadWriteLock(true)
    private val freezeDepth = AtomicInteger(0)
    private val exclusiveRunning = AtomicBoolean(false)

    val isExclusiveActive: Boolean
        get() = freezeDepth.get() > 0 || exclusiveRunning.get()

    /**
     * 供 Dart 端在 `commitRestore` 前发起排他冻结（支持重入计数，成对释放）。
     * 若已有独占写锁正在执行，仍安全递增冻结计数并在排干在途读锁后返回 `true`。
     */
    fun enterExclusiveFreeze(): Boolean {
        freezeDepth.incrementAndGet()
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
            return true
        }
        // 未能排干则回滚本次计数避免永久锁死
        exitExclusiveFreeze()
        return false
    }

    /** 释放一次 Dart 端排他冻结计数（下限归零，幂等安全）。 */
    fun exitExclusiveFreeze() {
        while (true) {
            val current = freezeDepth.get()
            if (current <= 0) return
            if (freezeDepth.compareAndSet(current, current - 1)) return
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
