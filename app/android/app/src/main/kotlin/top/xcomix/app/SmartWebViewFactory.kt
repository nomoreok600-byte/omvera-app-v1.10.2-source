package top.xcomix.app

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.Bitmap
import android.graphics.Color
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.view.View
import android.view.ViewGroup
import android.webkit.CookieManager
import android.webkit.JavascriptInterface
import android.webkit.JsPromptResult
import android.webkit.JsResult
import android.webkit.WebChromeClient
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.FrameLayout
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory
import java.io.ByteArrayInputStream
import java.util.Collections
import java.util.concurrent.ConcurrentHashMap

class SmartWebViewFactory(
    private val messenger: BinaryMessenger
) : PlatformViewFactory(StandardMessageCodec.INSTANCE) {
    override fun create(context: Context, viewId: Int, args: Any?): PlatformView {
        val params = args as? Map<*, *>
        return SmartBrowserPlatformView(context, viewId, messenger, params)
    }
}

/**
 * Native Android WebView PlatformView that passively observes outgoing media
 * and subtitle requests across ALL nested cross-origin iframes via
 * WebViewClient.shouldInterceptRequest (always returning null — never alters,
 * decrypts, or bypasses DRM). Also enables third-party cookies so modern
 * embed players load reliably and passes active cookies back to Flutter's
 * local proxy for tokenized unencrypted streams.
 */
