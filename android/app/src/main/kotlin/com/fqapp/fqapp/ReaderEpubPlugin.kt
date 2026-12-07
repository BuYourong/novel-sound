package com.fqapp.fqapp

import android.annotation.SuppressLint
import android.content.Context
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.view.View
import android.webkit.JavascriptInterface
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.FrameLayout
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory
import org.json.JSONObject
import java.io.ByteArrayInputStream
import java.io.File
import java.io.FileInputStream
import java.net.URLConnection

class ReaderEpubPlugin : FlutterPlugin {
    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        binding.platformViewRegistry.registerViewFactory(
            "fqapp/reader_epub", ReaderEpubFactory(binding.applicationContext, binding.binaryMessenger),
        )
    }
    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) = Unit
}

private class ReaderEpubFactory(private val context: Context, private val messenger: BinaryMessenger) :
    PlatformViewFactory(StandardMessageCodec.INSTANCE) {
    override fun create(context: Context, viewId: Int, args: Any?): PlatformView =
        ReaderEpubView(this.context, messenger, viewId, args as? Map<*, *> ?: emptyMap<Any, Any>())
}

@SuppressLint("SetJavaScriptEnabled")
private class ReaderEpubView(context: Context, messenger: BinaryMessenger, id: Int, arguments: Map<*, *>) : PlatformView {
    private val host = "reader.fqapp.invalid"
    private val handler = Handler(Looper.getMainLooper())
    private val frame = FrameLayout(context)
    private val channel = MethodChannel(messenger, "fqapp/reader_epub/$id")
    private val web = WebView(context)
    private val appRoot = File(context.applicationInfo.dataDir).canonicalFile
    private val root = File(arguments["directory"]?.toString() ?: "").canonicalFile
    private val sections = (arguments["sections"] as? List<*>)?.mapNotNull { (it as? Map<*, *>)?.get("path") as? String } ?: emptyList()
    private var section = (arguments["section"] as? Number)?.toInt()?.coerceIn(0, (sections.size - 1).coerceAtLeast(0)) ?: 0
    private var offset = (arguments["offset"] as? Number)?.toInt() ?: 0
    private var options = JSONObject(arguments["options"] as? Map<*, *> ?: emptyMap<Any, Any>())
    private var ready = false
    private var disposed = false
    private val runtime = context.assets.open("reader_epub.js").bufferedReader().use { it.readText() }

