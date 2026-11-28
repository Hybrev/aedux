package com.example.aedux

import android.content.ActivityNotFoundException
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.Settings
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var viewerCadence: ViewerCadence? = null
    private var viewerWindow: ViewerWindowController? = null
    private var clientDisplayChannel: MethodChannel? = null
    private var deviceInfoChannel: MethodChannel? = null
    private var viewerWindowChannel: MethodChannel? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        deviceInfoChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "aedux/device_info"
        ).also { channel ->
            channel.setMethodCallHandler { call, result ->
                if (call.method == "deviceName") {
                    result.success(deviceName())
                } else if (call.method == "openAppSettings") {
                    try {
                        startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                            Uri.fromParts("package", packageName, null)))
                        result.success(null)
                    } catch (_: ActivityNotFoundException) {
                        result.error("settings_unavailable", null, null)
                    }
                } else {
                    result.notImplemented()
                }
            }
        }
        val cadence = ViewerCadence(window)
        viewerCadence = cadence
        clientDisplayChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "aedux/client_display"
        ).also { channel ->
            channel.setMethodCallHandler { call, result ->
                if (call.method == "physicalSize") {
                    val display = window.decorView.display
                    val mode = display?.mode
                    result.success(mode?.let {
                        val rates = display.supportedModes.filter { candidate ->
                            candidate.physicalWidth == it.physicalWidth &&
                                candidate.physicalHeight == it.physicalHeight
                        }.flatMap { candidate ->
                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                                listOf(candidate.refreshRate) + candidate.alternativeRefreshRates.toList()
                            } else listOf(candidate.refreshRate)
                        }.distinct().map { hz -> hz.toDouble() }
                        mapOf("width" to it.physicalWidth, "height" to it.physicalHeight,
                            "refreshRates" to rates)
                    })
                } else if (call.method == "viewerRefreshRate") {
                    cadence.request(call.argument<Int>("rate") ?: 0,
                        call.argument<Boolean>("diagnostics") == true)
                    result.success(null)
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
            if (call.method == "hudInsets") {
                result.success(viewer.hudInsets())
                return@setMethodCallHandler
            }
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
        deviceInfoChannel?.setMethodCallHandler(null)
        deviceInfoChannel = null
        viewerCadence?.request(0, false)
        viewerCadence = null
        clientDisplayChannel?.setMethodCallHandler(null)
        clientDisplayChannel = null
        viewerWindowChannel?.setMethodCallHandler(null)
        viewerWindowChannel = null
        viewerWindow?.close()
        viewerWindow = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    private fun deviceName(): String? {
        val configuredName = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N_MR1) {
            try {
                Settings.Global.getString(contentResolver, Settings.Global.DEVICE_NAME)
            } catch (_: SecurityException) {
                null
            }
        } else {
            null
        }
        return configuredName?.takeIf { it.isNotBlank() } ?: Build.MODEL
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus) viewerWindow?.restoreOnFocus()
    }
}
