package com.example.aedux

import android.os.Build
import android.view.RoundedCorner
import android.view.Window
import android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON
import androidx.core.view.ViewCompat
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat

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

    fun hudInsets(): List<Double>? {
        val decor = window.decorView
        val insets = ViewCompat.getRootWindowInsets(decor) ?: return null
        val safe = insets.getInsetsIgnoringVisibility(
            WindowInsetsCompat.Type.systemBars() or WindowInsetsCompat.Type.displayCutout()
        )
        var left = safe.left
        var right = safe.right
        var top = safe.top
        var bottom = safe.bottom
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            val root = decor.rootWindowInsets
            val tl = root?.getRoundedCorner(RoundedCorner.POSITION_TOP_LEFT)?.radius ?: 0
            val tr = root?.getRoundedCorner(RoundedCorner.POSITION_TOP_RIGHT)?.radius ?: 0
            val bl = root?.getRoundedCorner(RoundedCorner.POSITION_BOTTOM_LEFT)?.radius ?: 0
            val br = root?.getRoundedCorner(RoundedCorner.POSITION_BOTTOM_RIGHT)?.radius ?: 0
            left = maxOf(left, tl, bl)
            right = maxOf(right, tr, br)
            top = maxOf(top, tl, tr)
            bottom = maxOf(bottom, bl, br)
        }
        val density = decor.resources.displayMetrics.density.toDouble()
        return listOf(left / density, top / density, right / density, bottom / density)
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
