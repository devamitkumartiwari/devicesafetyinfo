package com.devamitkumartiwari.device_safety_info

import com.devamitkumartiwari.device_safety_info.core.RiskLevel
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
    fun suIsMediumWhenExecutableAndLowOtherwise() {
        // Engineering, carrier and budget OEM ROMs ship su; the app can't tell if it grants root.
        val present = setOf("/system/xbin/su", "/sbin/su")
        val s = RootFilesChecker.signals(
            exists = { it in present },
            canExecute = { it == "/system/xbin/su" },
        )
        assertEquals(
            listOf(
                RiskSignal("root.su_executable:/system/xbin/su", RiskLevel.MEDIUM),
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
    fun genericFingerprintAloneIsMedium() {
        // Some budget AOSP phones and GSI ROMs report a generic fingerprint.
        val r = RealDeviceCheck.evaluate(
            "mt6765",
            pixel + ("fingerprint" to "generic/gsi_arm64/generic_arm64:14/UP1A/1:user/release-keys"),
        ) { null }
        assertEquals(listOf(RiskSignal("emulator.generic_fingerprint", RiskLevel.MEDIUM)), r.signals)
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

class StockRomEmulatorTest {

    private fun phone(fingerprint: String, model: String, manufacturer: String, brand: String, device: String, product: String) =
        mapOf(
            "fingerprint" to fingerprint, "model" to model, "manufacturer" to manufacturer,
            "brand" to brand, "device" to device, "product" to product,
        )

    // Stock phones of every major brand, as their build fields read. None may be high risk.
    private val stockPhones = listOf(
        "mt6781" to phone("Redmi/fleur_global/fleur:13/TP1A.220624.014/V816.0.9.0.TKEMIXM:user/release-keys", "2201117SY", "Xiaomi", "Redmi", "fleur", "fleur_global"),
        "mt6768" to phone("OPPO/CPH2579/OP5961L1:15/AP3A.240617.008/U.1a2b3c4:user/release-keys", "CPH2579", "OPPO", "OPPO", "OP5961L1", "CPH2579"),
        "qcom" to phone("OnePlus/CPH2581EEA/OP5929L1:14/UKQ1.230924.001/T.R4T2.1:user/release-keys", "CPH2581", "OnePlus", "OnePlus", "OP5929L1", "CPH2581EEA"),
        "mt6835" to phone("realme/RMX3890/RE5C6CL1:14/UP1A.231005.007/T.17a9:user/release-keys", "RMX3890", "realme", "realme", "RE5C6CL1", "RMX3890"),
        "mt6789" to phone("vivo/V2250/V2250:14/UP1A.231005.007/compiler240315:user/release-keys", "V2250", "vivo", "vivo", "V2250", "V2250"),
        "s5e8835" to phone("samsung/a55xnsxx/a55x:14/UP1A.231005.007/A556EXXU1AXC4:user/release-keys", "SM-A556E", "samsung", "samsung", "a55x", "a55xnsxx"),
        "mt6789" to phone("TECNO/CK7n-OP/TECNO-CK7n:13/TP1A.220624.014/231108V1:user/release-keys", "TECNO CK7n", "TECNO", "TECNO", "TECNO-CK7n", "CK7n-OP"),
        "mt6789" to phone("Infinix/X6833B-OP/Infinix-X6833B:13/TP1A.220624.014/240110V530:user/release-keys", "Infinix X6833B", "INFINIX", "Infinix", "Infinix-X6833B", "X6833B-OP"),
        "ums9230" to phone("itel/A665L/itel-A665L:13/TP1A.220624.014/MEMU-240101:user/release-keys", "itel A665L", "itel", "Itel", "itel-A665L", "A665L"),
        "kirin710" to phone("HUAWEI/MAR-LX1A/HWMAR:10/HUAWEIMAR-L21A/10.0.0.276C185:user/release-keys", "MAR-LX1A", "HUAWEI", "HUAWEI", "HWMAR", "MAR-LX1A"),
        "qcom" to phone("HONOR/ALI-NX1/HNALI:14/HONORALI-N31/8.0.0.150C431:user/release-keys", "ALI-NX1", "HONOR", "HONOR", "HNALI", "ALI-NX1"),
        "qcom" to phone("motorola/penang_g/penang:14/U1TPS34.29-37-7-6/0c8a4:user/release-keys", "moto g54 5G", "motorola", "motorola", "penang", "penang_g"),
        "lenox" to phone("google/husky/husky:15/AP4A.250105.002/12701944:user/release-keys", "Pixel 8 Pro", "Google", "google", "husky", "husky"),
        // More brands, including budget and rugged MediaTek/Unisoc phones.
        "qcom" to phone("POCO/marble_global/marble:14/UKQ1.230804.001/OS1.0.4.0.UMRMIXM:user/release-keys", "23049PCD8G", "Xiaomi", "POCO", "marble", "marble_global"),
        "qcom" to phone("Nothing/Pong/Pong:14/UP1A.231005.007/2402291830:user/release-keys", "A065", "Nothing", "Nothing", "Pong", "Pong"),
        "qcom" to phone("Sony/XQ-DQ72/XQ-DQ72:14/67.1.A.2.208/067001A002020802181539:user/release-keys", "XQ-DQ72", "Sony", "Sony", "XQ-DQ72", "XQ-DQ72"),
        "qcom" to phone("asus/WW_AI2302/ASUS_AI2302:14/UKQ1.230917.001/34.1010.0820.75:user/release-keys", "ASUS_AI2302", "asus", "asus", "ASUS_AI2302", "WW_AI2302"),
        "mt6789" to phone("Lenovo/TB350FU/TB350FU:13/TP1A.220624.014/S000231_230904_ROW:user/release-keys", "Lenovo TB350FU", "LENOVO", "Lenovo", "TB350FU", "TB350FU"),
        "ums9230" to phone("ZTE/P963F60/P963F60:13/TP1A.220624.014/20230815.154420:user/release-keys", "ZTE Blade A54", "ZTE", "ZTE", "P963F60", "P963F60"),
        "qcom" to phone("nubia/NX729J-EEAOP/NX729J:14/UKQ1.230917.001/nubia.20240226.104310:user/release-keys", "NX729J", "nubia", "nubia", "NX729J", "NX729J-EEAOP"),
        "qcom" to phone("Nokia/Nova_00WW/NOVA_sprout:14/UP1A.231005.007/00WW_3_400:user/release-keys", "Nokia G42 5G", "HMD Global", "Nokia", "NOVA_sprout", "Nova_00WW"),
        "mt6768" to phone("TCL/T612B_EEA/Tokyo_Lite:13/TP1A.220624.014/v4ALM-0:user/release-keys", "T612B", "TCL", "TCL", "Tokyo_Lite", "T612B_EEA"),
        "mt6768" to phone("alps/vnd_k69v1_64/k69v1_64:13/TP1A.220624.014/1695112042:user/release-keys", "LAVA Blaze 2", "LAVA", "LAVA", "LAVA_Blaze_2", "LAVA_Blaze_2"),
        "mt6765" to phone("Micromax/IN_2b/IN_2b:11/RP1A.200720.011/1638257290:user/test-keys", "IN_2b", "Micromax", "Micromax", "IN_2b", "IN_2b"),
        "mt6789" to phone("Blackview/BV8900_EEA/BV8900:13/TP1A.220624.014/1690270523:user/release-keys", "BV8900", "Blackview", "Blackview", "BV8900", "BV8900_EEA"),
        "mt6789" to phone("DOOGEE/V30T_EEA/V30T:13/TP1A.220624.014/1700000000:user/release-keys", "V30T", "DOOGEE", "DOOGEE", "V30T", "V30T_EEA"),
        "mt6769" to phone("UMIDIGI/A13_Pro_Max_EEA/A13_Pro_Max:12/SP1A.210812.016/1659497155:user/release-keys", "A13 Pro Max", "UMIDIGI", "UMIDIGI", "A13_Pro_Max", "A13_Pro_Max_EEA"),
        "mt6765" to phone("Unknown/full_k65v1_64_bsp/k65v1_64_bsp:10/QP1A.190711.020/1600000000:user/release-keys", "Cubot Note 7", "CUBOT", "CUBOT", "CUBOT_NOTE_7", "Note_7"),
        "qcom" to phone("Fairphone/FP5/FP5:14/UKQ1.230924.001/FP5.UTT2.B.051:user/release-keys", "FP5", "Fairphone", "Fairphone", "FP5", "FP5"),
        "mt6789" to phone("REDMAGIC/NX709J/NX709J:13/TKQ1.221220.001/nubia.20230601:user/release-keys", "NX709J", "nubia", "REDMAGIC", "NX709J", "NX709J"),
        "qcom" to phone("meizu/meizu_20_Global/meizu20:13/TKQ1.221114.001/1681294000:user/release-keys", "meizu 20", "Meizu", "meizu", "meizu20", "meizu_20_Global"),
        "exynos9611" to phone("samsung/m31nsxx/m31:12/SP1A.210812.016/M315FXXU4CWB1:user/release-keys", "SM-M315F", "samsung", "samsung", "m31", "m31nsxx"),
    )

    @Test
    fun stockPhonesOfEveryBrandAreNotEmulators() {
        for ((hardware, fields) in stockPhones) {
            // Some ROMs set qemu.hw.mainkeys for the navigation bar.
            val r = RealDeviceCheck.evaluate(
                hardware,
                fields,
                supportedAbis = listOf("arm64-v8a", "armeabi-v7a"),
                hasMotionSensors = true,
                networkOperatorName = "Jio 4G",
            ) { if (it == "qemu.hw.mainkeys") "0" else null }
            assertTrue(!r.isHighRisk, "${fields["model"]}: ${r.signals}")
        }
    }

    @Test
    fun weakEmulatorMarkersAreLowRisk() {
        val r = RealDeviceCheck.evaluate(
            "qcom",
            stockPhones.first().second,
            exists = { it == "/system/lib/libc_malloc_debug_qemu.so" },
        ) { if (it == "qemu.hw.mainkeys") "1" else null }
        assertEquals(
            listOf(
                "emulator.qemu_prop_weak:qemu.hw.mainkeys" to false,
                "emulator.file_weak:/system/lib/libc_malloc_debug_qemu.so" to false,
            ),
            r.signals.map { it.id to it.highRisk },
        )
    }

    @Test
    fun realEmulatorsAreStillHighRisk() {
        val avd = RealDeviceCheck.evaluate(
            "ranchu",
            phone("google/sdk_gphone64_arm64/emu64a:14/UE1A.230829.036/1:userdebug/dev-keys", "sdk_gphone64_arm64", "Google", "google", "emu64a", "sdk_gphone64_arm64"),
        ) { if (it == "ro.boot.qemu") "1" else null }
        assertTrue(avd.isHighRisk)
        val genymotion = RealDeviceCheck.evaluate(
            "vbox86",
            phone("generic/vbox86p/vbox86p:11/RQ1A/1:userdebug/test-keys", "Google Pixel 3", "Genymobile", "generic", "vbox86p", "vbox86p"),
        ) { null }
        assertTrue(genymotion.isHighRisk)
        val nox = RealDeviceCheck.evaluate("nox", stockPhones.first().second) { null }
        assertTrue(nox.isHighRisk, "Nox hardware still matches as a prefix")
    }
}

class DeveloperModeSignalsTest {

    @Test
    fun everyCombinationReportsEachEnabledSettingAsHighRisk() {
        for (dev in listOf(false, true)) for (usb in listOf(false, true)) for (wifi in listOf(false, true))
        for (cable in listOf(false, true)) {
            val ids = PostureReports.developerModeSignals(dev, usb, wifi, cable)
            val expected = listOfNotNull(
                "developer_mode.enabled".takeIf { dev },
                "developer_mode.adb_enabled".takeIf { usb },
                "developer_mode.adb_wifi_enabled".takeIf { wifi },
                "developer_mode.usb_connected".takeIf { cable },
            )
            assertEquals(expected, ids.map { it.id }, "dev=$dev usb=$usb wifi=$wifi cable=$cable")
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