@SuppressLint("SetJavaScriptEnabled")
class SmartBrowserPlatformView(
    context: Context,
    viewId: Int,
    messenger: BinaryMessenger,
    params: Map<*, *>?
) : PlatformView, MethodChannel.MethodCallHandler {

    private val mainHandler = Handler(Looper.getMainLooper())
    private val channel = MethodChannel(messenger, "top.xcomix.app/smart_webview_$viewId")
    private val container = FrameLayout(context)
    private val webView = WebView(context)

    private var customView: View? = null
    private var customViewCallback: WebChromeClient.CustomViewCallback? = null

    @Volatile
    private var disposed = false

    @Volatile
    private var sniffingEnabled = true

    @Volatile
    private var adBlockEnabled = false

    @Volatile
    private var currentMainHost = ""

    @Volatile
    private var allowedHosts: List<String> = emptyList()

    @Volatile
    private var allowedUrlSubstrings: List<String> = emptyList()

    private val seenMedia: MutableSet<String> =
        Collections.newSetFromMap(ConcurrentHashMap<String, Boolean>())
    private val seenSubs: MutableSet<String> =
        Collections.newSetFromMap(ConcurrentHashMap<String, Boolean>())

    private val defaultUa =
        "Mozilla/5.0 (Linux; Android 13; Pixel 7) AppleWebKit/537.36 " +
            "(KHTML, like Gecko) Chrome/124.0.0.0 Mobile Safari/537.36"

    private val badHostRegex = Regex(
        "(doubleclick|googlesyndication|googletagmanager|google-analytics|facebook\\.net|" +
            "imasdk\\.googleapis\\.com|llvpn\\.com|acscdn\\.com|accountut\\.com|" +
            "popads|popcash|popmyads|popunder|exoclick|juicyads|trafficjunky|trafficstars|" +
            "adsterra|propellerads|monetag|highperformanceformat|highrevenuegate|effectivegate|" +
            "outbrain|taboola|adserv|adsystem|adnxs|adskeeper|adform|clickadu|clickaine|" +
            "galaksion|hilltopads|magsrv|tsyndicate|realsrv|adcolony|applovin|unityads|" +
            "vungle|pubmatic|rubiconproject|criteo|smartadserver|openx|admob|adroll|" +
            "bidswitch|casalemedia|sharethrough|teads|springserve|spotx|innovid|flashtalking|" +
            "serving-sys|moatads|doubleverify|connatix|jwpltx|onclkds|onclickmax|onclickalgo|" +
            "onclickperformance|alwingulla|a-ads\\.com|coinzilla|bitmedia|yllix|ero-advertising|" +
            "adspyglass|admaven|adtng|adtrue|bidvertiser|mgid|revcontent|zergnet|" +
            "evadav|richads|pushub|pushcrew|onesignal|webpushr|notix|propush|izooto|" +
            "histats|statcounter|hotjar|scorecardresearch|quantserve|clarity\\.ms|" +
            "yandex|cloudflareinsights|mc\\.yandex|" +
            "bet365|1xbet|4rabet|melbet|1win|mostbet|pinup|parimatch|megapari|linebet|" +
            "betwinner|22bet|bc\\.game|stake\\.com|roobet|dafabet|betway|fairplay|" +
            "shorte\\.st|ouo\\.io|linkvertise|adf\\.ly|bc\\.vc|" +
            "tsyndicate|s\\.pemsrv|pemsrv|syndication\\.realsrv|realsrv|" +
            "plugrush|exosrv|optnx|wpadmngr|deloplen|kettledrooping|sizzledream|" +
            "dismantle|jads\\.co|adptv|bidgear|aniview|admixer|undertone|gumgum|" +
            "yieldmo|triplelift|33across|sovrn|lijit|appnexus|indexexchange|" +
            "smartclip|vidazoo|primis|minutes\\.com)",
        RegexOption.IGNORE_CASE
    )

    private val adBlockPathRegex = Regex(
        "(/pop(?:under|up)?\\.(?:js|php)|popunder|clickunder|/prebid(?:\\.min)?\\.js|" +
            "/gpt\\.js|adsbygoogle|pagead2|/adserver|/vast(?:\\.xml)?(\\?|#|$)|" +
            "/vpaid|/ad-?manager|/ad-?tag|/ad-?script|/advert(?:s|isement)?/|" +
            "/adv-?banner|/push-?notif|propush|disable-devtool)",
        RegexOption.IGNORE_CASE
    )

    private val badPathRegex = Regex(
        "(logo|bumper|intro\\.mp4|outro\\.mp4|logo[-_]?\\d*\\.mp4|preview|sprite|" +
            "thumb|poster|avatar|favicon|banner|placeholder|watermark|" +
            "pre[-_]?roll|mid[-_]?roll|post[-_]?roll|advert|/ads?/|/adv/|" +
            "video[-_]?ad|ad[-_]?video|adbreak|adunit|adslot|adpod|vast|vpaid|" +
            "promo[-_]?clip|sponsor[-_]?clip|beacon|ping|analytics|" +
            "\\.ts(\\?|#|$)|\\.m4s(\\?|#|$)|\\.aac(\\?|#|$)|\\.jpg(\\?|#|$)|" +
            "\\.jpeg(\\?|#|$)|\\.png(\\?|#|$)|\\.webp(\\?|#|$)|\\.gif(\\?|#|$)|" +
            "\\.svg(\\?|#|$)|\\.key(\\?|#|$)|\\.woff2?(\\?|#|$)|" +
            "\\.css(\\?|#|$)|\\.js(\\?|#|$)|\\.json(\\?|#|$)|\\.html?(\\?|#|$))",
        RegexOption.IGNORE_CASE
    )

    private val mediaExtRegex = Regex(
        "\\.(m3u8|mpd|mp4|m4v|webm|mkv|mov|ogv|ogg)(\\?|#|&|$)",
        RegexOption.IGNORE_CASE
    )

    private val hlsHintRegex = Regex(
        "(/m3u8(/|\\?|$)|[?&](?:format|type|ext)=m3u8)",
        RegexOption.IGNORE_CASE
    )

    private val dashHintRegex = Regex(
        "(\\.mpd(\\?|#|&|$)|/mpd(/|\\?|$)|[?&](?:format|type|ext)=(?:mpd|dash))",
        RegexOption.IGNORE_CASE
    )

    private val disguisedHlsRegex = Regex(
        "(/hls/|/playlist|/master|/manifest|/proxy/[^\\s]*m3u8|/stream/[^\\s]*)",
        RegexOption.IGNORE_CASE
    )

    private val subExtRegex = Regex(
        "\\.(vtt|srt|ass|ssa)(\\?|#|&|$)",
        RegexOption.IGNORE_CASE
    )

    private val variantHlsRegex = Regex(
        "((?:240|360|480|720|1080|1440|2160)p?\\.m3u8|chunklist|variant|sublist)",
        RegexOption.IGNORE_CASE
    )

    init {
        channel.setMethodCallHandler(this)
        container.setBackgroundColor(Color.BLACK)
        webView.setBackgroundColor(Color.BLACK)

        val initialUa = (params?.get("userAgent") as? String)?.trim()
        sniffingEnabled = (params?.get("sniffingEnabled") as? Boolean) ?: true
        adBlockEnabled = (params?.get("adBlockEnabled") as? Boolean) ?: false
        allowedHosts = readStringList(params?.get("allowedHosts"))
        allowedUrlSubstrings = readStringList(params?.get("allowedUrlSubstrings"))

        try {
            val cm = CookieManager.getInstance()
            cm.setAcceptCookie(true)
            cm.setAcceptThirdPartyCookies(webView, true)
        } catch (_: Throwable) {
        }

        webView.settings.apply {
            javaScriptEnabled = true
            domStorageEnabled = true
            databaseEnabled = true
            mediaPlaybackRequiresUserGesture = false
            mixedContentMode = WebSettings.MIXED_CONTENT_COMPATIBILITY_MODE
            loadWithOverviewMode = true
            useWideViewPort = true
            allowFileAccess = false
            allowContentAccess = true
            setSupportMultipleWindows(false)
            javaScriptCanOpenWindowsAutomatically = false
            cacheMode = WebSettings.LOAD_DEFAULT
            userAgentString = if (!initialUa.isNullOrEmpty()) initialUa else defaultUa
        }

        webView.addJavascriptInterface(XcomixJsBridge(), "XcomixPlayer")
        webView.webChromeClient = object : WebChromeClient() {
            override fun onProgressChanged(view: WebView?, newProgress: Int) {
                if (!disposed && (newProgress == 35 || newProgress == 70 || newProgress == 100)) {
                    postToFlutter("onProgress", newProgress)
                }
            }

            override fun onCreateWindow(
                view: WebView?,
                isDialog: Boolean,
                isUserGesture: Boolean,
                resultMsg: android.os.Message?
            ): Boolean {
                // Always block popup / new-tab ad windows.
                return false
            }

            override fun onJsAlert(
                view: WebView?,
                url: String?,
                message: String?,
                result: JsResult?
            ): Boolean {
                result?.cancel()
                return true
            }

            override fun onJsConfirm(
                view: WebView?,
                url: String?,
                message: String?,
                result: JsResult?
            ): Boolean {
                result?.cancel()
                return true
            }

            override fun onJsPrompt(
                view: WebView?,
                url: String?,
                message: String?,
                defaultValue: String?,
                result: JsPromptResult?
            ): Boolean {
                result?.cancel()
                return true
            }

            override fun onJsBeforeUnload(
                view: WebView?,
                url: String?,
                message: String?,
                result: JsResult?
            ): Boolean {
                result?.confirm()
                return true
            }

            override fun getDefaultVideoPoster(): Bitmap {
                return Bitmap.createBitmap(1, 1, Bitmap.Config.ARGB_8888).apply {
                    eraseColor(Color.rgb(5, 6, 15))
                }
            }

            override fun onShowCustomView(view: View?, callback: CustomViewCallback?) {
                if (view == null) return
                if (customView != null) {
                    callback?.onCustomViewHidden()
                    return
                }
                customView = view
                customViewCallback = callback
                webView.visibility = View.GONE
                container.addView(
                    view,
                    FrameLayout.LayoutParams(
                        ViewGroup.LayoutParams.MATCH_PARENT,
                        ViewGroup.LayoutParams.MATCH_PARENT
                    )
                )
            }

            override fun onHideCustomView() {
                val cv = customView ?: return
                container.removeView(cv)
                customView = null
                try {
                    customViewCallback?.onCustomViewHidden()
                } catch (_: Throwable) {
                }
                customViewCallback = null
                webView.visibility = View.VISIBLE
            }
        }

        webView.webViewClient = object : WebViewClient() {
            override fun onPageStarted(view: WebView?, url: String?, favicon: Bitmap?) {
                val safeUrl = url ?: ""
                if (safeUrl.startsWith("http")) {
                    currentMainHost = Uri.parse(safeUrl).host?.lowercase() ?: ""
                }
                postToFlutter("onPageStarted", safeUrl)
            }

            override fun onPageFinished(view: WebView?, url: String?) {
                postToFlutter("onPageFinished", url ?: "")
            }

            override fun onReceivedError(
                view: WebView?,
                request: WebResourceRequest?,
                error: WebResourceError?
            ) {
                val isMain = request?.isForMainFrame == true
                if (!isMain) return
                val desc = error?.description?.toString() ?: ""
                val code = error?.errorCode ?: -1
                postToFlutter(
                    "onError",
                    mapOf(
                        "description" to desc,
                        "errorCode" to code,
                        "isMainFrame" to true
                    )
                )
            }

            override fun onReceivedHttpError(
                view: WebView?,
                request: WebResourceRequest?,
                errorResponse: WebResourceResponse?
            ) {
                if (!adBlockEnabled || disposed) return
                if (request?.isForMainFrame != true) return
                val code = errorResponse?.statusCode ?: return
                if (code == 404 || code == 410 || code == 500 || code == 502 || code == 503 || code == 504) {
                    postToFlutter(
                        "onError",
                        mapOf(
                            "description" to "HTTP $code",
                            "errorCode" to code,
                            "isMainFrame" to true
                        )
                    )
                }
            }

            override fun shouldOverrideUrlLoading(
                view: WebView?,
                request: WebResourceRequest?
            ): Boolean {
                val uri = request?.url ?: return false
                val url = uri.toString()
                if (url == "about:blank") return false
                val scheme = uri.scheme?.lowercase() ?: ""
                if (scheme != "http" && scheme != "https") return true

                val host = uri.host?.lowercase() ?: ""
                if (badHostRegex.containsMatchIn(host)) return true

                if (request.isForMainFrame) {
                    val mainHost = currentMainHost
                    val sameOrigin = mainHost.isEmpty() ||
                        host == mainHost ||
                        host.endsWith(".$mainHost") ||
                        mainHost.endsWith(".$host")
                    val allowedByHost = allowedHosts.any { kw ->
                        kw.isNotEmpty() && host.contains(kw)
                    }
                    val allowedBySub = allowedUrlSubstrings.any { sub ->
                        sub.isNotEmpty() && url.contains(sub)
                    }
                    if (!sameOrigin && !allowedByHost && !allowedBySub) {
                        return true
                    }
                }
                return false
            }

            override fun shouldInterceptRequest(
                view: WebView?,
                request: WebResourceRequest?
            ): WebResourceResponse? {
                if (request != null && !disposed) {
                    val reqUrl = request.url?.toString() ?: ""
                    val reqHost = request.url?.host?.lowercase() ?: ""
                    val reqLower = reqUrl.lowercase()
                    if (!request.isForMainFrame && reqHost.isNotEmpty()) {
                        val isBadHost = badHostRegex.containsMatchIn(reqHost)
                        val isBadAdPath = adBlockEnabled &&
                            !reqLower.contains(".m3u8") &&
                            !reqLower.contains(".mpd") &&
                            !reqLower.contains(".mp4") &&
                            !reqLower.contains(".ts") &&
                            !reqLower.contains(".m4s") &&
                            adBlockPathRegex.containsMatchIn(reqLower)
                        if (isBadHost || isBadAdPath) {
                            return emptyBlockedResponse(request, reqLower)
                        }
                    }
                    if (sniffingEnabled) {
                        inspectRequest(request)
                    }
                }
                return null
            }
        }

        container.addView(
            webView,
            FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.MATCH_PARENT
            )
        )

        val initialUrl = (params?.get("initialUrl") as? String)?.trim()
        val initialHeaders = readStringMap(params?.get("initialHeaders"))
        if (!initialUrl.isNullOrEmpty()) {
            loadTargetUrl(initialUrl, initialHeaders)
        }
    }

    private fun emptyBlockedResponse(
        request: WebResourceRequest,
        lowerUrl: String
    ): WebResourceResponse {
        val dest = findHeader(request.requestHeaders ?: emptyMap(), "sec-fetch-dest").lowercase()
        val mime = when {
            dest == "script" || lowerUrl.contains(".js") -> "application/javascript"
            dest == "style" || lowerUrl.contains(".css") -> "text/css"
            dest == "iframe" || dest == "document" || lowerUrl.contains(".html") -> "text/html"
            else -> "text/plain"
        }
        return WebResourceResponse(
            mime,
            "utf-8",
            ByteArrayInputStream(ByteArray(0))
        )
    }

    private inner class XcomixJsBridge {
        @JavascriptInterface
        fun postMessage(msg: String?) {
            if (disposed || msg == null) return
            postToFlutter("jsMessage", msg)
        }
    }

    private fun inspectRequest(request: WebResourceRequest) {
        try {
            val uri = request.url ?: return
            val scheme = uri.scheme?.lowercase() ?: return
            if (scheme != "http" && scheme != "https") return
            val url = uri.toString()
            val lower = url.lowercase()
            if (lower.contains("127.0.0.1") || lower.contains("localhost")) return
            val host = uri.host?.lowercase() ?: return
            if (badHostRegex.containsMatchIn(host)) return

            val reqHeaders = request.requestHeaders ?: emptyMap()
            val referer = findHeader(reqHeaders, "referer")
            val origin = findHeader(reqHeaders, "origin")
            val ua = findHeader(reqHeaders, "user-agent")
            val accept = findHeader(reqHeaders, "accept").lowercase()
            val dest = findHeader(reqHeaders, "sec-fetch-dest").lowercase()

            if (subExtRegex.containsMatchIn(lower)) {
                if (seenSubs.size < 30 && seenSubs.add(url)) {
                    val cookie = readCookieSafe(url)
                    postToFlutter(
                        "onSubtitle",
                        mapOf(
                            "url" to url,
                            "ref" to referer,
                            "origin" to origin,
                            "cookie" to cookie
                        )
                    )
                }
                return
            }

            if (badPathRegex.containsMatchIn(lower)) return
            if (seenMedia.size >= 60) return

            val hasExt = mediaExtRegex.containsMatchIn(lower)
            val isHlsExt = lower.contains(".m3u8") || hlsHintRegex.containsMatchIn(lower)
            val isDashExt = dashHintRegex.containsMatchIn(lower) || accept.contains("dash+xml")
            val isDisguisedHls = !hasExt &&
                !isHlsExt &&
                !isDashExt &&
                !accept.contains("text/html") &&
                (accept.contains("mpegurl") || disguisedHlsRegex.containsMatchIn(lower)) &&
                dest != "document" &&
                dest != "script" &&
                dest != "style" &&
                dest != "image" &&
                dest != "font"
            val isVideoDest = !hasExt && !isHlsExt && !isDashExt && dest == "video"

            if (!hasExt && !isHlsExt && !isDashExt && !isDisguisedHls && !isVideoDest) return

            val isHls = isHlsExt || isDisguisedHls
            val isDash = !isHls && isDashExt
            val tag = when {
                isHlsExt -> "native"
                isDashExt -> "native-dash"
                hasExt -> "native"
                isDisguisedHls -> "native-hls"
                else -> "native-video"
            }
            val mime = when {
                isHls -> "application/vnd.apple.mpegurl"
                isDash -> "application/dash+xml"
                else -> "video/mp4"
            }
            val score = scoreCandidate(lower, isHls, isDash, isDisguisedHls, isVideoDest)

            if (!seenMedia.add(url)) return
            val cookie = readCookieSafe(url)
            postToFlutter(
                "onMedia",
                mapOf(
                    "url" to url,
                    "isHls" to isHls,
                    "isDash" to isDash,
                    "mime" to mime,
                    "score" to score,
                    "tag" to tag,
                    "ref" to referer,
                    "origin" to origin,
                    "ua" to ua,
                    "cookie" to cookie
                )
            )
        } catch (_: Throwable) {
        }
    }

    private fun scoreCandidate(
        lower: String,
        isHls: Boolean,
        isDash: Boolean,
        isDisguisedHls: Boolean,
        isVideoDest: Boolean
    ): Int {
        if (isDisguisedHls) return 82
        if (isDash) return 96
        if (isVideoDest) return 74
        var score = if (isHls) 105 else 65
        if (isHls) {
            if (lower.contains("master") || lower.contains("playlist") || lower.contains("index")) {
                score += 40
            }
            if (variantHlsRegex.containsMatchIn(lower)) {
                score -= 25
            }
        } else {
            when {
                lower.contains("2160") || lower.contains("4k") -> score += 28
                lower.contains("1080") -> score += 20
                lower.contains("720") -> score += 12
            }
            if (lower.contains(".mp4")) score += 5
        }
        return score
    }

    private fun findHeader(headers: Map<String, String>, targetLower: String): String {
        for ((k, v) in headers) {
            if (k.equals(targetLower, ignoreCase = true)) return v
        }
        return ""
    }

    private fun readCookieSafe(url: String): String {
        return try {
            CookieManager.getInstance().getCookie(url) ?: ""
        } catch (_: Throwable) {
            ""
        }
    }

    private fun loadTargetUrl(url: String, headers: Map<String, String>) {
        seenMedia.clear()
        seenSubs.clear()
        currentMainHost = try {
            Uri.parse(url).host?.lowercase() ?: ""
        } catch (_: Throwable) {
            ""
        }
        if (headers.isEmpty()) {
            webView.loadUrl(url)
        } else {
            webView.loadUrl(url, headers)
        }
    }

    private fun postToFlutter(method: String, arguments: Any?) {
        if (disposed) return
        mainHandler.post {
            if (!disposed) {
                try {
                    channel.invokeMethod(method, arguments)
                } catch (_: Throwable) {
                }
            }
        }
    }

    override fun getView(): View = container

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        if (disposed) {
            result.success(null)
            return
        }
        when (call.method) {
            "loadUrl" -> {
                val url = call.argument<String>("url") ?: ""
                val headers = readStringMap(call.argument<Any>("headers"))
                val hosts = call.argument<Any>("allowedHosts")
                if (hosts != null) allowedHosts = readStringList(hosts)
                val subs = call.argument<Any>("allowedUrlSubstrings")
                if (subs != null) allowedUrlSubstrings = readStringList(subs)
                if (url.isNotEmpty()) loadTargetUrl(url, headers)
                result.success(null)
            }
            "evaluateJavascript" -> {
                val js = call.argument<String>("js") ?: ""
                if (js.isNotEmpty()) {
                    try {
                        webView.evaluateJavascript(js, null)
                    } catch (_: Throwable) {
                    }
                }
                result.success(null)
            }
            "reload" -> {
                seenMedia.clear()
                seenSubs.clear()
                webView.reload()
                result.success(null)
            }
            "stop" -> {
                webView.stopLoading()
                result.success(null)
            }
            "setSniffingEnabled" -> {
                sniffingEnabled = call.argument<Boolean>("enabled") ?: true
                result.success(null)
            }
            "setAdBlockEnabled" -> {
                adBlockEnabled = call.argument<Boolean>("enabled") ?: false
                result.success(null)
            }
            "getCookie" -> {
                val url = call.argument<String>("url") ?: ""
                result.success(if (url.isNotEmpty()) readCookieSafe(url) else "")
            }
            else -> result.notImplemented()
        }
    }

    private fun readStringList(raw: Any?): List<String> {
        if (raw !is List<*>) return emptyList()
        return raw.mapNotNull { (it as? String)?.trim()?.lowercase() }.filter { it.isNotEmpty() }
    }

    private fun readStringMap(raw: Any?): Map<String, String> {
        if (raw !is Map<*, *>) return emptyMap()
        val out = LinkedHashMap<String, String>()
        for ((k, v) in raw) {
            val ks = k as? String ?: continue
            val vs = v as? String ?: continue
            if (ks.isNotEmpty() && vs.isNotEmpty()) out[ks] = vs
        }
        return out
    }

    override fun dispose() {
        disposed = true
        channel.setMethodCallHandler(null)
        val cleanup = Runnable {
            try {
                customView?.let { container.removeView(it) }
                customView = null
                customViewCallback = null
                webView.stopLoading()
                webView.loadUrl("about:blank")
                webView.removeJavascriptInterface("XcomixPlayer")
                webView.webChromeClient = null
                webView.webViewClient = WebViewClient()
                container.removeAllViews()
                webView.destroy()
            } catch (_: Throwable) {
            }
        }
        if (Looper.myLooper() == Looper.getMainLooper()) {
            cleanup.run()
        } else {
            mainHandler.post(cleanup)
        }
    }
}
