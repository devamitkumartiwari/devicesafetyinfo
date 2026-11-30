package com.devamitkumartiwari.device_safety_info.features.screen_protection

import android.app.Activity
import android.content.Context
import android.hardware.display.DisplayManager
import android.os.Build
import android.view.Display

/**
 * Classifies the displays the app can see. Shared by the capture check, the capture stream and
 * the capture overlay so they always agree.
 *
 * Mirroring: a display other than the default one and the one this app is on, that is switched
 * on and is neither a presentation display nor private. Recording and mirroring virtual
 * displays look like this. A foldable's cover screen, which is off while the phone is open (and
 * is the app's own display while it's closed), doesn't.
 *
 * External display: a presentation display (HDMI, Cast receiver), usually legitimate.
 */
object ScreenCaptureDetector {

    /** What matters about one display. */
    data class DisplayInfo(val id: Int, val flags: Int, val state: Int)

    /** Whether any of [displays] looks like a mirroring or recording display. Pure, for tests. */
    fun isMirroring(displays: List<DisplayInfo>, ownDisplayId: Int): Boolean =
        displays.any {
            it.id != Display.DEFAULT_DISPLAY && it.id != ownDisplayId &&
                it.state == Display.STATE_ON &&
                it.flags and (Display.FLAG_PRESENTATION or Display.FLAG_PRIVATE) == 0
        }

    /** Whether any of [displays] is an external presentation display. Pure, for tests. */
    fun hasExternalDisplay(displays: List<DisplayInfo>, ownDisplayId: Int): Boolean =
        displays.any {
            it.id != Display.DEFAULT_DISPLAY && it.id != ownDisplayId &&
                it.flags and Display.FLAG_PRESENTATION != 0
        }

    fun displays(context: Context): List<DisplayInfo> = try {
        (context.getSystemService(Context.DISPLAY_SERVICE) as? DisplayManager)
            ?.displays.orEmpty()
            .map { DisplayInfo(it.displayId, it.flags, it.state) }
    } catch (_: Exception) {
        emptyList()
    }

    /** The display [activity] is shown on, or the default display. */
    fun ownDisplayId(activity: Activity?): Int = try {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            activity?.display?.displayId
        } else {
            @Suppress("DEPRECATION")
            activity?.windowManager?.defaultDisplay?.displayId
        } ?: Display.DEFAULT_DISPLAY
    } catch (_: Exception) {
        Display.DEFAULT_DISPLAY
    }

    fun isScreenBeingCaptured(context: Context, activity: Activity?): Boolean =
        isMirroring(displays(context), ownDisplayId(activity))
}
