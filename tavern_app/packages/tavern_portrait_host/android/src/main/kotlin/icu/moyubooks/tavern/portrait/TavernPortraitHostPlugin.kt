package icu.moyubooks.tavern.portrait

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.Color
import android.graphics.Matrix
import android.graphics.SurfaceTexture
import android.media.AudioAttributes
import android.media.MediaPlayer
import android.os.Handler
import android.os.Looper
import android.view.Gravity
import android.view.Surface
import android.view.TextureView
import android.view.View
import android.webkit.JavascriptInterface
import android.webkit.WebResourceRequest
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

/**
 * 墨屿酒馆 Android 零外部依赖原生动态立绘插件：
 * 1. icu.moyubooks.tavern/portrait_video：基于 TextureView + MediaPlayer 的硬件加速静音无缝循环 MP4 渲染视图
 * 2. icu.moyubooks.tavern/portrait_live2d：基于透明 WebView 的真 Live2D Cubism (.moc3) WebGL 渲染视图与双向 JS 桥
 */
class TavernPortraitHostPlugin : FlutterPlugin {
    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        val registry = binding.platformViewRegistry
        val messenger = binding.binaryMessenger
        registry.registerViewFactory(
            "icu.moyubooks.tavern/portrait_video",
            TavernLoopingVideoViewFactory(messenger),
        )
        registry.registerViewFactory(
            "icu.moyubooks.tavern/portrait_live2d",
            TavernLive2dWebViewFactory(messenger),
        )
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        // PlatformView 实例各自通过 dispose() 释放资源
    }
}

private class TavernLoopingVideoViewFactory(
    private val messenger: BinaryMessenger,
) : PlatformViewFactory(StandardMessageCodec.INSTANCE) {
    override fun create(context: Context, viewId: Int, args: Any?): PlatformView {
        @Suppress("UNCHECKED_CAST")
        val params = args as? Map<String, Any?> ?: emptyMap()
        return TavernLoopingVideoPlatformView(context, messenger, viewId, params)
    }
}

private class TavernLoopingVideoPlatformView(
    context: Context,
    messenger: BinaryMessenger,
    viewId: Int,
    params: Map<String, Any?>,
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
    private var videoWidth: Int = 0
    private var videoHeight: Int = 0
    private var viewWidth: Int = 0
    private var viewHeight: Int = 0
    private var disposed: Boolean = false

    init {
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
        releasePlayer()
        surface?.release()
        surface = null
        return true
    }

    override fun onSurfaceTextureUpdated(st: SurfaceTexture) {
        // 帧更新无需额外处理
    }

    private fun startPlaybackIfReady() {
        val targetSurface = surface ?: return
        if (disposed || currentUrl.isEmpty()) return
        if (!currentUrl.startsWith("http://") && !currentUrl.startsWith("https://")) return

        releasePlayer()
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
            mp.setDataSource(currentUrl)
            mp.prepareAsync()
        } catch (_: Exception) {
            releasePlayer()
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
        channel.setMethodCallHandler(null)
        releasePlayer()
        surface?.release()
        surface = null
    }
}

private class TavernLive2dWebViewFactory(
    private val messenger: BinaryMessenger,
) : PlatformViewFactory(StandardMessageCodec.INSTANCE) {
    override fun create(context: Context, viewId: Int, args: Any?): PlatformView {
        @Suppress("UNCHECKED_CAST")
        val params = args as? Map<String, Any?> ?: emptyMap()
        return TavernLive2dPlatformView(context, messenger, viewId, params)
    }
}

@SuppressLint("SetJavaScriptEnabled")
private class TavernLive2dPlatformView(
    context: Context,
    messenger: BinaryMessenger,
    viewId: Int,
    params: Map<String, Any?>,
) : PlatformView, MethodChannel.MethodCallHandler {

    private val mainHandler = Handler(Looper.getMainLooper())
    private val channel = MethodChannel(messenger, "icu.moyubooks.tavern/portrait_live2d_$viewId")
    private val webView: WebView
    private var currentUrl: String = (params["playerUrl"] as? String)?.trim().orEmpty()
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
                override fun shouldOverrideUrlLoading(
                    view: WebView?,
                    request: WebResourceRequest?,
                ): Boolean {
                    val scheme = request?.url?.scheme?.lowercase().orEmpty()
                    return scheme != "http" && scheme != "https"
                }
            }
            addJavascriptInterface(NativeJsBridge(), "MoyuNativeHost")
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
