package icu.moyubooks.tavern.portrait

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.Color
import android.graphics.Matrix
import android.graphics.Outline
import android.graphics.SurfaceTexture
import android.media.AudioAttributes
import android.media.MediaPlayer
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.view.Gravity
import android.view.Surface
import android.view.TextureView
import android.view.View
import android.view.ViewOutlineProvider
import android.webkit.JavascriptInterface
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.FrameLayout
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory
import org.json.JSONObject
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.FilterInputStream
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.Executors
import java.util.concurrent.ExecutorService

/**
 * 墨屿酒馆 Android 原生动态立绘插件：
 * 1. icu.moyubooks.tavern/portrait_video：基于 TextureView + MediaPlayer 的硬件加速静音无缝循环 MP4 渲染视图
 * 2. icu.moyubooks.tavern/portrait_live2d：基于透明 WebView 的真 Live2D Cubism (.moc3) WebGL 渲染视图与双向 JS 桥
 */
class TavernPortraitHostPlugin : FlutterPlugin {
    private var cacheChannel: MethodChannel? = null
    private var ttsChannel: MethodChannel? = null
    private var ttsPlayer: MediaPlayer? = null
    private var ttsPlaySerial: Long = 0L
    private val ttsLock = Any()

    companion object {
        private var sharedCache: PortraitMediaCache? = null
        private val workers = Executors.newFixedThreadPool(4)

        @Synchronized
        private fun mediaCache(context: Context): PortraitMediaCache {
            return sharedCache ?: PortraitMediaCache(
                File(context.applicationContext.cacheDir, "portrait_media"),
            ).also { sharedCache = it }
        }
    }

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        val registry = binding.platformViewRegistry
        val messenger = binding.binaryMessenger
        val cache = mediaCache(binding.applicationContext)
        val main = Handler(Looper.getMainLooper())
        cacheChannel = MethodChannel(messenger, "icu.moyubooks.tavern/portrait_cache").apply {
            setMethodCallHandler { call, result ->
                workers.execute {
                    try {
                        val value: Any? = when (call.method) {
                            "imageBytes" -> cache.imageBytes(requireNotNull(call.argument<String>("url")))
                            "info" -> mapOf("bytes" to cache.size(), "maxBytes" to cache.maxBytes)
                            "clear" -> { cache.clear(); null }
                            else -> { main.post { result.notImplemented() }; return@execute }
                        }
                        main.post { result.success(value) }
                    } catch (_: Exception) {
                        main.post { result.error("media_cache", "媒体缓存暂时无法读取，请重试。", null) }
                    }
                }
            }
        }
        registry.registerViewFactory(
            "icu.moyubooks.tavern/portrait_video",
            TavernLoopingVideoViewFactory(messenger, cache, workers),
        )
        registry.registerViewFactory(
            "icu.moyubooks.tavern/portrait_live2d",
            TavernLive2dWebViewFactory(messenger, cache),
        )
        registry.registerViewFactory(
            "icu.moyubooks.tavern/plugin_sandbox",
            TavernPluginSandboxWebViewFactory(messenger),
        )
        val appContext = binding.applicationContext
        ttsChannel = MethodChannel(messenger, "icu.moyubooks.tavern/tts_audio").apply {
            setMethodCallHandler { call, result ->
                when (call.method) {
                    "playUrl" -> {
                        val url = call.argument<String>("url") ?: ""
                        val speed = (call.argument<Double>("speed") ?: 1.0).toFloat().coerceIn(0.6f, 1.8f)
                        if (url.isBlank()) {
                            result.success(false)
                            return@setMethodCallHandler
                        }
                        val mySerial = synchronized(ttsLock) {
                            releaseTtsPlayerLocked()
                            ttsPlaySerial += 1
                            ttsPlaySerial
                        }
                        workers.execute {
                            try {
                                val ttsDir = File(appContext.cacheDir, "tts_audio").apply { mkdirs() }
                                val ext = if (url.contains(".wav", ignoreCase = true)) ".wav" else ".mp3"
                                val localFile = File(ttsDir, "play_${url.hashCode().toUInt()}$ext")
                                if (!localFile.isFile || localFile.length() < 128) {
                                    val conn = (URL(url).openConnection() as HttpURLConnection).apply {
                                        connectTimeout = 12000
                                        readTimeout = 30000
                                        instanceFollowRedirects = true
                                    }
                                    try {
                                        if (conn.responseCode !in 200..299) {
                                            throw RuntimeException("HTTP ${conn.responseCode}")
                                        }
                                        val tmp = File(ttsDir, ".tmp_${System.nanoTime()}$ext")
                                        conn.inputStream.use { input ->
                                            FileOutputStream(tmp).use { out -> input.copyTo(out) }
                                        }
                                        tmp.renameTo(localFile)
                                    } finally {
                                        conn.disconnect()
                                    }
                                }
                                // 保持缓存目录精简（最多 40 条）
                                ttsDir.listFiles()?.filter { it.isFile && !it.name.startsWith(".") }?.let { list ->
                                    if (list.size > 40) {
                                        list.sortedBy { it.lastModified() }.take(list.size - 40).forEach { runCatching { it.delete() } }
                                    }
                                }
                                main.post {
                                    val started = synchronized(ttsLock) {
                                        if (mySerial != ttsPlaySerial) {
                                            false
                                        } else {
                                            try {
                                                val mp = MediaPlayer().apply {
                                                    setAudioAttributes(
                                                        AudioAttributes.Builder()
                                                            .setUsage(AudioAttributes.USAGE_MEDIA)
                                                            .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                                                            .build()
                                                    )
                                                    setDataSource(localFile.absolutePath)
                                                    prepare()
                                                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M && speed != 1.0f) {
                                                        runCatching {
                                                            playbackParams = playbackParams.setSpeed(speed)
                                                        }
                                                    }
                                                    setOnCompletionListener {
                                                        synchronized(ttsLock) {
                                                            if (ttsPlayer === it) {
                                                                releaseTtsPlayerLocked()
                                                            }
                                                        }
                                                        main.post {
                                                            ttsChannel?.invokeMethod("onCompleted", mapOf("serial" to mySerial))
                                                        }
                                                    }
                                                    setOnErrorListener { player, _, _ ->
                                                        synchronized(ttsLock) {
                                                            if (ttsPlayer === player) {
                                                                releaseTtsPlayerLocked()
                                                            }
                                                        }
                                                        main.post {
                                                            ttsChannel?.invokeMethod("onCompleted", mapOf("serial" to mySerial, "error" to true))
                                                        }
                                                        true
                                                    }
                                                    start()
                                                }
                                                ttsPlayer = mp
                                                true
                                            } catch (_: Exception) {
                                                releaseTtsPlayerLocked()
                                                false
                                            }
                                        }
                                    }
                                    result.success(started)
                                }
                            } catch (e: Exception) {
                                main.post {
                                    result.error("tts_play", "音频加载失败：${e.message}", null)
                                }
                            }
                        }
                    }
                    "stop" -> {
                        synchronized(ttsLock) {
                            ttsPlaySerial += 1
                            releaseTtsPlayerLocked()
                        }
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
        }
    }

    private fun releaseTtsPlayerLocked() {
        val current = ttsPlayer
        ttsPlayer = null
        if (current != null) {
            runCatching {
                if (current.isPlaying) current.stop()
            }
            runCatching { current.reset() }
            runCatching { current.release() }
        }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        synchronized(ttsLock) {
            ttsPlaySerial += 1
            releaseTtsPlayerLocked()
        }
        ttsChannel?.setMethodCallHandler(null)
        ttsChannel = null
        cacheChannel?.setMethodCallHandler(null)
        cacheChannel = null
        // PlatformView 实例各自通过 dispose() 释放资源
    }
}

private class TavernLoopingVideoViewFactory(
    private val messenger: BinaryMessenger,
    private val cache: PortraitMediaCache,
    private val workers: ExecutorService,
) : PlatformViewFactory(StandardMessageCodec.INSTANCE) {
    override fun create(context: Context, viewId: Int, args: Any?): PlatformView {
        @Suppress("UNCHECKED_CAST")
        val params = args as? Map<String, Any?> ?: emptyMap()
        return TavernLoopingVideoPlatformView(context, messenger, viewId, params, cache, workers)
    }
}

private class TavernLoopingVideoPlatformView(
    context: Context,
    messenger: BinaryMessenger,
    viewId: Int,
    params: Map<String, Any?>,
    private val cache: PortraitMediaCache,
    private val workers: ExecutorService,
) : PlatformView, TextureView.SurfaceTextureListener, MethodChannel.MethodCallHandler {

    private val container = FrameLayout(context).apply {
        setBackgroundColor(Color.TRANSPARENT)
        isClickable = false
        isFocusable = false
    }

    private val textureView = TextureView(context).apply {
        isOpaque = false
        isClickable = false
        isFocusable = false
        layoutParams = FrameLayout.LayoutParams(
            FrameLayout.LayoutParams.MATCH_PARENT,
            FrameLayout.LayoutParams.MATCH_PARENT,
            Gravity.CENTER,
        )
    }

    private val channel = MethodChannel(messenger, "icu.moyubooks.tavern/portrait_video_$viewId")
    private var mediaPlayer: MediaPlayer? = null
    private var surface: Surface? = null
    private var currentUrl: String = (params["url"] as? String)?.trim().orEmpty()
    private var alignmentX: Float = ((params["alignmentX"] as? Number)?.toFloat() ?: 0f).coerceIn(-1f, 1f)
    private var alignmentY: Float = ((params["alignmentY"] as? Number)?.toFloat() ?: -0.35f).coerceIn(-1f, 1f)
    private var muted: Boolean = (params["muted"] as? Boolean) ?: true
    private val circular: Boolean = (params["circular"] as? Boolean) ?: false
    private var videoWidth: Int = 0
    private var videoHeight: Int = 0
    private var viewWidth: Int = 0
    private var viewHeight: Int = 0
    private var disposed: Boolean = false
    private var loadGeneration = 0
    private val mainHandler = Handler(Looper.getMainLooper())

    init {
        if (circular) {
            // 原生圆形轮廓裁剪，确保圆形头像中的动态视频无方角穿透
            container.outlineProvider = object : ViewOutlineProvider() {
                override fun getOutline(view: View, outline: Outline) {
                    outline.setOval(0, 0, view.width, view.height)
                }
            }
            container.clipToOutline = true
        }
        container.addView(textureView)
        textureView.surfaceTextureListener = this
        channel.setMethodCallHandler(this)
    }

    override fun getView(): View = container

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "setUrl" -> {
                val nextUrl = call.argument<String>("url")?.trim().orEmpty()
                if (nextUrl.isNotEmpty() && nextUrl != currentUrl) {
                    currentUrl = nextUrl
                    startPlaybackIfReady()
                }
                result.success(true)
            }
            "setPaused" -> {
                val paused = call.argument<Boolean>("paused") ?: false
                runCatching {
                    val mp = mediaPlayer
                    if (mp != null) {
                        if (paused && mp.isPlaying) mp.pause()
                        if (!paused && !mp.isPlaying) mp.start()
                    }
                }
                result.success(true)
            }
            else -> result.notImplemented()
        }
    }

    override fun onSurfaceTextureAvailable(st: SurfaceTexture, width: Int, height: Int) {
        viewWidth = width
        viewHeight = height
        surface?.release()
        surface = Surface(st)
        startPlaybackIfReady()
    }

    override fun onSurfaceTextureSizeChanged(st: SurfaceTexture, width: Int, height: Int) {
        viewWidth = width
        viewHeight = height
        applyCenterCropTransform()
    }

    override fun onSurfaceTextureDestroyed(st: SurfaceTexture): Boolean {
        loadGeneration++
        releasePlayer()
        surface?.release()
        surface = null
        return true
    }

    override fun onSurfaceTextureUpdated(st: SurfaceTexture) {
        // 帧更新无需额外处理
    }

    private fun startPlaybackIfReady() {
        if (surface == null) return
        if (disposed || currentUrl.isEmpty()) return
        if (!currentUrl.startsWith("http://") && !currentUrl.startsWith("https://")) return

        releasePlayer()
        val requestUrl = currentUrl
        val generation = ++loadGeneration
        workers.execute {
            val cachedFile = runCatching { cache.videoFile(requestUrl) }.getOrNull()
            mainHandler.post {
                if (disposed || generation != loadGeneration || surface == null) {
                    cachedFile?.delete()
                } else {
                    preparePlayer(requestUrl, cachedFile)
                }
            }
        }
    }

    private fun preparePlayer(url: String, cachedFile: File?) {
        val targetSurface = surface ?: run { cachedFile?.delete(); return }
        val mp = MediaPlayer()
        mediaPlayer = mp
        try {
            mp.setAudioAttributes(
                AudioAttributes.Builder()
                    .setContentType(AudioAttributes.CONTENT_TYPE_MOVIE)
                    .setUsage(AudioAttributes.USAGE_MEDIA)
                    .build(),
            )
            mp.setSurface(targetSurface)
            mp.isLooping = true
            if (muted) {
                mp.setVolume(0f, 0f)
            }
            mp.setOnVideoSizeChangedListener { _, w, h ->
                videoWidth = w
                videoHeight = h
                applyCenterCropTransform()
            }
            mp.setOnPreparedListener { player ->
                if (disposed) {
                    runCatching { player.release() }
                    return@setOnPreparedListener
                }
                videoWidth = player.videoWidth
                videoHeight = player.videoHeight
                applyCenterCropTransform()
                if (muted) {
                    player.setVolume(0f, 0f)
                }
                player.isLooping = true
                runCatching { player.start() }
            }
            mp.setOnErrorListener { _, _, _ ->
                releasePlayer()
                true
            }
            if (cachedFile != null) {
                FileInputStream(cachedFile).use { mp.setDataSource(it.fd) }
            } else {
                mp.setDataSource(url)
            }
            mp.prepareAsync()
        } catch (_: Exception) {
            releasePlayer()
        } finally {
            // MediaPlayer 已持有自己的文件描述符，不保留重复视频副本。
            cachedFile?.delete()
        }
    }

    private fun applyCenterCropTransform() {
        if (viewWidth <= 0 || viewHeight <= 0 || videoWidth <= 0 || videoHeight <= 0) return
        val viewAspect = viewWidth.toFloat() / viewHeight.toFloat()
        val videoAspect = videoWidth.toFloat() / videoHeight.toFloat()

        var scaleX = 1f
        var scaleY = 1f
        if (videoAspect > viewAspect) {
            scaleX = videoAspect / viewAspect
        } else {
            scaleY = viewAspect / videoAspect
        }

        val scaledW = viewWidth * scaleX
        val scaledH = viewHeight * scaleY
        val dx = ((viewWidth - scaledW) * ((alignmentX + 1f) * 0.5f))
        val dy = ((viewHeight - scaledH) * ((alignmentY + 1f) * 0.5f))

        val matrix = Matrix()
        matrix.setScale(scaleX, scaleY)
        matrix.postTranslate(dx, dy)
        textureView.setTransform(matrix)
    }

    private fun releasePlayer() {
        val mp = mediaPlayer ?: return
        mediaPlayer = null
        runCatching {
            if (mp.isPlaying) mp.stop()
        }
        runCatching { mp.reset() }
        runCatching { mp.release() }
    }

    override fun dispose() {
        disposed = true
        loadGeneration++
        channel.setMethodCallHandler(null)
        releasePlayer()
        surface?.release()
        surface = null
    }
}