    init {
        require(root.path.startsWith(appRoot.path + File.separator)) { "EPUB目录必须位于应用私有目录" }
        web.settings.apply {
            javaScriptEnabled = true
            allowFileAccess = false
            allowContentAccess = false
            domStorageEnabled = false
            databaseEnabled = false
            javaScriptCanOpenWindowsAutomatically = false
            setSupportMultipleWindows(false)
            builtInZoomControls = false
            displayZoomControls = false
            mediaPlaybackRequiresUserGesture = true
            mixedContentMode = android.webkit.WebSettings.MIXED_CONTENT_NEVER_ALLOW
            textZoom = 100
        }
        web.setBackgroundColor(android.graphics.Color.TRANSPARENT)
        web.isVerticalScrollBarEnabled = false
        web.isHorizontalScrollBarEnabled = false
        web.addJavascriptInterface(object {
            @JavascriptInterface fun event(message: String) {
                handler.post {
                    if (disposed) return@post
                    try {
                        val value = JSONObject(message)
                        when (value.optString("type")) {
                            "boundary" -> {
                                val direction = value.optInt("direction")
                                val target = section + direction
                                if (target in sections.indices) open(target, if (direction < 0) -1 else 0)
                                else emit(value.put("section", section).toString())
                            }
                            else -> emit(value.put("section", section).toString())
                        }
                    } catch (_: Exception) { }
                }
            }
        }, "FqReader")
        web.webViewClient = object : WebViewClient() {
            override fun shouldInterceptRequest(view: WebView, request: WebResourceRequest): WebResourceResponse = resource(request.url)
            override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean {
                val uri = request.url
                if (uri.scheme != "https" || uri.host != host) return true
                val path = uri.path?.removePrefix("/") ?: return true
                val index = sections.indexOf(path)
                if (request.isForMainFrame && index >= 0 && index != section) {
                    section = index
                    offset = 0
                    ready = false
                }
                return index < 0 && request.isForMainFrame
            }
            override fun onPageFinished(view: WebView, url: String) {
                if (disposed) return
                ready = true
                view.evaluateJavascript("$runtime\n;window.__fqEpub.boot(${options},$offset);", null)
            }
            override fun onReceivedError(view: WebView, request: WebResourceRequest, error: android.webkit.WebResourceError) {
                if (request.isForMainFrame) emit(JSONObject().put("type", "error").put("message", error.description.toString()).toString())
            }
        }
        frame.addView(web, FrameLayout.LayoutParams(-1, -1))
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "apply" -> {
                    val updated = JSONObject(call.arguments as? Map<*, *> ?: emptyMap<Any, Any>())
                    if (updated.toString() != options.toString()) {
                        options = updated
                        if (ready) web.evaluateJavascript("window.__fqEpub.apply($options);", null)
                    }
                    result.success(null)
                }
                "command" -> {
                    val command = call.arguments as? Map<*, *> ?: emptyMap<Any, Any>()
                    when (command["name"]) {
                        "goTo" -> {
                            val target = (command["section"] as? Number)?.toInt() ?: section
                            val targetOffset = (command["offset"] as? Number)?.toInt() ?: 0
                            if (target == section && ready) web.evaluateJavascript("window.__fqEpub.go($targetOffset);", null)
                            else open(target, targetOffset)
                        }
                        "next" -> if (ready) web.evaluateJavascript("window.__fqEpub.next();", null)
                        "previous" -> if (ready) web.evaluateJavascript("window.__fqEpub.previous();", null)
                        "clearSelection" -> if (ready) web.evaluateJavascript("window.getSelection().removeAllRanges();", null)
                        "refresh" -> if (ready) web.evaluateJavascript("window.__fqEpub.apply($options);", null)
                    }
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
        if (sections.isNotEmpty()) open(section, offset)
    }

    private fun emit(value: String) { if (!disposed) channel.invokeMethod("event", value) }
    private fun open(index: Int, textOffset: Int) {
        if (index !in sections.indices || disposed) return
        section = index
        offset = textOffset
        ready = false
        val path = sections[index].split('/').joinToString("/") { Uri.encode(it) }
        web.loadUrl("https://$host/$path")
    }

    private fun resource(uri: Uri): WebResourceResponse {
        fun denied() = WebResourceResponse("text/plain", "UTF-8", 403, "Blocked", emptyMap(), ByteArrayInputStream(ByteArray(0)))
        if (uri.scheme != "https" || uri.host != host) return denied()
        val path = uri.path?.removePrefix("/") ?: return denied()
        val file = try {
            if (path == "__reader_font/body" || path == "__reader_font/title") {
                val key = if (path.endsWith("title")) "titleFontPath" else "fontPath"
                val configured = File(options.optString(key)).canonicalFile
                if (!configured.path.startsWith(appRoot.path + File.separator)) return denied()
                configured
            } else {
                val resolved = File(root, path).canonicalFile
                if (!resolved.path.startsWith(root.path + File.separator)) return denied()
                resolved
            }
        } catch (_: Exception) { return denied() }
        if (!file.isFile) return denied()
        val type = when (file.extension.lowercase()) {
            "xhtml", "html", "htm" -> "text/html"
            "css" -> "text/css"
            "svg" -> "image/svg+xml"
            "woff" -> "font/woff"
            "woff2" -> "font/woff2"
            "ttf" -> "font/ttf"
            "otf" -> "font/otf"
            else -> URLConnection.guessContentTypeFromName(file.name) ?: "application/octet-stream"
        }
        val headers = mapOf(
            "Content-Security-Policy" to "default-src 'none'; img-src 'self' data:; style-src 'self' 'unsafe-inline'; font-src 'self' data:; script-src 'none'; connect-src 'none'; frame-src 'none'; media-src 'none'",
            "Access-Control-Allow-Origin" to "https://$host",
            "Cache-Control" to "no-store",
        )
        return try { WebResourceResponse(type, if (type.startsWith("text/") || type.endsWith("xml")) "UTF-8" else null, 200, "OK", headers, FileInputStream(file)) }
        catch (_: Exception) { denied() }
    }

    override fun getView(): View = frame
    override fun dispose() {
        disposed = true
        handler.removeCallbacksAndMessages(null)
        channel.setMethodCallHandler(null)
        web.stopLoading()
        web.removeJavascriptInterface("FqReader")
        frame.removeAllViews()
        web.destroy()
    }
}
