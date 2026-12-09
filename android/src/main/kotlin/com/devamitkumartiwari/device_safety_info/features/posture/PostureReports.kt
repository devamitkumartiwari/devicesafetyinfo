package com.devamitkumartiwari.device_safety_info.features.posture

import android.content.Context
import android.content.IntentFilter
import android.os.Build
import android.provider.Settings
import com.devamitkumartiwari.device_safety_info.core.RiskLevel
import com.devamitkumartiwari.device_safety_info.core.RiskReport
import com.devamitkumartiwari.device_safety_info.core.RiskSignal

/** Turns the individual posture checks into signal reports. All of these read Settings or
 *  PackageManager, so callers run them on the BackgroundRunner. */
object PostureReports {

    /**
     * Developer options, USB debugging and Wireless debugging (Android 11+). All high risk: with
     * ADB on, a connected computer can install, inspect and drive apps. ADB is reported even
     * when Developer options is switched off, because some OEM builds leave it running.
     *
     * `developer_mode.usb_connected` is added while a computer is attached by cable with USB
     * debugging on, so apps can block only a live connection (lower `adb_enabled`, keep this).
     */
    fun developerMode(context: Context): RiskReport {
        val usbDebugging = globalFlag(context, Settings.Global.ADB_ENABLED)
        return RiskReport(
            developerModeSignals(
                devOptions = DevelopmentModeCheck.isDevMode(context),
                usbDebugging = usbDebugging,
                wirelessDebugging = Build.VERSION.SDK_INT >= 30 && globalFlag(context, ADB_WIFI_ENABLED),
                usbConnected = usbDebugging && isAdbConnected(context),
            ),
        )
    }

    /** The developer-mode signals for the given setting values. Pure, for tests. */
    fun developerModeSignals(
        devOptions: Boolean,
        usbDebugging: Boolean,
        wirelessDebugging: Boolean,
        usbConnected: Boolean = false,
    ): List<RiskSignal> = buildList {
        if (devOptions) add(RiskSignal("developer_mode.enabled", highRisk = true))
        if (usbDebugging) add(RiskSignal("developer_mode.adb_enabled", highRisk = true))
        if (wirelessDebugging) add(RiskSignal("developer_mode.adb_wifi_enabled", highRisk = true))
        if (usbConnected) add(RiskSignal("developer_mode.usb_connected", highRisk = true))
    }

    // UsbManager.ACTION_USB_STATE is hidden; the action has been stable since Android 4.
    private const val ACTION_USB_STATE = "android.hardware.usb.action.USB_STATE"

    /**
     * Whether a computer is attached by USB right now with ADB active, from the sticky
     * USB_STATE broadcast (the adb_enabled setting alone stays on with no cable). A null
     * receiver only reads the last sticky value; nothing is registered.
     */
    private fun isAdbConnected(context: Context): Boolean = try {
        val filter = IntentFilter(ACTION_USB_STATE)
        val state = if (Build.VERSION.SDK_INT >= 33) {
            context.registerReceiver(null, filter, Context.RECEIVER_EXPORTED)
        } else {
            context.registerReceiver(null, filter)
        }
        state != null && state.getBooleanExtra("connected", false) && state.getBooleanExtra("adb", false)
    } catch (_: Exception) {
        false
    }

    // Settings.Global.ADB_WIFI_ENABLED is hidden; the key has been stable since Android 11.
    private const val ADB_WIFI_ENABLED = "adb_wifi_enabled"

    private fun globalFlag(context: Context, key: String): Boolean = try {
        Settings.Global.getInt(context.contentResolver, key, 0) != 0
    } catch (_: Exception) {
        false
    }

    fun screenLock(context: Context): RiskReport =
        RiskReport.of(!ScreenLockCheck.isDeviceScreenLocked(context), "screen_lock.none", highRisk = true)

    fun storeInstall(context: Context): RiskReport =
        RiskReport.of(
            !StoreInstallCheck.isInstalledFromStore(context),
            "store_install.unknown_installer",
            highRisk = false,
        )

    fun externalStorage(context: Context): RiskReport =
        RiskReport.of(
            ExternalStorageCheck.isExternalStorage(context),
            "external_storage.installed",
            highRisk = false,
        )

    fun unknownSources(context: Context): RiskReport =
        RiskReport.of(
            UnknownSourcesCheck.isUnknownSourcesEnabled(context),
            "unknown_sources.allowed",
            highRisk = false,
        )

    /**
     * Setting value 1 = enabled, -1 = disabled (medium), anything else = unknown (low). Never
     * high: newer Play Store versions keep the switch in their own storage, so a stale -1 can't
     * be told apart from a real "off". Play Integrity's playProtectVerdict is the reliable source.
     */
    fun playProtect(context: Context): RiskReport = when (PlayProtectStatusCheck.getStatus(context)) {
        1 -> RiskReport.EMPTY
        -1 -> RiskReport(listOf(RiskSignal("play_protect.disabled", RiskLevel.MEDIUM)))
        else -> RiskReport(listOf(RiskSignal("play_protect.unknown", highRisk = false)))
    }
}
