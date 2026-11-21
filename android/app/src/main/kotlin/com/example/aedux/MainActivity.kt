package com.example.aedux

import android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var immersive = false
    private var previousBarsBehavior: Int? = null
    private var viewerWindowChannel: MethodChannel? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val channel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "aedux/viewer_window"
        )
        viewerWindowChannel = channel
        channel.setMethodCallHandler { call, result ->
            if (call.method != "setImmersive" && call.method != "setKeepScreenOn") {
                result.notImplemented()
                return@setMethodCallHandler
            }
            val enabled = call.arguments as? Boolean
            if (enabled == null) {
                result.error("invalid_argument", "Expected a Boolean.", null)
                return@setMethodCallHandler
            }
            when (call.method) {
                "setImmersive" -> applyViewerImmersiveMode(enabled)
                "setKeepScreenOn" -> {
                    if (enabled) window.addFlags(FLAG_KEEP_SCREEN_ON)
                    else window.clearFlags(FLAG_KEEP_SCREEN_ON)
                }
            }
            result.success(null)
        }
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        viewerWindowChannel?.setMethodCallHandler(null)
        viewerWindowChannel = null
        window.clearFlags(FLAG_KEEP_SCREEN_ON)
        super.cleanUpFlutterEngine(flutterEngine)
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus && immersive) applyViewerImmersiveMode(true)
    }

    private fun applyViewerImmersiveMode(enabled: Boolean) {
        val controller = WindowCompat.getInsetsController(window, window.decorView)
        val bars = WindowInsetsCompat.Type.statusBars() or WindowInsetsCompat.Type.navigationBars()
        if (enabled) {
            if (!immersive) previousBarsBehavior = controller.systemBarsBehavior
            controller.systemBarsBehavior =
                WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
            controller.hide(bars)
        } else {
            controller.show(bars)
            previousBarsBehavior?.let { controller.systemBarsBehavior = it }
            previousBarsBehavior = null
        }
        immersive = enabled
    }
}
