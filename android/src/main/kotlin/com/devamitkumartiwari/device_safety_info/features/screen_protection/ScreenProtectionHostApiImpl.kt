package com.devamitkumartiwari.device_safety_info.features.screen_protection

import android.app.Activity
import android.content.Context
import android.view.WindowManager
import com.devamitkumartiwari.device_safety_info.core.Disposable
import com.devamitkumartiwari.device_safety_info.core.PluginHost
import com.devamitkumartiwari.device_safety_info.core.RiskReport
import com.devamitkumartiwari.device_safety_info.core.RiskSignal
import com.devamitkumartiwari.device_safety_info.generated.CheckReportMsg
import com.devamitkumartiwari.device_safety_info.generated.OverlayConfigMsg
import com.devamitkumartiwari.device_safety_info.generated.OverlayModeMsg
import com.devamitkumartiwari.device_safety_info.generated.ScreenProtectionHostApi

class ScreenProtectionHostApiImpl(
    private val host: PluginHost,
    private val capture: ScreenCaptureMonitor,
    private val recording: ScreenRecordingMonitor,
) : ScreenProtectionHostApi, Disposable {

    private val overlayManager = ScreenshotOverlayManager(host)
    private var overlayListening = false
    private val captureListener: (Boolean) -> Unit = { updateOverlay() }
    private val recordingListener: (Boolean) -> Unit = { updateOverlay() }

    // The requested state, kept so it survives activity recreation and applies to an activity
    // that attaches after the request (add-to-app, pre-warmed engines).
    private var screenshotsBlocked = false

    override fun blockScreenshots(block: Boolean) {
        screenshotsBlocked = block
        host.activity?.let { ScreenShotManager.setScreenshotBlock(it, block) }
    }

    override fun isScreenshotBlocked(): Boolean {
        val act = host.activity ?: return screenshotsBlocked
        return act.window.attributes.flags and WindowManager.LayoutParams.FLAG_SECURE != 0
    }

    /** Re-applies the screenshot block and the capture overlay to a newly attached activity. */
    fun onActivityAttached() {
        host.activity?.let { if (screenshotsBlocked) ScreenShotManager.setScreenshotBlock(it, true) }
        if (overlayListening) updateOverlay()
    }

    /** Removes the overlay view from the activity that is going away. */
    fun onActivityDetached() = overlayManager.setActive(false)

    override fun setOverlayMode(config: OverlayConfigMsg) {
        val mode = when (config.mode) {
            OverlayModeMsg.NONE -> null
            OverlayModeMsg.BLUR -> OverlayMode.BLUR
            OverlayModeMsg.COLOR -> OverlayMode.COLOR
            OverlayModeMsg.IMAGE -> OverlayMode.IMAGE
        }
        if (mode == null) {
            clearOverlayMode()
            return
        }
        overlayManager.setConfig(
            OverlayConfig(mode, config.blurRadius.toFloat(), config.argbColor?.toInt(), config.imageBytes),
        )
        if (!overlayListening) {
            capture.addStateListener(captureListener)
            recording.addStateListener(recordingListener)
            overlayListening = true
        }
        updateOverlay()
    }

    override fun clearOverlayMode() {
        overlayManager.clear()
        if (overlayListening) {
            capture.removeStateListener(captureListener)
            recording.removeStateListener(recordingListener)
            overlayListening = false
        }
    }

    override fun screenCaptureCheck(): CheckReportMsg = captureReport(host.context, recording, host.activity).toMsg()

    override fun isRecordingDetectionSupported(): Boolean = ScreenRecordingMonitor.isApiSupported

    private fun updateOverlay() {
        overlayManager.setActive(capture.isCurrentlyCaptured() || recording.isCurrentlyRecording())
    }

    override fun dispose() = clearOverlayMode()

    companion object {
        /**
         * High: a mirroring or recording display (see [ScreenCaptureDetector]) or an active
         * recording (Android 15+). Low: a presentation display such as HDMI or a Cast
         * receiver, usually legitimate.
         */
        fun captureReport(
            context: Context?,
            recording: ScreenRecordingMonitor?,
            activity: Activity? = null,
        ): RiskReport {
            context ?: return RiskReport.UNSUPPORTED
            val signals = mutableListOf<RiskSignal>()
            val displays = ScreenCaptureDetector.displays(context)
            val own = ScreenCaptureDetector.ownDisplayId(activity)
            if (ScreenCaptureDetector.isMirroring(displays, own)) {
                signals += RiskSignal("screen_capture.mirroring", highRisk = true)
            }
            if (ScreenCaptureDetector.hasExternalDisplay(displays, own)) {
                signals += RiskSignal("screen_capture.external_display", highRisk = false)
            }
            if (recording?.isCurrentlyRecording() == true) {
                signals += RiskSignal("screen_capture.recording", highRisk = true)
            }
            return RiskReport(signals)
        }
    }
}
