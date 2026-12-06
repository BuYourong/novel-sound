package com.fqapp.fqapp

import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/** 向 Flutter 提供当前安装包的系统身份信息。 */
class AppIdentityPlugin : FlutterPlugin, MethodChannel.MethodCallHandler {
    private lateinit var channel: MethodChannel
    private lateinit var applicationContext: android.content.Context

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        applicationContext = binding.applicationContext
        channel = MethodChannel(binding.binaryMessenger, CHANNEL)
        channel.setMethodCallHandler(this)
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel.setMethodCallHandler(null)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "getApplicationLabel" -> {
                try {
                    val packageManager = applicationContext.packageManager
                    val applicationInfo = packageManager.getApplicationInfo(
                        applicationContext.packageName,
                        0,
                    )
                    result.success(packageManager.getApplicationLabel(applicationInfo).toString())
                } catch (error: Exception) {
                    result.error(
                        "APPLICATION_LABEL_UNAVAILABLE",
                        "Unable to read the application label",
                        error.message,
                    )
                }
            }

            else -> result.notImplemented()
        }
    }

    private companion object {
        const val CHANNEL = "fqapp/app"
    }
}
