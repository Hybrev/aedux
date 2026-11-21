package com.example.aedux

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var viewerWindow: ViewerWindowController? = null
    private var clientDisplayChannel: MethodChannel? = null
    private var viewerWindowChannel: MethodChannel? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        clientDisplayChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "aedux/client_display"
        ).also { channel ->
            channel.setMethodCallHandler { call, result ->
                if (call.method == "physicalSize") {
                    val mode = window.decorView.display?.mode
                    result.success(mode?.let {
                        mapOf("width" to it.physicalWidth, "height" to it.physicalHeight)
                    })
                } else {
                    result.notImplemented()
                }
            }
        }
        val viewer = ViewerWindowController(window)
        viewerWindow = viewer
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
                "setImmersive" -> viewer.setImmersive(enabled)
                "setKeepScreenOn" -> viewer.setKeepScreenOn(enabled)
            }
            result.success(null)
        }
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        clientDisplayChannel?.setMethodCallHandler(null)
        clientDisplayChannel = null
        viewerWindowChannel?.setMethodCallHandler(null)
        viewerWindowChannel = null
        viewerWindow?.close()
        viewerWindow = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus) viewerWindow?.restoreOnFocus()
    }
}
