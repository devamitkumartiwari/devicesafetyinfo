package com.devamitkumartiwari.device_safety_info.features.screen_protection

import android.content.Context
import android.hardware.display.DisplayManager
import com.devamitkumartiwari.device_safety_info.core.Disposable
import com.devamitkumartiwari.device_safety_info.core.PluginHost
import com.devamitkumartiwari.device_safety_info.generated.PigeonEventSink
import com.devamitkumartiwari.device_safety_info.generated.ScreenCaptureChangedStreamHandler

/**
 * Watches for displays being added or removed (screen mirroring, recording virtual displays)
 * and reports the capture state. Other components (the screenshot overlay) can subscribe with
 * [addStateListener] independently of the Dart stream.
 */
class ScreenCaptureMonitor(private val host: PluginHost) :
    ScreenCaptureChangedStreamHandler(), Disposable {

    // Read on each use: a lazy value would stay null if first read before the engine attached.
    private val displayManager: DisplayManager?
        get() = host.context?.getSystemService(Context.DISPLAY_SERVICE) as? DisplayManager

    // The manager the listener was registered on, so it's unregistered from the same one.
    private var registeredOn: DisplayManager? = null
    private var displayListener: DisplayManager.DisplayListener? = null
    private var sink: PigeonEventSink<Boolean>? = null
    private val stateListeners = mutableListOf<(Boolean) -> Unit>()

    fun isCurrentlyCaptured(): Boolean =
        host.context?.let { ScreenCaptureDetector.isScreenBeingCaptured(it, host.activity) } ?: false

    fun addStateListener(listener: (Boolean) -> Unit) {
        stateListeners.add(listener)
        ensureRegistered()
    }

    fun removeStateListener(listener: (Boolean) -> Unit) {
        stateListeners.remove(listener)
        unregisterIfUnused()
    }

    override fun onListen(p0: Any?, sink: PigeonEventSink<Boolean>) {
        this.sink = sink
        ensureRegistered()
        val captured = isCurrentlyCaptured()
        lastCaptured = captured
        sink.success(captured)
    }

    override fun onCancel(p0: Any?) {
        sink = null
        unregisterIfUnused()
    }

    private fun ensureRegistered() {
        if (displayListener != null) return
        val listener = object : DisplayManager.DisplayListener {
            override fun onDisplayAdded(displayId: Int) = update()
            override fun onDisplayRemoved(displayId: Int) = update()
            // A display switching on or off (e.g. a foldable's cover screen) changes the result.
            override fun onDisplayChanged(displayId: Int) = update()
        }
        val dm = displayManager ?: return
        dm.registerDisplayListener(listener, null)
        registeredOn = dm
        displayListener = listener
    }

    private fun unregisterIfUnused() {
        if (sink != null || stateListeners.isNotEmpty()) return
        displayListener?.let { registeredOn?.unregisterDisplayListener(it) }
        displayListener = null
        registeredOn = null
        lastCaptured = null
    }

    // Last state reported, so frequent onDisplayChanged calls (rotation, refresh rate) only
    // produce an event when the captured state actually changes.
    private var lastCaptured: Boolean? = null

    private fun update() {
        val captured = isCurrentlyCaptured()
        if (captured == lastCaptured) return
        lastCaptured = captured
        sink?.success(captured)
        stateListeners.toList().forEach { it(captured) }
    }

    override fun dispose() {
        sink = null
        stateListeners.clear()
        unregisterIfUnused()
    }
}
