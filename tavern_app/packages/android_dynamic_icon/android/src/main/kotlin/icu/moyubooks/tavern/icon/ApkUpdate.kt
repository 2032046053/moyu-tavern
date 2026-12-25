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
import java.io.FileOutputStream
import java.io.IOException
import java.net.URL
import java.security.MessageDigest
import java.util.Locale
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean
import javax.net.ssl.HttpsURLConnection

class UpdateFileProvider : FileProvider()

private class DownloadCancelledException : RuntimeException("cancelled")
private class NonRetryableDownloadException(message: String) : RuntimeException(message)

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
        private const val MAX_CONSECUTIVE_FAILURES = 5
        private const val MAX_TOTAL_ATTEMPTS = 16
        private val RETRY_BACKOFF_MS = longArrayOf(1500L, 3000L, 5000L, 8000L, 12000L)
        private val CONTENT_RANGE_RE = Regex("""bytes\s+(\d+)-(\d+)/(\d+|\*)""", RegexOption.IGNORE_CASE)
    }

    private fun partFile(build: Int, hash: String): File =
        File(directory, "moyu-tavern-b$build-${hash.take(12)}.apk.part")

    private fun pruneStalePartFiles(keepName: String) {
        try {
            val files = directory.listFiles() ?: return
            for (f in files) {
                if (!f.isFile) continue
                val name = f.name
                if (name == keepName || name == apk.name) continue
                if (name.endsWith(".apk.part") || (name.startsWith("download-") && name.endsWith(".apk"))) {
                    f.delete()
                }
            }
        } catch (_: Exception) {
        }
    }

    private fun existingResumableBytes(build: Int, size: Int, hash: String): Long {
        val part = partFile(build, hash)
        if (!part.isFile) return 0L
        val len = part.length()
        return if (len in 1L..size.toLong()) len else 0L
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
                "getPartialBytes" -> {
                    val build = call.argument<Int>("build") ?: 0
                    val size = call.argument<Int>("size") ?: 0
                    val hash = call.argument<String>("hash") ?: ""
                    if (build <= 0 || size <= 0 || !hash.matches(Regex("[0-9a-f]{64}"))) {
                        result.success(0L)
                    } else if (isCachedApkValid(build, size, hash)) {
                        result.success(size.toLong())
                    } else {
                        result.success(existingResumableBytes(build, size, hash))
                    }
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
                    val deletePartial = call.argument<Boolean>("deletePartial") ?: false
                    cancelRequested.set(true)
                    try {
                        activeConnection?.disconnect()
                    } catch (_: Exception) {
                    }
                    if (deletePartial && activeBuild > 0 && activeHash.length == 64) {
                        try {
                            partFile(activeBuild, activeHash).delete()
                        } catch (_: Exception) {
                        }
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
                val savedBytes = existingResumableBytes(build, size, hash)
                emitEvent(
                    "onCancelled",
                    mapOf(
                        "build" to build,
                        "downloadedBytes" to savedBytes,
                        "totalBytes" to size.toLong(),
                        "resumable" to (savedBytes > 0L),
                    ),
                )
            } catch (e: Exception) {
                cancelNotification(NOTIF_PROGRESS_ID)
                val savedBytes = existingResumableBytes(build, size, hash)
                val resumable = savedBytes in 1L until size.toLong()
                showFailedNotification(build, savedBytes, size.toLong())
                val failureMsg = if (resumable) {
                    "传输中断（已保存 ${formatMegabytes(savedBytes)} / ${formatMegabytes(size.toLong())}），点击「继续下载」可从断点续传。"
                } else {
                    "下载或校验中断，请检查网络后重试。"
                }
                emitEvent(
                    "onFailed",
                    mapOf(
                        "build" to build,
                        "downloadedBytes" to savedBytes,
                        "totalBytes" to size.toLong(),
                        "resumable" to resumable,
                        "message" to failureMsg,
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
        retryingAttempt: Int = 0,
    ) {
        if (!canPostNotifications()) return
        ensureNotificationChannels()
        val permille = if (totalBytes > 0L) {
            ((downloadedBytes * 1000L) / totalBytes).toInt().coerceIn(0, 1000)
        } else {
            0
        }
        val percent = (permille / 10).coerceIn(0, 100)
        val contentText = when {
            verifying -> "正在校验安装包完整性（${formatMegabytes(totalBytes)}）…"
            retryingAttempt > 0 ->
                "网络波动，已保留 ${formatMegabytes(downloadedBytes)}，正在自动断点续传 ($retryingAttempt/$MAX_CONSECUTIVE_FAILURES)…"
            else -> {
                val speedPart = if (bytesPerSecond > 0L) " · ${formatSpeed(bytesPerSecond)}" else ""
                val etaPart = formatEta(totalBytes - downloadedBytes, bytesPerSecond)
                "已下载 ${formatMegabytes(downloadedBytes)} / ${formatMegabytes(totalBytes)}$speedPart$etaPart"
            }
        }
        val subText = when {
            verifying -> "校验中"
            retryingAttempt > 0 -> "重连中"
            else -> "$percent%"
        }
        val builder = NotificationCompat.Builder(context, CHANNEL_PROGRESS)
            .setSmallIcon(android.R.drawable.stat_sys_download)
            .setContentTitle("墨屿酒馆 · 正在后台更新 (Build #$build)")
            .setContentText(contentText)
            .setSubText(subText)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setSilent(true)
            .setPriority(NotificationCompat.PRIORITY_LOW)
            .setProgress(1000, permille, verifying || (downloadedBytes == 0L && retryingAttempt == 0))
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

    private fun showFailedNotification(
        build: Int,
        savedBytes: Long = 0L,
        totalBytes: Long = 0L,
    ) {
        cancelNotification(NOTIF_PROGRESS_ID)
        if (!canPostNotifications()) return
        ensureNotificationChannels()
        val resumable = savedBytes in 1L until totalBytes
        val title = if (resumable) {
            "墨屿酒馆 Build #$build 更新已暂停"
        } else {
            "墨屿酒馆 Build #$build 更新中断"
        }
        val body = if (resumable) {
            "已保留 ${formatMegabytes(savedBytes)} / ${formatMegabytes(totalBytes)} · 返回酒馆点击「继续下载」即可断点续传"
        } else {
            "请检查网络后返回酒馆重试下载"
        }
        val builder = NotificationCompat.Builder(context, CHANNEL_READY)
            .setSmallIcon(android.R.drawable.stat_notify_error)
            .setContentTitle(title)
            .setContentText(body)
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

    private fun formatEta(remainingBytes: Long, bytesPerSecond: Long): String {
        if (remainingBytes <= 0L || bytesPerSecond <= 0L) return ""
        val sec = (remainingBytes / bytesPerSecond).coerceAtLeast(1L)
        return when {
            sec < 60L -> " · 剩${sec}秒"
            sec < 3600L -> {
                val m = sec / 60L
                val s = sec % 60L
                if (s > 0L) " · 剩${m}分${s}秒" else " · 剩${m}分钟"
            }
            else -> ""
        }
    }

    private fun launch(intent: Intent) {
        context.startActivity(intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
    }

    private fun sleepWithCancel(durationMs: Long) {
        val deadline = SystemClock.elapsedRealtime() + durationMs
        while (SystemClock.elapsedRealtime() < deadline) {
            if (cancelRequested.get()) {
                throw DownloadCancelledException()
            }
            val remain = (deadline - SystemClock.elapsedRealtime()).coerceAtMost(150L)
            if (remain > 0L) {
                try {
                    Thread.sleep(remain)
                } catch (_: InterruptedException) {
                    if (cancelRequested.get()) throw DownloadCancelledException()
                    break
                }
            }
        }
    }

    private fun verifyFileIntegrity(file: File, build: Int, size: Int, hash: String): Boolean {
        if (!file.isFile || file.length() != size.toLong()) return false
        val digest = MessageDigest.getInstance("SHA-256")
        file.inputStream().use { input ->
            val buf = ByteArray(65536)
            while (true) {
                if (cancelRequested.get()) throw DownloadCancelledException()
                val n = input.read(buf)
                if (n < 0) break
                digest.update(buf, 0, n)
            }
        }
        val actualHash = digest.digest().joinToString("") { "%02x".format(it) }
        if (actualHash != hash) return false
        val info = context.packageManager.getPackageArchiveInfo(file.path, 0) ?: return false
        return info.packageName == context.packageName && version(info) == build.toLong()
    }

    private fun isValidContentRange(header: String?, expectedStart: Long, expectedTotal: Long): Boolean {
        if (header.isNullOrBlank()) return false
        val match = CONTENT_RANGE_RE.find(header.trim()) ?: return false
        val start = match.groupValues[1].toLongOrNull() ?: return false
        val totalStr = match.groupValues[3]
        if (start != expectedStart) return false
        if (totalStr != "*") {
            val total = totalStr.toLongOrNull() ?: return false
            if (total != expectedTotal) return false
        }
        return true
    }

    private fun download(build: Int, size: Int, hash: String, reportToSystem: Boolean) {
        require(build > 0 && size > 0 && hash.matches(Regex("[0-9a-f]{64}")))
        directory.mkdirs()
        val part = partFile(build, hash)
        pruneStalePartFiles(part.name)

        val expectedSize = size.toLong()
        val targetUrl = URL("https://tavern.moyubooks.icu/api/app/android/releases/$build/$hash.apk")
        var integrityRetries = 0

        while (true) {
            if (cancelRequested.get()) throw DownloadCancelledException()

            var existing = if (part.isFile) part.length() else 0L
            if (existing > expectedSize) {
                part.delete()
                existing = 0L
            }

            if (reportToSystem) {
                showProgressNotification(build, existing, expectedSize, 0L)
                emitEvent(
                    "onProgress",
                    mapOf(
                        "build" to build,
                        "downloadedBytes" to existing,
                        "totalBytes" to expectedSize,
                        "bytesPerSecond" to 0L,
                        "stage" to "downloading",
                    ),
                )
            }

            var consecutiveFailures = 0
            var totalAttempts = 0
            var smoothedSpeed = 0.0

            while (existing < expectedSize) {
                if (cancelRequested.get()) throw DownloadCancelledException()
                totalAttempts++
                if (totalAttempts > MAX_TOTAL_ATTEMPTS) {
                    throw IOException("超过最大续传重连次数")
                }

                val beforeAttempt = existing
                var connection: HttpsURLConnection? = null
                try {
                    connection = (targetUrl.openConnection() as HttpsURLConnection).apply {
                        connectTimeout = 15000
                        readTimeout = 30000
                        instanceFollowRedirects = false
                        setRequestProperty("User-Agent", "MoyuTavern-Android/0.2")
                        // 禁用自动透明 gzip，保证 Content-Range 与本地字节偏移严格 1:1 对齐
                        setRequestProperty("Accept-Encoding", "identity")
                        if (existing > 0L) {
                            setRequestProperty("Range", "bytes=$existing-")
                        }
                    }
                    activeConnection = connection

                    val code = connection.responseCode
                    val appendMode: Boolean
                    when {
                        existing > 0L && code == 206 -> {
                            val cr = connection.getHeaderField("Content-Range")
                            if (!isValidContentRange(cr, existing, expectedSize)) {
                                throw IOException("Content-Range 不匹配: $cr")
                            }
                            appendMode = true
                        }
                        code == 200 -> {
                            // 服务端或代理忽略 Range 返回全量 200 时自动截断从 0 写入，避免错位拼接
                            existing = 0L
                            appendMode = false
                        }
                        existing > 0L && code == 416 -> {
                            if (part.isFile && part.length() == expectedSize) {
                                existing = expectedSize
                                break
                            }
                            part.delete()
                            existing = 0L
                            continue
                        }
                        code in 400..499 && code != 408 && code != 429 -> {
                            throw NonRetryableDownloadException("HTTP $code")
                        }
                        else -> {
                            throw IOException("HTTP $code")
                        }
                    }

                    var lastTickMs = SystemClock.elapsedRealtime()
                    var lastTickBytes = existing

                    connection.inputStream.use { input ->
                        FileOutputStream(part, appendMode).use { output ->
                            val buffer = ByteArray(65536)
                            while (true) {
                                if (cancelRequested.get()) {
                                    output.flush()
                                    throw DownloadCancelledException()
                                }
                                val count = input.read(buffer)
                                if (count < 0) break
                                if (count == 0) continue
                                existing += count
                                if (existing > expectedSize) {
                                    part.delete()
                                    throw IOException("下载体积超出预期")
                                }
                                output.write(buffer, 0, count)

                                if (reportToSystem) {
                                    val now = SystemClock.elapsedRealtime()
                                    val elapsed = now - lastTickMs
                                    if (elapsed >= 350L) {
                                        val deltaBytes = (existing - lastTickBytes).coerceAtLeast(0L)
                                        val instantSpeed = deltaBytes * 1000.0 / elapsed.toDouble()
                                        smoothedSpeed = if (smoothedSpeed <= 0.0) {
                                            instantSpeed
                                        } else {
                                            smoothedSpeed * 0.62 + instantSpeed * 0.38
                                        }
                                        val speedLong = smoothedSpeed.toLong().coerceAtLeast(0L)
                                        showProgressNotification(build, existing, expectedSize, speedLong)
                                        emitEvent(
                                            "onProgress",
                                            mapOf(
                                                "build" to build,
                                                "downloadedBytes" to existing,
                                                "totalBytes" to expectedSize,
                                                "bytesPerSecond" to speedLong,
                                                "stage" to "downloading",
                                            ),
                                        )
                                        lastTickMs = now
                                        lastTickBytes = existing
                                    }
                                }
                            }
                            output.flush()
                        }
                    }

                    if (existing < expectedSize) {
                        // 流提前 EOF（常见于弱网/切网被代理掐断）：保留已落盘分片并自动 Range 续传
                        throw IOException("传输提前结束 ($existing/$expectedSize)")
                    }
                } catch (e: DownloadCancelledException) {
                    throw e
                } catch (e: NonRetryableDownloadException) {
                    throw e
                } catch (e: Exception) {
                    if (cancelRequested.get()) throw DownloadCancelledException()
                    // 同步磁盘实际已写入的精确字节偏移，确保下次 Range 绝对无错位
                    existing = if (part.isFile) part.length().coerceAtMost(expectedSize) else 0L
                    if (existing > beforeAttempt) {
                        // 本次连接确实推进了下载进度，重置连续失败计数，允许弱网多段接力下完
                        consecutiveFailures = 1
                    } else {
                        consecutiveFailures++
                    }
                    if (consecutiveFailures > MAX_CONSECUTIVE_FAILURES || totalAttempts >= MAX_TOTAL_ATTEMPTS) {
                        throw e
                    }
                    val backoffMs = RETRY_BACKOFF_MS[(consecutiveFailures - 1).coerceIn(0, RETRY_BACKOFF_MS.lastIndex)]
                    if (reportToSystem) {
                        showProgressNotification(
                            build,
                            existing,
                            expectedSize,
                            0L,
                            retryingAttempt = consecutiveFailures,
                        )
                        emitEvent(
                            "onProgress",
                            mapOf(
                                "build" to build,
                                "downloadedBytes" to existing,
                                "totalBytes" to expectedSize,
                                "bytesPerSecond" to 0L,
                                "stage" to "retrying",
                                "retryAttempt" to consecutiveFailures,
                                "maxRetries" to MAX_CONSECUTIVE_FAILURES,
                            ),
                        )
                    }
                    sleepWithCancel(backoffMs)
                } finally {
                    try {
                        connection?.disconnect()
                    } catch (_: Exception) {
                    }
                    if (activeConnection === connection) {
                        activeConnection = null
                    }
                }
            }

            if (reportToSystem) {
                showProgressNotification(
                    build,
                    expectedSize,
                    expectedSize,
                    smoothedSpeed.toLong().coerceAtLeast(0L),
                    verifying = true,
                )
                emitEvent(
                    "onProgress",
                    mapOf(
                        "build" to build,
                        "downloadedBytes" to expectedSize,
                        "totalBytes" to expectedSize,
                        "bytesPerSecond" to smoothedSpeed.toLong().coerceAtLeast(0L),
                        "stage" to "verifying",
                    ),
                )
            }

            if (verifyFileIntegrity(part, build, size, hash)) {
                if (apk.exists()) {
                    apk.delete()
                }
                require(part.renameTo(apk))
                return
            }

            // 完整文件校验不通过（极罕见分片损坏），清理损坏分片并自动重新完整下载一次
            part.delete()
            integrityRetries++
            if (integrityRetries > 1) {
                throw NonRetryableDownloadException("安装包完整性校验失败")
            }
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
