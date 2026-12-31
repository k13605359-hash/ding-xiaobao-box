package com.dingxiaobao.ding_xiaobao_box

import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileInputStream
import java.security.MessageDigest
import java.util.UUID
import java.util.concurrent.Callable
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.Future
import java.util.concurrent.FutureTask
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference

class MainActivity : FlutterActivity() {
    companion object {
        private const val UPDATER_CHANNEL = "com.dingxiaobao.ding_xiaobao_box/updater"
        private const val UPDATES_DIR_NAME = "updates"
        private const val MAX_UPDATE_BYTES = 200L * 1024L * 1024L
    }

    private class PendingHashTask(
        val future: Future<*>,
        private val replyOnce: (String?) -> Unit,
    ) {
        fun cancel(): Boolean {
            val cancelled = future.cancel(true)
            if (cancelled) {
                replyOnce(null)
            }
            return cancelled
        }
    }

    private val hashExecutor: ExecutorService = Executors.newSingleThreadExecutor()
    private val activeHashTasks = ConcurrentHashMap<String, PendingHashTask>()

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            UPDATER_CHANNEL,
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "getUpdateCacheDir" -> {
                    try {
                        val dir = ensureUpdatesDir()
                        result.success(dir.canonicalPath)
                    } catch (e: Exception) {
                        result.error("UPDATE_DIR_ERROR", e.message, null)
                    }
                }

                "canRequestPackageInstalls" -> {
                    result.success(canInstallPackages())
                }

                "openInstallPermissionSettings" -> {
                    result.success(openUnknownSourcesSettings())
                }

                "computeSha256" -> {
                    val rawPath = call.argument<String>("path")
                    val taskId = call.argument<String>("taskId")?.trim().orEmpty().ifEmpty {
                        UUID.randomUUID().toString()
                    }
                    val trusted = resolveTrustedUpdateFile(rawPath, allowPart = true)
                    if (trusted == null || isDestroyed || isFinishing) {
                        result.success(null)
                        return@setMethodCallHandler
                    }
                    val replied = AtomicBoolean(false)
                    val replyOnce: (String?) -> Unit = { value ->
                        if (replied.compareAndSet(false, true)) {
                            runOnUiThread {
                                if (isDestroyed || isFinishing) {
                                    return@runOnUiThread
                                }
                                try {
                                    result.success(value)
                                } catch (_: Exception) {
                                }
                            }
                        }
                    }
                    val pendingRef = AtomicReference<PendingHashTask?>(null)
                    val futureTask = object : FutureTask<Unit>(
                        Callable<Unit> {
                            // 单例串行执行器：只允许在这里真正计算摘要，别的调用点必须先排队再执行。
                            replyOnce(computeSha256Hex(trusted))
                        },
                    ) {
                        override fun done() {
                            // 无论计算成功、抛异常还是被取消（含排队中尚未开始就被取消），
                            // 都必须精确摘除自己这一条；用 remove(key, value) 避免误删同 taskId 下后到的排队任务。
                            val running = pendingRef.get()
                            if (running != null) {
                                activeHashTasks.remove(taskId, running)
                            }
                            if (isCancelled) {
                                replyOnce(null)
                            }
                        }
                    }
                    val pending = PendingHashTask(futureTask, replyOnce)
                    pendingRef.set(pending)
                    // 必须先完成登记再交给执行器：done() 只可能在登记之后触发，绝无登记前完成的窗口。
                    activeHashTasks[taskId] = pending
                    try {
                        hashExecutor.execute(futureTask)
                    } catch (_: RejectedExecutionException) {
                        activeHashTasks.remove(taskId, pending)
                        replyOnce(null)
                    }
                }

                "cancelSha256" -> {
                    val taskId = call.argument<String>("taskId")?.trim().orEmpty()
                    val removed = if (taskId.isEmpty()) null else activeHashTasks.remove(taskId)
                    result.success(removed?.cancel() ?: false)
                }

                "installApk" -> {
                    val rawPath = call.argument<String>("path")
                    val trusted = resolveTrustedUpdateFile(rawPath, allowPart = false)
                    if (trusted == null) {
                        result.error("INVALID_PATH", "更新包路径不合法或不在安全缓存目录内。", null)
                        return@setMethodCallHandler
                    }
                    if (!canInstallPackages()) {
                        result.success("permission_required")
                        return@setMethodCallHandler
                    }
                    try {
                        val authority = "$packageName.update_file_provider"
                        val contentUri = FileProvider.getUriForFile(this, authority, trusted)
                        val intent = Intent(Intent.ACTION_VIEW).apply {
                            setDataAndType(contentUri, "application/vnd.android.package-archive")
                            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        }
                        startActivity(intent)
                        result.success("launched")
                    } catch (e: Exception) {
                        result.error("INSTALL_LAUNCH_FAILED", e.message, null)
                    }
                }

                else -> result.notImplemented()
            }
        }
    }

    override fun onDestroy() {
        activeHashTasks.values.forEach { it.future.cancel(true) }
        activeHashTasks.clear()
        hashExecutor.shutdownNow()
        super.onDestroy()
    }

    private fun ensureUpdatesDir(): File {
        val dir = File(cacheDir, UPDATES_DIR_NAME)
        if (!dir.exists()) {
            dir.mkdirs()
        }
        return dir
    }

    private fun canInstallPackages(): Boolean {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            packageManager.canRequestPackageInstalls()
        } else {
            true
        }
    }

    private fun openUnknownSourcesSettings(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) {
            return true
        }
        val pkgUri = Uri.parse("package:$packageName")
        try {
            val intent = Intent(
                Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                pkgUri,
            )
            startActivity(intent)
            return true
        } catch (_: Exception) {
            // 部分定制系统缺少未知来源直达页，降级打开本应用详情页供用户授权。
            return try {
                val fallback = Intent(
                    Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                    pkgUri,
                )
                startActivity(fallback)
                true
            } catch (_: Exception) {
                false
            }
        }
    }

    private fun resolveTrustedUpdateFile(rawPath: String?, allowPart: Boolean): File? {
        if (rawPath.isNullOrBlank() || rawPath.contains('\u0000')) {
            return null
        }
        return try {
            val root = ensureUpdatesDir().canonicalFile
            val candidate = File(rawPath).canonicalFile
            if (candidate.parentFile != root || !candidate.isFile) {
                return null
            }
            val size = candidate.length()
            if (size <= 0L || size > MAX_UPDATE_BYTES) {
                return null
            }
            val lower = candidate.name.lowercase()
            val validExt = lower.endsWith(".apk") || (allowPart && lower.endsWith(".apk.part"))
            if (!validExt) {
                return null
            }
            candidate
        } catch (_: Exception) {
            null
        }
    }

    private fun computeSha256Hex(file: File): String? {
        return try {
            val digest = MessageDigest.getInstance("SHA-256")
            val buffer = ByteArray(64 * 1024)
            var totalRead = 0L
            FileInputStream(file).use { input ->
                while (true) {
                    if (Thread.currentThread().isInterrupted) {
                        return null
                    }
                    val read = input.read(buffer)
                    if (read <= 0) break
                    totalRead += read.toLong()
                    if (totalRead > MAX_UPDATE_BYTES) {
                        return null
                    }
                    digest.update(buffer, 0, read)
                }
            }
            if (totalRead <= 0L) {
                return null
            }
            val bytes = digest.digest()
            val sb = StringBuilder(bytes.size * 2)
            for (b in bytes) {
                sb.append(String.format("%02x", b.toInt() and 0xff))
            }
            sb.toString()
        } catch (_: Exception) {
            null
        }
    }
}
