package top.xcomix.app

import android.content.Context
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // v1.7.7: Wi-Fi-only downloads need one boolean — is the active
        // network Wi-Fi? A tiny channel beats a whole plugin.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "top.xcomix.app/network")
            .setMethodCallHandler { call, result ->
                if (call.method == "isWifi") {
                    result.success(isOnWifi())
                } else {
                    result.notImplemented()
                }
            }
        // Native WebView PlatformView for UC Browser-style cross-iframe
        // passive media & subtitle detection with third-party cookies.
        flutterEngine.platformViewsController.registry.registerViewFactory(
            "top.xcomix.app/smart_webview",
            SmartWebViewFactory(flutterEngine.dartExecutor.binaryMessenger)
        )
    }

    private fun isOnWifi(): Boolean {
        val cm = getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
            ?: return false
        val network = cm.activeNetwork ?: return false
        val caps = cm.getNetworkCapabilities(network) ?: return false
        return caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI)
    }
}
