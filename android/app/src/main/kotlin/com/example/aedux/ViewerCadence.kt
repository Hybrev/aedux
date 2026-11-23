package com.example.aedux

import android.util.Log
import android.view.Choreographer
import android.view.Window

internal class ViewerCadence(private val window: Window) : Choreographer.FrameCallback {
    private var previous: Float? = null
    private var start = 0L
    private var intervals = 0

    fun request(rate: Int, diagnostics: Boolean) {
        val choreographer = Choreographer.getInstance()
        choreographer.removeFrameCallback(this)
        val attributes = window.attributes
        if (rate > 0) {
            if (previous == null) previous = attributes.preferredRefreshRate
            attributes.preferredRefreshRate = rate.toFloat()
        } else {
            attributes.preferredRefreshRate = previous ?: return
            previous = null
        }
        window.attributes = attributes
        start = 0L
        intervals = 0
        if (rate > 0 && diagnostics) choreographer.postFrameCallback(this)
    }

    override fun doFrame(frameTimeNanos: Long) {
        if (start == 0L) start = frameTimeNanos else intervals++
        val elapsed = frameTimeNanos - start
        if (elapsed >= 2_000_000_000L) {
            Log.i("Aedux", "viewer_vsync_hz=" + intervals * 1e9 / elapsed)
            start = frameTimeNanos
            intervals = 0
        }
        Choreographer.getInstance().postFrameCallback(this)
    }
}