private class TavernLive2dWebViewFactory(
    private val messenger: BinaryMessenger,
    private val cache: PortraitMediaCache,
) : PlatformViewFactory(StandardMessageCodec.INSTANCE) {
    override fun create(context: Context, viewId: Int, args: Any?): PlatformView {
        @Suppress("UNCHECKED_CAST")
        val params = args as? Map<String, Any?> ?: emptyMap()
        return TavernLive2dPlatformView(context, messenger, viewId, params, cache)
    }
}

@SuppressLint("SetJavaScriptEnabled")
private class TavernLive2dPlatformView(
    context: Context,
    messenger: BinaryMessenger,
    viewId: Int,
    params: Map<String, Any?>,
    private val cache: PortraitMediaCache,
) : PlatformView, MethodChannel.MethodCallHandler {

    private val mainHandler = Handler(Looper.getMainLooper())
    private val channel = MethodChannel(messenger, "icu.moyubooks.tavern/portrait_live2d_$viewId")
    private val webView: WebView
    private var currentUrl: String = (params["playerUrl"] as? String)?.trim().orEmpty()
    private val circular: Boolean = (params["circular"] as? Boolean) ?: false
    private var disposed: Boolean = false

    private inner class NativeJsBridge {
        @JavascriptInterface
        fun postEvent(rawJson: String?) {
            if (disposed || rawJson.isNullOrEmpty()) return
            mainHandler.post {
                if (!disposed) {
                    runCatching { channel.invokeMethod("onLive2dEvent", rawJson) }
                }
            }
        }
    }

    init {
        webView = WebView(context).apply {
            setBackgroundColor(Color.TRANSPARENT)
            setLayerType(View.LAYER_TYPE_HARDWARE, null)
            isVerticalScrollBarEnabled = false
            isHorizontalScrollBarEnabled = false
            overScrollMode = View.OVER_SCROLL_NEVER
            settings.apply {
                javaScriptEnabled = true
                domStorageEnabled = true
                mediaPlaybackRequiresUserGesture = false
                allowFileAccess = false
                allowContentAccess = false
                useWideViewPort = true
                loadWithOverviewMode = true
                mixedContentMode = WebSettings.MIXED_CONTENT_COMPATIBILITY_MODE
            }
            webViewClient = object : WebViewClient() {
                override fun shouldInterceptRequest(
                    view: WebView?, request: WebResourceRequest?,
                ): WebResourceResponse? {
                    if (request == null || request.isForMainFrame || request.method != "GET") return null
                    val scheme = request.url.scheme
                    if (scheme != "https" && scheme != "http") return null
                    if (request.requestHeaders.keys.any {
                            it.equals("Authorization", true) || it.equals("Cookie", true) || it.equals("Range", true)
                        }) return null
                    return try {
                        val response = cache.open(request.url.toString(), request.requestHeaders)
                        val body = response.body ?: run { response.close(); return null }
                        val type = body.contentType()
                        val stream = object : FilterInputStream(body.byteStream()) {
                            override fun close() { super.close(); response.close() }
                        }
                        val headers = response.headers.toMultimap().mapValues { it.value.joinToString(", ") }
                        WebResourceResponse(
                            type?.let { "${it.type}/${it.subtype}" } ?: "application/octet-stream",
                            type?.charset()?.name(), response.code,
                            response.message.ifEmpty { "OK" }, headers, stream,
                        )
                    } catch (_: Exception) {
                        null
                    }
                }

                override fun shouldOverrideUrlLoading(
                    view: WebView?,
                    request: WebResourceRequest?,
                ): Boolean {
                    val scheme = request?.url?.scheme?.lowercase().orEmpty()
                    return scheme != "http" && scheme != "https"
                }
            }
            addJavascriptInterface(NativeJsBridge(), "MoyuNativeHost")
            if (circular) {
                outlineProvider = object : ViewOutlineProvider() {
                    override fun getOutline(view: View, outline: Outline) {
                        outline.setOval(0, 0, view.width, view.height)
                    }
                }
                clipToOutline = true
            }
        }

        channel.setMethodCallHandler(this)
        if (currentUrl.startsWith("http://") || currentUrl.startsWith("https://")) {
            webView.loadUrl(currentUrl)
        }
    }

    override fun getView(): View = webView

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        if (disposed) {
            result.success(false)
            return
        }
        when (call.method) {
            "loadUrl" -> {
                val nextUrl = call.argument<String>("url")?.trim().orEmpty()
                if ((nextUrl.startsWith("http://") || nextUrl.startsWith("https://")) &&
                    nextUrl != currentUrl
                ) {
                    currentUrl = nextUrl
                    webView.loadUrl(nextUrl)
                }
                result.success(true)
            }
            "triggerMotion" -> {
                val group = call.argument<String>("group") ?: "Idle"
                val js = "window.MoyuLive2D && window.MoyuLive2D.triggerMotion(${JSONObject.quote(group)});"
                webView.evaluateJavascript(js, null)
                result.success(true)
            }
            "setExpression" -> {
                val name = call.argument<String>("name") ?: ""
                val js = "window.MoyuLive2D && window.MoyuLive2D.setExpression(${JSONObject.quote(name)});"
                webView.evaluateJavascript(js, null)
                result.success(true)
            }
            "setTransform" -> {
                val scale = (call.argument<Number>("scale")?.toDouble() ?: 1.0).coerceIn(0.3, 3.0)
                val offsetX = (call.argument<Number>("offsetX")?.toDouble() ?: 0.0).coerceIn(-1.0, 1.0)
                val offsetY = (call.argument<Number>("offsetY")?.toDouble() ?: 0.0).coerceIn(-1.0, 1.0)
                val js = "window.MoyuLive2D && window.MoyuLive2D.setTransform($scale, $offsetX, $offsetY);"
                webView.evaluateJavascript(js, null)
                result.success(true)
            }
            "setInteractive" -> {
                val flag = call.argument<Boolean>("interactive") ?: true
                val js = "window.MoyuLive2D && window.MoyuLive2D.setInteractive($flag);"
                webView.evaluateJavascript(js, null)
                result.success(true)
            }
            else -> result.notImplemented()
        }
    }

    override fun dispose() {
        disposed = true
        channel.setMethodCallHandler(null)
        runCatching { webView.stopLoading() }
        runCatching { webView.removeJavascriptInterface("MoyuNativeHost") }
        runCatching { webView.loadUrl("about:blank") }
        runCatching { webView.destroy() }
    }
}

