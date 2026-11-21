package com.example.aedux

import android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import android.view.Window

internal class ViewerWindowController(private val window: Window) {
    private var immersive = false
    private var previousBarsBehavior: Int? = null

    fun setKeepScreenOn(enabled: Boolean) {
        if (enabled) window.addFlags(FLAG_KEEP_SCREEN_ON)
        else window.clearFlags(FLAG_KEEP_SCREEN_ON)
    }

    fun restoreOnFocus() {
        if (immersive) setImmersive(true)
    }

    fun close() {
        if (immersive) setImmersive(false)
        setKeepScreenOn(false)
    }

    fun setImmersive(enabled: Boolean) {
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
