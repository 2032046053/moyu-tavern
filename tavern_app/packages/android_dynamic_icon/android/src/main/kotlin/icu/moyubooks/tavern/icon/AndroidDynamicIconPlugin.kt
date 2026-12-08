package icu.moyubooks.tavern.icon

import android.content.ComponentName
import android.content.Context
import android.content.pm.PackageManager
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * 动态切换 Android 桌面启动图标（通过 AndroidManifest.xml 中的两个 activity-alias）。
 * - .MainActivityDefault: 默认少女图标
 * - .MainActivityPrince: 金发二次元帅哥图标
 */
class AndroidDynamicIconPlugin : FlutterPlugin, MethodChannel.MethodCallHandler {
    private lateinit var channel: MethodChannel
    private lateinit var updateChannel: MethodChannel
    private lateinit var updater: ApkUpdate
    private var appContext: Context? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        appContext = binding.applicationContext
        channel = MethodChannel(binding.binaryMessenger, "icu.moyubooks.tavern/app_icon")
        channel.setMethodCallHandler(this)
        updater = ApkUpdate(binding.applicationContext)
        updateChannel = MethodChannel(binding.binaryMessenger, "icu.moyubooks.tavern/update")
        updateChannel.setMethodCallHandler { call, result -> updater.handle(call, result) }
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "setAppIcon" -> {
                val style = call.argument<String>("style") ?: "girl"
                result.success(switchLauncherIcon(style))
            }
            else -> result.notImplemented()
        }
    }

    private fun switchLauncherIcon(style: String): Boolean {
        val ctx = appContext ?: return false
        val pm = ctx.packageManager
        val pkg = ctx.packageName
        val defaultComp = ComponentName(pkg, "$pkg.MainActivityDefault")
        val princeComp = ComponentName(pkg, "$pkg.MainActivityPrince")

        val wantPrince = style == "blondePrince"
        val targetEnable = if (wantPrince) princeComp else defaultComp
        val targetDisable = if (wantPrince) defaultComp else princeComp

        val enableState = pm.getComponentEnabledSetting(targetEnable)
        val disableState = pm.getComponentEnabledSetting(targetDisable)
        val alreadyApplied = (enableState == PackageManager.COMPONENT_ENABLED_STATE_ENABLED ||
            (!wantPrince && enableState == PackageManager.COMPONENT_ENABLED_STATE_DEFAULT)) &&
            (disableState == PackageManager.COMPONENT_ENABLED_STATE_DISABLED ||
                (!wantPrince && disableState == PackageManager.COMPONENT_ENABLED_STATE_DEFAULT))

        if (alreadyApplied) {
            return true
        }

        return try {
            // 先启用目标 alias，再禁用旧 alias，确保任意时刻桌面都存在有效入口
            pm.setComponentEnabledSetting(
                targetEnable,
                PackageManager.COMPONENT_ENABLED_STATE_ENABLED,
                PackageManager.DONT_KILL_APP
            )
            pm.setComponentEnabledSetting(
                targetDisable,
                PackageManager.COMPONENT_ENABLED_STATE_DISABLED,
                PackageManager.DONT_KILL_APP
            )
            true
        } catch (e: Exception) {
            false
        }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel.setMethodCallHandler(null)
        updateChannel.setMethodCallHandler(null)
        updater.close()
        appContext = null
    }
}
