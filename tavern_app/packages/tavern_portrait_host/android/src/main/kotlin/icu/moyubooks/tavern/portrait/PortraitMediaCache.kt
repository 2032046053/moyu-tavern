package icu.moyubooks.tavern.portrait

import okhttp3.Cache
import okhttp3.CacheControl
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.IOException
import java.util.concurrent.TimeUnit

/** 图片、视频及 Live2D 共用的持久化 HTTP 缓存，按完整 URL 与响应 Vary 区分资源。 */
internal class PortraitMediaCache(
    directory: File,
    val maxBytes: Long = 512L * 1024 * 1024,
) : AutoCloseable {
    private val cache = Cache(File(directory, "http"), maxBytes)
    private val playbackDirectory = File(directory, "playback")
    private val downloadLocks = Array(64) { Any() }
    private val client = OkHttpClient.Builder()
        .cache(cache)
        .connectTimeout(15, TimeUnit.SECONDS)
        .readTimeout(30, TimeUnit.SECONDS)
        .addNetworkInterceptor { chain ->
            val response = chain.proceed(chain.request())
            // 未声明策略的公开媒体缓存一天；保留服务器的禁缓存、有效期和校验策略。
            if (response.isSuccessful && response.header("Cache-Control") == null &&
                response.header("Expires") == null &&
                chain.request().header("Authorization") == null &&
                chain.request().header("Cookie") == null &&
                response.header("Set-Cookie") == null
            ) {
                response.newBuilder().header("Cache-Control", "public, max-age=86400").build()
            } else {
                response
            }
        }
        .build()

    init {
        playbackDirectory.mkdirs()
        // 上次进程异常退出可能留下尚未交给播放器的临时文件。
        playbackDirectory.listFiles()?.forEach { it.delete() }
    }

    fun open(url: String, headers: Map<String, String> = emptyMap()): Response {
        val builder = Request.Builder().url(url)
        headers.forEach { (name, value) -> builder.header(name, value) }
        val request = builder.build()
        val response = try {
            client.newCall(request).execute()
        } catch (error: IOException) {
            val cached = offlineResponse(request)
            if (cached != null) return cached
            throw error
        }
        if (response.isSuccessful) return response
        val status = response.code
        response.close()
        // 服务器故障时仍可展示此前完整缓存的资源；删除或拒绝访问立即生效。
        if (status < 500) throw IOException("媒体请求失败 ($status)")
        return offlineResponse(request) ?: throw IOException("媒体暂时无法加载")
    }

    private fun offlineResponse(request: Request): Response? {
        val response = client.newCall(
            request.newBuilder().cacheControl(CacheControl.FORCE_CACHE).build(),
        ).execute()
        if (response.isSuccessful) return response
        response.close()
        return null
    }

    fun imageBytes(url: String): ByteArray = synchronized(downloadLock(url)) {
        open(url).use { response ->
            val body = response.body ?: throw IOException("媒体内容为空")
            val maximum = 32L * 1024 * 1024
            if (body.contentLength() > maximum) throw IOException("图片超出缓存单文件限制")
            val output = ByteArrayOutputStream()
            body.byteStream().use { input ->
                val buffer = ByteArray(64 * 1024)
                var total = 0L
                while (true) {
                    val count = input.read(buffer)
                    if (count < 0) break
                    total += count
                    if (total > maximum) throw IOException("图片超出缓存单文件限制")
                    output.write(buffer, 0, count)
                }
            }
            output.toByteArray()
        }
    }

    /** 播放器拿到文件描述符后即可删除副本，媒体原文持续保存在有容量上限的 HTTP 缓存中。 */
    fun videoFile(url: String): File = synchronized(downloadLock(url)) {
        val file = File.createTempFile("video-", ".media", playbackDirectory)
        try {
            open(url).use { response ->
                val body = response.body ?: throw IOException("媒体内容为空")
                val maximum = 128L * 1024 * 1024
                if (body.contentLength() > maximum) throw IOException("视频超出缓存单文件限制")
                body.byteStream().use { input ->
                    file.outputStream().use { output ->
                        val buffer = ByteArray(64 * 1024)
                        var total = 0L
                        while (true) {
                            val count = input.read(buffer)
                            if (count < 0) break
                            total += count
                            if (total > maximum) throw IOException("视频超出缓存单文件限制")
                            output.write(buffer, 0, count)
                        }
                    }
                }
            }
            file
        } catch (error: Exception) {
            file.delete()
            throw error
        }
    }

    private fun downloadLock(url: String): Any =
        downloadLocks[(url.hashCode() and Int.MAX_VALUE) % downloadLocks.size]

    fun size(): Long {
        cache.flush()
        return cache.size()
    }

    fun clear() = cache.evictAll()

    override fun close() = cache.close()
}
