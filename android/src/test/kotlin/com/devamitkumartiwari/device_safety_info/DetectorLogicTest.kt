package com.devamitkumartiwari.device_safety_info

import com.devamitkumartiwari.device_safety_info.core.RiskSignal
import com.devamitkumartiwari.device_safety_info.features.emulator.RealDeviceCheck
import com.devamitkumartiwari.device_safety_info.features.hooking.MemoryMapsScanner
import com.devamitkumartiwari.device_safety_info.features.posture.PostureReports
import com.devamitkumartiwari.device_safety_info.features.root.RootFilesChecker
import com.devamitkumartiwari.device_safety_info.features.root.RootedDeviceCheck
import com.devamitkumartiwari.device_safety_info.features.root.SystemPropsChecker
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertTrue

class SystemPropsCheckerTest {

    private fun signals(vararg props: Pair<String, String>): List<RiskSignal> {
        val map = props.toMap()
        return SystemPropsChecker.signals { map[it] }
    }

    @Test
    fun cleanDeviceHasNoSignals() {
        assertEquals(
            emptyList(),
            signals("ro.secure" to "1", "ro.build.tags" to "release-keys", "ro.boot.verifiedbootstate" to "green"),
        )
    }

    @Test
    fun roSecureOffIsHighRisk() {
        assertEquals(listOf(RiskSignal("root.ro_secure_off:0", true)), signals("ro.secure" to "0"))
    }

    @Test
    fun weakIndicatorsAreLowRisk() {
        val s = signals(
            "ro.build.tags" to "test-keys",
            "ro.bootmode" to "recovery",
            "ro.boot.verifiedbootstate" to "orange",
        )
        assertEquals(
            listOf("root.test_keys:test-keys", "root.recovery_boot:recovery", "root.verifiedboot_unlocked:orange"),
            s.map { it.id },
        )
        assertTrue(s.none { it.highRisk })
    }

    @Test
    fun missingPropertiesAreIgnored() {
        assertEquals(emptyList(), SystemPropsChecker.signals { null })
    }
}

class RootFilesCheckerTest {

    @Test
    fun executableSuIsHighAndNonExecutableIsLow() {
        val present = setOf("/system/xbin/su", "/sbin/su")
        val s = RootFilesChecker.signals(
            exists = { it in present },
            canExecute = { it == "/system/xbin/su" },
        )
        assertEquals(
            listOf(
                RiskSignal("root.su_executable:/system/xbin/su", true),
                RiskSignal("root.su_present:/sbin/su", false),
            ),
            s,
        )
    }

    @Test
    fun magiskIsHighRiskWhenPresent() {
        val s = RootFilesChecker.signals(exists = { it == "/data/adb/magisk" }, canExecute = { false })
        assertEquals(listOf(RiskSignal("root.manager_file:/data/adb/magisk", true)), s)
    }

    @Test
    fun nothingPresent() {
        assertEquals(emptyList(), RootFilesChecker.signals(exists = { false }, canExecute = { true }))
    }
}

class RealDeviceCheckTest {

    private val pixel = mapOf(
        "fingerprint" to "google/husky/husky:15/AP4A/123:user/release-keys",
        "model" to "Pixel 8 Pro",
        "manufacturer" to "Google",
        "brand" to "google",
        "device" to "husky",
        "product" to "husky",
    )

    @Test
    fun realPhoneIsClean() {
        val r = RealDeviceCheck.evaluate("husky", pixel) { null }
        assertEquals(emptyList(), r.signals)
    }

    @Test
    fun emulatorHardwareAndQemuAreHighRisk() {
        val r = RealDeviceCheck.evaluate("ranchu", pixel) { if (it == "ro.kernel.qemu") "1" else null }
        assertEquals(listOf("emulator.hardware:ranchu", "emulator.qemu:ro.kernel.qemu"), r.signals.map { it.id })
        assertTrue(r.isHighRisk)
    }