private class TavernPluginSandboxWebViewFactory(
    private val messenger: BinaryMessenger,
) : PlatformViewFactory(StandardMessageCodec.INSTANCE) {
    override fun create(context: Context, viewId: Int, args: Any?): PlatformView {
        @Suppress("UNCHECKED_CAST")
        val params = args as? Map<String, Any?> ?: emptyMap()
        return TavernPluginSandboxWebView(context, messenger, viewId, params)
    }
}

@SuppressLint("SetJavaScriptEnabled")
private class TavernPluginSandboxWebView(
    context: Context,
    messenger: BinaryMessenger,
    viewId: Int,
    params: Map<String, Any?>,
) : PlatformView, MethodChannel.MethodCallHandler {
    private val mainHandler = Handler(Looper.getMainLooper())
    private val channel = MethodChannel(messenger, "icu.moyubooks.tavern/plugin_sandbox_$viewId")
    private val webView: WebView
    private var currentUrl: String = (params["url"] as? String)?.trim().orEmpty()
    private val allowedHost: String = runCatching { URL(currentUrl).host.lowercase() }.getOrDefault("")
    private var disposed = false

    private inner class AndroidPluginJsBridge {
        @JavascriptInterface
        fun postMessage(rawJson: String?) {
            if (disposed || rawJson.isNullOrBlank()) return
            mainHandler.post {
                if (!disposed) {
                    channel.invokeMethod("sandboxMessage", rawJson)
                }
            }
        }
    }

    init {
        webView = WebView(context).apply {
            setBackgroundColor(Color.TRANSPARENT)
            settings.apply {
                javaScriptEnabled = true
                domStorageEnabled = true
                allowFileAccess = false
                allowContentAccess = false
                mixedContentMode = WebSettings.MIXED_CONTENT_NEVER_ALLOW
            }
            webViewClient = object : WebViewClient() {
                override fun shouldOverrideUrlLoading(
                    view: WebView?,
                    request: WebResourceRequest?,
                ): Boolean {
                    val reqUrl = request?.url ?: return true
                    val scheme = reqUrl.scheme?.lowercase().orEmpty()
                    val host = reqUrl.host?.lowercase().orEmpty()
                    if (scheme != "http" && scheme != "https") return true
                    return allowedHost.isNotEmpty() && host != allowedHost
                }
            }
            addJavascriptInterface(AndroidPluginJsBridge(), "MoyuAndroidPluginBridge")
        }
        channel.setMethodCallHandler(this)
        if (currentUrl.startsWith("http://") || currentUrl.startsWith("https://")) {
            webView.loadUrl(currentUrl)
        }
    }

    override fun getView(): View = webView

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        if (disposed) {
            result.success(false)
            return
        }
        when (call.method) {
            "reload" -> {
                webView.reload()
                result.success(true)
            }
            "loadUrl" -> {
                val nextUrl = call.argument<String>("url")?.trim().orEmpty()
                if (nextUrl.startsWith("http://") || nextUrl.startsWith("https://")) {
                    currentUrl = nextUrl
                    webView.loadUrl(nextUrl)
                }
                result.success(true)
            }
            "postHostMessage" -> {
                val payload = call.argument<String>("payload")?.trim().orEmpty()
                if (payload.isNotEmpty()) {
                    val js = "window.__MOYU_HANDLE_HOST_MSG__ && window.__MOYU_HANDLE_HOST_MSG__(${JSONObject.quote(payload)});"
                    webView.evaluateJavascript(js, null)
                }
                result.success(true)
            }
            else -> result.notImplemented()
        }
    }

    override fun dispose() {
        disposed = true
        channel.setMethodCallHandler(null)
        runCatching { webView.stopLoading() }
        runCatching { webView.removeJavascriptInterface("MoyuAndroidPluginBridge") }
        runCatching { webView.loadUrl("about:blank") }
        runCatching { webView.destroy() }
    }
}
