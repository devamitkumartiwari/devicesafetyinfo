package com.devamitkumartiwari.device_safety_info

import android.view.Display
import com.devamitkumartiwari.device_safety_info.features.clipboard.ClipboardProtectionManager
import com.devamitkumartiwari.device_safety_info.features.screen_protection.ScreenCaptureDetector
import com.devamitkumartiwari.device_safety_info.features.screen_protection.ScreenCaptureDetector.DisplayInfo
import kotlin.test.Test
import kotlin.test.assertFalse
import kotlin.test.assertTrue

class ScreenCaptureDetectorTest {
    private val phone = DisplayInfo(Display.DEFAULT_DISPLAY, 0, Display.STATE_ON)

    @Test
    fun phoneAloneIsNotCaptured() {
        assertFalse(ScreenCaptureDetector.isMirroring(listOf(phone), Display.DEFAULT_DISPLAY))
    }

    @Test
    fun virtualMirroringDisplayIsCaptured() {
        val mirror = DisplayInfo(7, 0, Display.STATE_ON)
        assertTrue(ScreenCaptureDetector.isMirroring(listOf(phone, mirror), Display.DEFAULT_DISPLAY))
    }

    @Test
    fun foldableCoverScreenIsNotCaptured() {
        // Phone open: the cover screen is off.
        val coverOff = DisplayInfo(1, 0, Display.STATE_OFF)
        assertFalse(ScreenCaptureDetector.isMirroring(listOf(phone, coverOff), Display.DEFAULT_DISPLAY))
        // Phone closed, app on the cover screen: that's the app's own display.
        val coverOn = DisplayInfo(1, 0, Display.STATE_ON)
        val innerOff = DisplayInfo(Display.DEFAULT_DISPLAY, 0, Display.STATE_OFF)
        assertFalse(ScreenCaptureDetector.isMirroring(listOf(innerOff, coverOn), ownDisplayId = 1))
    }

    @Test
    fun presentationAndPrivateDisplaysAreNotMirroring() {
        val hdmi = DisplayInfo(2, Display.FLAG_PRESENTATION, Display.STATE_ON)
        val ownVirtual = DisplayInfo(3, Display.FLAG_PRIVATE, Display.STATE_ON)
        val displays = listOf(phone, hdmi, ownVirtual)
        assertFalse(ScreenCaptureDetector.isMirroring(displays, Display.DEFAULT_DISPLAY))
        assertTrue(ScreenCaptureDetector.hasExternalDisplay(displays, Display.DEFAULT_DISPLAY))
    }
}

class ClipboardOwnershipTest {
    @Test
    fun onlyTheLastOwnClipCounts() {
        assertTrue(ClipboardProtectionManager.isOwn("a", "a"))
        assertFalse(ClipboardProtectionManager.isOwn("b", "a"), "a newer copy of ours")
        assertFalse(ClipboardProtectionManager.isOwn(null, "a"), "another app's clip")
        assertFalse(ClipboardProtectionManager.isOwn(null, null), "nothing copied yet")
    }
}
