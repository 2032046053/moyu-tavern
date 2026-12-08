package icu.moyubooks.tavern.icon

import android.content.Context
import android.content.Intent
import android.content.pm.PackageInfo
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import androidx.core.content.FileProvider
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.net.URL
import java.security.MessageDigest
import java.util.concurrent.Executors
import javax.net.ssl.HttpsURLConnection

class UpdateFileProvider : FileProvider()

internal class ApkUpdate(private val context: Context) {
    private val worker = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())
    private val directory get() = File(context.cacheDir, "updates")
    private val apk get() = File(directory, "moyu-tavern.apk")

    @Suppress("DEPRECATION")
    private fun version(info: PackageInfo): Long =
        if (Build.VERSION.SDK_INT >= 28) info.longVersionCode else info.versionCode.toLong()

    fun handle(call: MethodCall, result: MethodChannel.Result) {
        try {
            when (call.method) {
                "installedBuild" -> result.success(version(context.packageManager.getPackageInfo(context.packageName, 0)))
                "download" -> {
                    val build = call.argument<Int>("build")!!
                    val size = call.argument<Int>("size")!!
                    val hash = call.argument<String>("hash")!!
                    worker.execute {
                        try {
                            download(build, size, hash)
                            main.post { result.success(null) }
                        } catch (e: Exception) {
                            main.post { result.error("download", "下载或校验失败，请重新检查版本后再试。", null) }
                        }
                    }
                }
                "install" -> {
                    require(apk.isFile)
                    if (Build.VERSION.SDK_INT >= 26 && !context.packageManager.canRequestPackageInstalls()) {
                        launch(Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:" + context.packageName)))
                        result.success(false)
                    } else {
                        val uri = FileProvider.getUriForFile(context, context.packageName + ".updates", apk)
                        launch(Intent(Intent.ACTION_VIEW).setDataAndType(uri, "application/vnd.android.package-archive")
                            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION))
                        result.success(true)
                    }
                }
                else -> result.notImplemented()
            }
        } catch (e: Exception) {
            result.error("update", "无法打开系统安装程序，请检查安装权限后重试。", null)
        }
    }

    private fun launch(intent: Intent) {
        context.startActivity(intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
    }

    private fun download(build: Int, size: Int, hash: String) {
        require(build > 0 && size > 0 && hash.matches(Regex("[0-9a-f]{64}")))
        directory.mkdirs()
        val temporary = File.createTempFile("download-", ".apk", directory)
        val connection = URL("https://tavern.moyubooks.icu/api/app/android/releases/$build/$hash.apk")
            .openConnection() as HttpsURLConnection
        try {
            connection.connectTimeout = 15000
            connection.readTimeout = 30000
            connection.instanceFollowRedirects = false
            require(connection.responseCode == 200)
            val digest = MessageDigest.getInstance("SHA-256")
            connection.inputStream.use { input ->
                temporary.outputStream().use { output ->
                    val buffer = ByteArray(65536)
                    var total = 0L
                    while (true) {
                        val count = input.read(buffer)
                        if (count < 0) break
                        total += count
                        require(total <= size)
                        digest.update(buffer, 0, count)
                        output.write(buffer, 0, count)
                    }
                    require(total == size.toLong())
                }
            }
            require(digest.digest().joinToString("") { "%02x".format(it) } == hash)
            val info = requireNotNull(context.packageManager.getPackageArchiveInfo(temporary.path, 0))
            require(info.packageName == context.packageName && version(info) == build.toLong())
            require(temporary.renameTo(apk))
        } finally {
            connection.disconnect()
            temporary.delete()
        }
    }

    fun close() { worker.shutdown() }
}
