package com.devamitkumartiwari.device_safety_info

import com.devamitkumartiwari.device_safety_info.core.RiskLevel
import com.devamitkumartiwari.device_safety_info.core.RiskSignal
import com.devamitkumartiwari.device_safety_info.features.emulator.RealDeviceCheck
import com.devamitkumartiwari.device_safety_info.features.root.MountChecker
import com.devamitkumartiwari.device_safety_info.features.root.RootCommandsChecker
import com.devamitkumartiwari.device_safety_info.features.root.RootPackagesChecker
import com.devamitkumartiwari.device_safety_info.features.root.SystemPropsChecker
import com.devamitkumartiwari.device_safety_info.generated.SignalLevelMsg
import java.io.File
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

/**
 * Pins each signal to its tier. light blocks HIGH, standard blocks MEDIUM and HIGH, strict blocks
 * everything, so a signal moving between levels changes who gets blocked.
 */
class ThreeTierLevelsTest {

    private fun levels(signals: List<RiskSignal>) =
        signals.associate { it.id.replace(File.separatorChar, '/') to it.level }

    @Test
    fun rootMediumSignals() {
        val mounts = levels(
            MountChecker.signals(
                sequenceOf(
                    "/dev/block/dm-0 /system ext4 rw,seclabel 0 0",
                    "/dev/block/dm-2 /vendor ext4 rw,seclabel 0 0",
                    "overlay /product/app overlay ro,lowerdir=/mnt/vendor/mi_ext/product/app:/product/app 0 0",
                    "magisk /system/bin tmpfs rw,seclabel 0 0",
                ),
            ),
        )
        assertEquals(RiskLevel.MEDIUM, mounts["root.system_rw:/system"])
        // OEM layouts stay low, so even the standard tier doesn't block those phones.
        assertEquals(RiskLevel.LOW, mounts["root.system_rw_partition:/vendor"])
        assertEquals(RiskLevel.LOW, mounts["root.system_overlay:/product/app"])
        assertEquals(RiskLevel.HIGH, mounts["root.mount_marker:/system/bin"])

        val props = mapOf(
            "ro.boot.selinux" to "permissive", "ro.build.selinux" to "0",
            "persist.sys.root_access" to "1", "ro.debuggable" to "1", "ro.build.type" to "user",
            "ro.build.tags" to "test-keys", "ro.boot.vbmeta.device_state" to "unlocked", "ro.secure" to "0",
        )
        val p = levels(SystemPropsChecker.signals { props[it] })
        assertEquals(RiskLevel.MEDIUM, p["root.selinux_permissive:permissive"])
        assertEquals(RiskLevel.MEDIUM, p["root.selinux_disabled:0"])
        assertEquals(RiskLevel.MEDIUM, p["root.lineage_root_access:1"])
        assertEquals(RiskLevel.MEDIUM, p["root.debuggable_user_build"])
        assertEquals(RiskLevel.LOW, p["root.test_keys:test-keys"])
        assertEquals(RiskLevel.LOW, p["root.bootloader_unlocked:unlocked"])
        assertEquals(RiskLevel.HIGH, p["root.ro_secure_off:0"])

        val bins = levels(
            RootCommandsChecker.signals(
                path = "/system/bin",
                isFile = { it.name == "su" || it.name == "ksud" },
                canExecute = { true },
            ),
        )
        assertEquals(RiskLevel.MEDIUM, bins["root.binary_executable:/system/bin/su"])
        assertEquals(RiskLevel.HIGH, bins["root.binary_executable:/system/bin/ksud"])

        val apps = levels(
            RootPackagesChecker.signals(isInstalled = { it == "com.kingo.root" || it == "com.topjohnwu.magisk" }),
        )
        assertEquals(RiskLevel.MEDIUM, apps["root.root_tool_app:com.kingo.root"])
        assertEquals(RiskLevel.HIGH, apps["root.manager_app:com.topjohnwu.magisk"])
    }

    @Test
    fun emulatorMediumSignals() {
        val fields = mapOf(
            "fingerprint" to "google/husky/husky:15/AP4A/1:user/release-keys", "model" to "Pixel 8 Pro",
            "manufacturer" to "Google", "brand" to "google", "device" to "husky", "product" to "husky",
        )
        val r = levels(
            RealDeviceCheck.evaluate(
                "husky",
                fields,
                exists = { it == "/system/lib/libc_malloc_debug_qemu.so" },
                supportedAbis = listOf("x86_64", "x86"),
                hasMotionSensors = false,
            ) { if (it == "qemu.hw.mainkeys") "0" else null }.signals,
        )
        assertEquals(RiskLevel.MEDIUM, r["emulator.qemu_prop_weak:qemu.hw.mainkeys"])
        assertEquals(RiskLevel.MEDIUM, r["emulator.file_weak:/system/lib/libc_malloc_debug_qemu.so"])
        assertEquals(RiskLevel.MEDIUM, r["emulator.x86_only"])
        assertEquals(RiskLevel.LOW, r["emulator.no_motion_sensors"])
        assertTrue(r.values.none { it == RiskLevel.HIGH })
    }

    @Test
    fun mediumIsSentAsMedium() {
        assertEquals(SignalLevelMsg.MEDIUM, RiskSignal("x.y", RiskLevel.MEDIUM).toMsg().level)
        assertEquals(SignalLevelMsg.HIGH, RiskSignal("x.y", highRisk = true).toMsg().level)
        assertEquals(SignalLevelMsg.LOW, RiskSignal("x.y", highRisk = false).toMsg().level)
    }
}