    @Test
    fun sdkBuildNamesAreHighRisk() {
        val r = RealDeviceCheck.evaluate(
            "goldfish_x86",
            pixel + ("model" to "sdk_gphone64_x86_64") + ("product" to "sdk_gphone64_x86_64"),
        ) { null }
        assertTrue("emulator.build_name:model" in r.signals.map { it.id })
        assertTrue("emulator.build_name:product" in r.signals.map { it.id })
    }

    @Test
    fun genericBrandAndDeviceTogetherAreHigh() {
        val r = RealDeviceCheck.evaluate("x", pixel + ("brand" to "generic") + ("device" to "generic_x86")) { null }
        assertTrue(RiskSignal("emulator.generic_brand_device", true) in r.signals)
        // A field already reported high isn't reported low as well.
        assertTrue(r.signals.none { it.id == "emulator.generic_build:brand" })
    }

    @Test
    fun weakWordsInOneFieldAreLowRiskOnly() {
        val r = RealDeviceCheck.evaluate("mt6765", pixel + ("manufacturer" to "unknown")) { null }
        assertEquals(listOf(RiskSignal("emulator.generic_build:manufacturer", false)), r.signals)
    }

    @Test
    fun genericFingerprintAloneIsLowRisk() {
        // Some budget AOSP phones and GSI ROMs report a generic fingerprint.
        val r = RealDeviceCheck.evaluate(
            "mt6765",
            pixel + ("fingerprint" to "generic/gsi_arm64/generic_arm64:14/UP1A/1:user/release-keys"),
        ) { null }
        assertEquals(listOf(RiskSignal("emulator.generic_build:fingerprint", false)), r.signals)
    }

    @Test
    fun genericFingerprintWithEmulatorEvidenceIsHigh() {
        val r = RealDeviceCheck.evaluate(
            "ranchu",
            pixel + ("fingerprint" to "generic/sdk_x86/generic_x86:10/QSR1/1:userdebug/test-keys"),
        ) { null }
        assertTrue(RiskSignal("emulator.generic_fingerprint", true) in r.signals)
        assertTrue(r.signals.none { it.id == "emulator.generic_build:fingerprint" })
    }

    @Test
    fun newerEmulatorsAreHighRisk() {
        val cuttlefish = RealDeviceCheck.evaluate(
            "cutf_cvm",
            pixel + ("device" to "vsoc_x86_64") + ("product" to "aosp_cf_x86_64_phone"),
        ) { null }
        assertTrue("emulator.hardware:cutf_cvm" in cuttlefish.signals.map { it.id })
        assertTrue("emulator.build_name:device" in cuttlefish.signals.map { it.id })

        val wsa = RealDeviceCheck.evaluate(
            "windows_x86_64",
            pixel + ("model" to "Subsystem for Android(TM)") + ("manufacturer" to "Microsoft Corporation"),
        ) { null }
        assertTrue("emulator.build_name:model" in wsa.signals.map { it.id })

        val waydroid = RealDeviceCheck.evaluate(
            "waydroid",
            pixel + ("brand" to "waydroid") + ("product" to "lineage_waydroid_x86_64"),
        ) { null }
        assertTrue(waydroid.isHighRisk)
    }

