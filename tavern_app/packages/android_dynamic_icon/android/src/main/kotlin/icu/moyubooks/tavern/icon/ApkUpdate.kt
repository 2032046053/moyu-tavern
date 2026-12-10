package icu.moyubooks.tavern.icon

import android.Manifest
import android.app.Activity
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageInfo
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.provider.Settings
import androidx.core.app.ActivityCompat
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.net.URL
import java.security.MessageDigest
import java.util.Locale
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean
import javax.net.ssl.HttpsURLConnection

class UpdateFileProvider : FileProvider()

private class DownloadCancelledException : RuntimeException("cancelled")

internal class ApkUpdate(
    private val context: Context,
    private val channel: MethodChannel,
    private val activityProvider: () -> Activity?,
) {
    private val worker = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())
    private val directory get() = File(context.cacheDir, "updates")
    private val apk get() = File(directory, "moyu-tavern.apk")

    private val isDownloading = AtomicBoolean(false)
    private val cancelRequested = AtomicBoolean(false)
    @Volatile
    private var activeBuild: Int = -1
    @Volatile
    private var activeHash: String = ""
    @Volatile
    private var activeConnection: HttpsURLConnection? = null

    companion object {
        private const val CHANNEL_PROGRESS = "moyu_apk_update_progress"
        private const val CHANNEL_READY = "moyu_apk_update_ready"
        private const val NOTIF_PROGRESS_ID = 3001
        private const val NOTIF_READY_ID = 3002
        private const val REQ_POST_NOTIFICATIONS = 3009
    }

    @Suppress("DEPRECATION")
    private fun version(info: PackageInfo): Long =
        if (Build.VERSION.SDK_INT >= 28) info.longVersionCode else info.versionCode.toLong()

    fun handle(call: MethodCall, result: MethodChannel.Result) {
        try {
            when (call.method) {
                "installedBuild" -> result.success(
                    version(context.packageManager.getPackageInfo(context.packageName, 0))
                )
                "requestNotificationPermission" -> {
                    result.success(ensureNotificationPermission())
                }
                "startBackgroundDownload" -> {
                    val build = call.argument<Int>("build")!!
                    val size = call.argument<Int>("size")!!
                    val hash = call.argument<String>("hash")!!
                    require(build > 0 && size > 0 && hash.matches(Regex("[0-9a-f]{64}")))
                    startBackgroundDownload(build, size, hash)
                    result.success(true)
                }
                "cancelDownload" -> {
                    cancelRequested.set(true)
                    try {
                        activeConnection?.disconnect()
                    } catch (_: Exception) {
                    }
                    cancelNotification(NOTIF_PROGRESS_ID)
                    result.success(true)
                }
                "download" -> {
                    val build = call.argument<Int>("build")!!
                    val size = call.argument<Int>("size")!!
                    val hash = call.argument<String>("hash")!!
                    worker.execute {
                        try {
                            download(build, size, hash, reportToSystem = true)
                            main.post { result.success(null) }
                        } catch (e: Exception) {
                            main.post {
                                result.error("download", "下载或校验失败，请重新检查版本后再试。", null)
                            }
                        }
                    }
                }
                "install" -> {
                    require(apk.isFile)
                    cancelNotification(NOTIF_READY_ID)
                    if (Build.VERSION.SDK_INT >= 26 && !context.packageManager.canRequestPackageInstalls()) {
                        launch(
                            Intent(
                                Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                                Uri.parse("package:" + context.packageName),
                            )
                        )
                        result.success(false)
                    } else {
                        launch(buildInstallIntent())
                        result.success(true)
                    }
                }
                else -> result.notImplemented()
            }
        } catch (e: Exception) {
            result.error("update", "无法打开系统安装程序，请检查安装权限后重试。", null)
        }
    }

    private fun startBackgroundDownload(build: Int, size: Int, hash: String) {
        // 相同版本已在下载中则复用现有后台任务，避免重复下载
        if (isDownloading.get() && activeBuild == build && activeHash == hash) {
            return
        }
        if (isDownloading.get()) {
            cancelRequested.set(true)
            try {
                activeConnection?.disconnect()
            } catch (_: Exception) {
            }
        }
        activeBuild = build
        activeHash = hash
        cancelRequested.set(false)
        ensureNotificationPermission()
        ensureNotificationChannels()

        worker.execute {
            if (!isDownloading.compareAndSet(false, true)) {
                return@execute
            }
            try {
                // 若此前已完整下载并通过 SHA-256 校验，直接复用秒速弹出安装提示
                if (isCachedApkValid(build, size, hash)) {
                    showReadyNotification(build, size.toLong())
                    emitEvent(
                        "onCompleted",
                        mapOf("build" to build, "size" to size, "hash" to hash),
                    )
                    return@execute
                }
                download(build, size, hash, reportToSystem = true)
                showReadyNotification(build, size.toLong())
                emitEvent(
                    "onCompleted",
                    mapOf("build" to build, "size" to size, "hash" to hash),
                )
            } catch (_: DownloadCancelledException) {
                cancelNotification(NOTIF_PROGRESS_ID)
                emitEvent("onCancelled", mapOf("build" to build))
            } catch (e: Exception) {
                cancelNotification(NOTIF_PROGRESS_ID)
                showFailedNotification(build)
                emitEvent(
                    "onFailed",
                    mapOf(
                        "build" to build,
                        "message" to "下载或校验中断，请检查网络后重试。",
                    ),
                )
            } finally {
                activeConnection = null
                isDownloading.set(false)
            }
        }
    }

    private fun isCachedApkValid(build: Int, size: Int, hash: String): Boolean {
        return try {
            if (!apk.isFile || apk.length() != size.toLong()) return false
            val digest = MessageDigest.getInstance("SHA-256")
            apk.inputStream().use { input ->
                val buf = ByteArray(65536)
                while (true) {
                    val n = input.read(buf)
                    if (n < 0) break
                    digest.update(buf, 0, n)
                }
            }
            if (digest.digest().joinToString("") { "%02x".format(it) } != hash) return false
            val info = context.packageManager.getPackageArchiveInfo(apk.path, 0) ?: return false
            info.packageName == context.packageName && version(info) == build.toLong()
        } catch (_: Exception) {
            false
        }
    }

    private fun ensureNotificationPermission(): Boolean {
        if (Build.VERSION.SDK_INT < 33) return true
        val granted = ContextCompat.checkSelfPermission(
            context,
            Manifest.permission.POST_NOTIFICATIONS,
        ) == PackageManager.PERMISSION_GRANTED
        if (!granted) {
            val act = activityProvider()
            if (act != null) {
                main.post {
                    try {
                        ActivityCompat.requestPermissions(
                            act,
                            arrayOf(Manifest.permission.POST_NOTIFICATIONS),
                            REQ_POST_NOTIFICATIONS,
                        )
                    } catch (_: Exception) {
                    }
                }
            }
        }
        return granted
    }

    private fun canPostNotifications(): Boolean {
        if (Build.VERSION.SDK_INT >= 33) {
            val granted = ContextCompat.checkSelfPermission(
                context,
                Manifest.permission.POST_NOTIFICATIONS,
            ) == PackageManager.PERMISSION_GRANTED
            if (!granted) return false
        }
        return try {
            NotificationManagerCompat.from(context).areNotificationsEnabled()
        } catch (_: Exception) {
            false
        }
    }

    private fun ensureNotificationChannels() {
        if (Build.VERSION.SDK_INT < 26) return
        val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
            ?: return
        val progressChannel = NotificationChannel(
            CHANNEL_PROGRESS,
            "应用后台更新进度",
            NotificationManager.IMPORTANCE_LOW,
        ).apply {
            description = "显示墨屿酒馆新版本下载进度与当前下载速度"
            setSound(null, null)
            enableVibration(false)
            setShowBadge(false)
        }
        val readyChannel = NotificationChannel(
            CHANNEL_READY,
            "新版本安装提醒",
            NotificationManager.IMPORTANCE_DEFAULT,
        ).apply {
            description = "墨屿酒馆新版本下载完成后提醒安装"
        }
        manager.createNotificationChannel(progressChannel)
        manager.createNotificationChannel(readyChannel)
    }

    private fun pendingFlags(): Int =
        if (Build.VERSION.SDK_INT >= 23) {
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        } else {
            PendingIntent.FLAG_UPDATE_CURRENT
        }

    private fun buildAppLaunchPendingIntent(): PendingIntent? {
        val launchIntent = context.packageManager.getLaunchIntentForPackage(context.packageName)
            ?.apply {
                addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP)
            } ?: return null
        return PendingIntent.getActivity(context, 3011, launchIntent, pendingFlags())
    }

    private fun buildInstallIntent(): Intent {
        val uri = FileProvider.getUriForFile(context, context.packageName + ".updates", apk)
        return Intent(Intent.ACTION_VIEW)
            .setDataAndType(uri, "application/vnd.android.package-archive")
            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
    }

    private fun buildReadyPendingIntent(): PendingIntent? {
        val canDirectInstall = Build.VERSION.SDK_INT < 26 ||
            context.packageManager.canRequestPackageInstalls()
        if (canDirectInstall && apk.isFile) {
            return PendingIntent.getActivity(context, 3012, buildInstallIntent(), pendingFlags())
        }
        return buildAppLaunchPendingIntent()
    }

    private fun showProgressNotification(
        build: Int,
        downloadedBytes: Long,
        totalBytes: Long,
        bytesPerSecond: Long,
        verifying: Boolean = false,
    ) {
        if (!canPostNotifications()) return
        ensureNotificationChannels()
        val permille = if (totalBytes > 0L) {
            ((downloadedBytes * 1000L) / totalBytes).toInt().coerceIn(0, 1000)
        } else {
            0
        }
        val percent = (permille / 10).coerceIn(0, 100)
        val contentText = if (verifying) {
            "正在校验安装包完整性（${formatMegabytes(totalBytes)}）…"
        } else {
            val speedPart = if (bytesPerSecond > 0L) " · ${formatSpeed(bytesPerSecond)}" else ""
            "已下载 ${formatMegabytes(downloadedBytes)} / ${formatMegabytes(totalBytes)}$speedPart"
        }
        val builder = NotificationCompat.Builder(context, CHANNEL_PROGRESS)
            .setSmallIcon(android.R.drawable.stat_sys_download)
            .setContentTitle("墨屿酒馆 · 正在后台更新 (Build #$build)")
            .setContentText(contentText)
            .setSubText(if (verifying) "校验中" else "$percent%")
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setSilent(true)
            .setPriority(NotificationCompat.PRIORITY_LOW)
            .setProgress(1000, permille, verifying || downloadedBytes == 0L)
        buildAppLaunchPendingIntent()?.let { builder.setContentIntent(it) }
        try {
            NotificationManagerCompat.from(context).notify(NOTIF_PROGRESS_ID, builder.build())
        } catch (_: SecurityException) {
        } catch (_: Exception) {
        }
    }

    private fun showReadyNotification(build: Int, totalBytes: Long) {
        cancelNotification(NOTIF_PROGRESS_ID)
        if (!canPostNotifications()) return
        ensureNotificationChannels()
        val builder = NotificationCompat.Builder(context, CHANNEL_READY)
            .setSmallIcon(android.R.drawable.stat_sys_download_done)
            .setContentTitle("墨屿酒馆 Build #$build 已下载完成")
            .setContentText("共 ${formatMegabytes(totalBytes)} · 点击立即安装新版本")
            .setAutoCancel(true)
            .setPriority(NotificationCompat.PRIORITY_DEFAULT)
        buildReadyPendingIntent()?.let { builder.setContentIntent(it) }
        try {
            NotificationManagerCompat.from(context).notify(NOTIF_READY_ID, builder.build())
        } catch (_: SecurityException) {
        } catch (_: Exception) {
        }
    }

    private fun showFailedNotification(build: Int) {
        cancelNotification(NOTIF_PROGRESS_ID)
        if (!canPostNotifications()) return
        ensureNotificationChannels()
        val builder = NotificationCompat.Builder(context, CHANNEL_READY)
            .setSmallIcon(android.R.drawable.stat_notify_error)
            .setContentTitle("墨屿酒馆 Build #$build 更新中断")
            .setContentText("请检查网络后返回酒馆重试下载")
            .setAutoCancel(true)
            .setPriority(NotificationCompat.PRIORITY_DEFAULT)
        buildAppLaunchPendingIntent()?.let { builder.setContentIntent(it) }
        try {
            NotificationManagerCompat.from(context).notify(NOTIF_READY_ID, builder.build())
        } catch (_: SecurityException) {
        } catch (_: Exception) {
        }
    }

    private fun cancelNotification(id: Int) {
        try {
            NotificationManagerCompat.from(context).cancel(id)
        } catch (_: Exception) {
        }
    }

    private fun emitEvent(method: String, payload: Map<String, Any>) {
        main.post {
            try {
                channel.invokeMethod(method, payload)
            } catch (_: Exception) {
            }
        }
    }

    private fun formatMegabytes(bytes: Long): String {
        val mb = bytes.coerceAtLeast(0L).toDouble() / 1_048_576.0
        return String.format(Locale.US, "%.1f MB", mb)
    }

    private fun formatSpeed(bytesPerSecond: Long): String {
        val bps = bytesPerSecond.coerceAtLeast(0L).toDouble()
        return if (bps >= 1_048_576.0) {
            String.format(Locale.US, "%.1f MB/s", bps / 1_048_576.0)
        } else {
            val kb = (bps / 1024.0).coerceAtLeast(1.0)
            String.format(Locale.US, "%.0f KB/s", kb)
        }
    }

    private fun launch(intent: Intent) {
        context.startActivity(intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
    }

    private fun download(build: Int, size: Int, hash: String, reportToSystem: Boolean) {
        require(build > 0 && size > 0 && hash.matches(Regex("[0-9a-f]{64}")))
        directory.mkdirs()
        val temporary = File.createTempFile("download-", ".apk", directory)
        val connection = URL("https://tavern.moyubooks.icu/api/app/android/releases/$build/$hash.apk")
            .openConnection() as HttpsURLConnection
        activeConnection = connection
        try {
            if (reportToSystem) {
                showProgressNotification(build, 0L, size.toLong(), 0L)
                emitEvent(
                    "onProgress",
                    mapOf(
                        "build" to build,
                        "downloadedBytes" to 0L,
                        "totalBytes" to size.toLong(),
                        "bytesPerSecond" to 0L,
                        "stage" to "downloading",
                    ),
                )
            }
            connection.connectTimeout = 15000
            connection.readTimeout = 30000
            connection.instanceFollowRedirects = false
            require(connection.responseCode == 200)
            val digest = MessageDigest.getInstance("SHA-256")
            var total = 0L
            var lastTickMs = SystemClock.elapsedRealtime()
            var lastTickBytes = 0L
            var smoothedSpeed = 0.0

            connection.inputStream.use { input ->
                temporary.outputStream().use { output ->
                    val buffer = ByteArray(65536)
                    while (true) {
                        if (cancelRequested.get()) {
                            throw DownloadCancelledException()
                        }
                        val count = input.read(buffer)
                        if (count < 0) break
                        total += count
                        require(total <= size)
                        digest.update(buffer, 0, count)
                        output.write(buffer, 0, count)

                        if (reportToSystem) {
                            val now = SystemClock.elapsedRealtime()
                            val elapsed = now - lastTickMs
                            if (elapsed >= 350L) {
                                val deltaBytes = (total - lastTickBytes).coerceAtLeast(0L)
                                val instantSpeed = deltaBytes * 1000.0 / elapsed.toDouble()
                                smoothedSpeed = if (smoothedSpeed <= 0.0) {
                                    instantSpeed
                                } else {
                                    smoothedSpeed * 0.62 + instantSpeed * 0.38
                                }
                                val speedLong = smoothedSpeed.toLong().coerceAtLeast(0L)
                                showProgressNotification(build, total, size.toLong(), speedLong)
                                emitEvent(
                                    "onProgress",
                                    mapOf(
                                        "build" to build,
                                        "downloadedBytes" to total,
                                        "totalBytes" to size.toLong(),
                                        "bytesPerSecond" to speedLong,
                                        "stage" to "downloading",
                                    ),
                                )
                                lastTickMs = now
                                lastTickBytes = total
                            }
                        }
                    }
                    require(total == size.toLong())
                }
            }

            if (reportToSystem) {
                showProgressNotification(
                    build,
                    total,
                    size.toLong(),
                    smoothedSpeed.toLong().coerceAtLeast(0L),
                    verifying = true,
                )
                emitEvent(
                    "onProgress",
                    mapOf(
                        "build" to build,
                        "downloadedBytes" to total,
                        "totalBytes" to size.toLong(),
                        "bytesPerSecond" to smoothedSpeed.toLong().coerceAtLeast(0L),
                        "stage" to "verifying",
                    ),
                )
            }

            require(digest.digest().joinToString("") { "%02x".format(it) } == hash)
            val info = requireNotNull(context.packageManager.getPackageArchiveInfo(temporary.path, 0))
            require(info.packageName == context.packageName && version(info) == build.toLong())
            if (apk.exists()) {
                apk.delete()
            }
            require(temporary.renameTo(apk))
        } finally {
            connection.disconnect()
            temporary.delete()
        }
    }

    fun close() {
        cancelRequested.set(true)
        try {
            activeConnection?.disconnect()
        } catch (_: Exception) {
        }
        worker.shutdownNow()
    }
}