    @Test
    fun realPhonesAreNotEmulators() {
        val phones = listOf(
            "exynos2400" to mapOf(
                "fingerprint" to "samsung/e3qxxx/e3q:14/UP1A/S928BXXU1AXB1:user/release-keys",
                "model" to "SM-S928B", "manufacturer" to "samsung", "brand" to "samsung",
                "device" to "e3q", "product" to "e3qxxx",
            ),
            "qcom" to mapOf(
                "fingerprint" to "Xiaomi/shennong/shennong:14/UKQ1/V816.0.6.0:user/release-keys",
                "model" to "23127PN0CG", "manufacturer" to "Xiaomi", "brand" to "Xiaomi",
                "device" to "shennong", "product" to "shennong_global",
            ),
            "mt6789" to mapOf(
                "fingerprint" to "TECNO/CK7n-OP/TECNO-CK7n:13/TP1A/231108V1:user/release-keys",
                "model" to "TECNO CK7n", "manufacturer" to "TECNO", "brand" to "TECNO",
                "device" to "TECNO-CK7n", "product" to "CK7n-OP",
            ),
        )
        for ((hardware, fields) in phones) {
            val r = RealDeviceCheck.evaluate(hardware, fields, supportedAbis = listOf("arm64-v8a")) { null }
            assertEquals(emptyList(), r.signals, "$hardware: ${r.signals}")
        }
        // A Chromebook is x86 only: low risk, never high.
        val chromebook = RealDeviceCheck.evaluate("cheets", pixel, supportedAbis = listOf("x86_64", "x86")) { null }
        assertTrue(!chromebook.isHighRisk)
    }
}

class DeveloperModeSignalsTest {

    @Test
    fun everyCombinationReportsEachEnabledSettingAsHighRisk() {
        for (dev in listOf(false, true)) for (usb in listOf(false, true)) for (wifi in listOf(false, true)) {
            val ids = PostureReports.developerModeSignals(dev, usb, wifi)
            val expected = listOfNotNull(
                "developer_mode.enabled".takeIf { dev },
                "developer_mode.adb_enabled".takeIf { usb },
                "developer_mode.adb_wifi_enabled".takeIf { wifi },
            )
            assertEquals(expected, ids.map { it.id }, "dev=$dev usb=$usb wifi=$wifi")
            assertTrue(ids.all { it.highRisk })
        }
    }
}

class MemoryMapsScannerTest {

    @Test
    fun reportsOnlyUntrustedRwxLibraries() {
        val maps = sequenceOf(
            "7f00000000-7f00001000 r-xp 00000000 fd:00 123  /system/lib64/libc.so",
            "7f00002000-7f00003000 rwxp 00000000 fd:00 124  /system/lib64/libart.so",
            "7f00004000-7f00005000 rwxp 00000000 fd:00 125  /data/app/~~x/com.example-1/lib/arm64/libapp.so",
            "7f00006000-7f00007000 rwxp 00000000 fd:00 126  /data/local/tmp/re.frida.agent.so",
            "7f00008000-7f00009000 rwxp 00000000 00:00 0    [anon:dalvik-jit-code-cache]",
            "7f0000a000-7f0000b000 rw-p 00000000 fd:00 127  /data/local/tmp/libother.so",
            "too short",
        )
        assertEquals(setOf("re.frida.agent.so"), MemoryMapsScanner.rwxLibraries(maps))
    }

    @Test
    fun cleanMapsReportNothing() {
        assertEquals(emptySet(), MemoryMapsScanner.rwxLibraries(emptySequence()))
    }
}

class RootedDeviceCheckTest {

    private val su = RiskSignal("root.su_executable:/sbin/su", highRisk = true)
    private val boom: () -> List<RiskSignal> = { throw SecurityException("hooked") }

    @Test
    fun failingCheckerIsReportedNotHidden() {
        val report = RootedDeviceCheck.evaluate(listOf("files" to boom, "props" to { listOf(su) }))
        assertEquals(
            listOf("root.checker_error:files" to false, su.id to true),
            report.signals.map { it.id to it.highRisk },
        )
    }

    @Test
    fun everyCheckerFailingThrows() {
        assertFailsWith<RootedDeviceCheck.AllCheckersFailed> {
            RootedDeviceCheck.evaluate(listOf("files" to boom, "props" to boom))
        }
    }

    @Test
    fun duplicateSignalsAreMerged() {
        val report = RootedDeviceCheck.evaluate(listOf("a" to { listOf(su) }, "b" to { listOf(su) }))
        assertEquals(1, report.signals.size)
    }
}
