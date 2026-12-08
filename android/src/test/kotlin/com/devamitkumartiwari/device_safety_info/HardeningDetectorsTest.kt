package com.devamitkumartiwari.device_safety_info

import com.devamitkumartiwari.device_safety_info.features.app_integrity.SigningInfoReader
import com.devamitkumartiwari.device_safety_info.features.emulator.RealDeviceCheck
import com.devamitkumartiwari.device_safety_info.features.hooking.HookDetector
import com.devamitkumartiwari.device_safety_info.features.hooking.MemoryMapsScanner
import com.devamitkumartiwari.device_safety_info.features.root.MountChecker
import com.devamitkumartiwari.device_safety_info.features.root.RootCommandsChecker
import com.devamitkumartiwari.device_safety_info.features.root.RootFilesChecker
import com.devamitkumartiwari.device_safety_info.features.root.RootPackagesChecker
import com.devamitkumartiwari.device_safety_info.features.root.SystemPropsChecker
import com.devamitkumartiwari.device_safety_info.generated.Signatures
import java.io.File
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

class SignaturesTest {

    @Test
    fun encodedListsDecodeToTheSourceStrings() {
        assertEquals("/system/xbin/su", Signatures.suPaths.first())
        assertTrue("/data/adb/ksu" in Signatures.rootManagerPaths)
        assertTrue("com.topjohnwu.magisk" in Signatures.rootManagerPackages)
        assertTrue(Signatures.rootBinaries.containsAll(listOf("magisk", "ksud", "resetprop")))
        assertEquals(listOf("su", "apd"), Signatures.weakRootBinaries)
        assertTrue(Signatures.suPaths.none { it.isEmpty() })
    }
}

class ModernRootTest {

    @Test
    fun kernelSuApatchAndMagiskPathsAreHighRisk() {
        for (path in listOf("/data/adb/ksu", "/data/adb/ap", "/debug_ramdisk/magisk")) {
            val s = RootFilesChecker.signals(exists = { it == path }, canExecute = { false })
            assertEquals(listOf("root.manager_file:$path" to true), s.map { it.id to it.highRisk })
        }
    }

    @Test
    fun rootBinariesInPathAreFoundInProcess() {
        val present = setOf("/sbin/ksud", "/system/bin/busybox", "/system/xbin/su", "/system/bin/su")
        val s = RootCommandsChecker.signals(
            path = "/sbin:/system/bin::/system/xbin:/sbin",
            isFile = { it.path.replace(File.separatorChar, '/') in present },
            canExecute = { it.path.replace(File.separatorChar, '/') != "/system/xbin/su" },
        )
        assertEquals(
            setOf(
                "root.binary_executable:/sbin/ksud" to true,
                "root.busybox:/system/bin/busybox" to false,
                // su ships on some stock ROMs: low risk, executable or not.
                "root.binary_executable:/system/bin/su" to false,
                "root.binary_present:/system/xbin/su" to false,
            ),
            s.map { it.id.replace(File.separatorChar, '/') to it.highRisk }.toSet(),
        )
        assertTrue(RootCommandsChecker.signals(path = null).isEmpty())
    }

    @Test
    fun insecureBuildPropertiesAreHighOnlyWhenRootOnly() {
        val props = mapOf(
            "ro.secure" to "0",
            "service.adb.root" to "1",
            "ro.boot.selinux" to "permissive",
            "persist.sys.root_access" to "3",
            "ro.debuggable" to "1",
            "ro.build.type" to "user",
        )
        val s = SystemPropsChecker.signals { props[it] }.associate { it.id to it.highRisk }
        assertEquals(
            mapOf(
                // Only root tools produce these.
                "root.ro_secure_off:0" to true,
                "root.adb_root:1" to true,
                // Some budget retail ROMs ship these: reported, but low risk.
                "root.selinux_permissive:permissive" to false,
                "root.lineage_root_access:3" to false,
                "root.debuggable_user_build" to false,
            ),
            s,
        )
    }

    @Test
    fun stockOemRomPropertiesAreNeverHighRisk() {
        // Property sets seen on stock retail ROMs, including budget MediaTek/Unisoc builds.
        val roms = listOf(
            mapOf("ro.build.type" to "user", "ro.debuggable" to "1", "ro.secure" to "1"),
            mapOf("ro.build.type" to "user", "ro.boot.selinux" to "permissive", "ro.secure" to "1"),
            mapOf("ro.build.type" to "user", "ro.build.tags" to "test-keys", "ro.secure" to "1"),
            mapOf("ro.build.type" to "user", "ro.boot.verifiedbootstate" to "orange"),
            mapOf("ro.build.type" to "user", "ro.secure" to "1", "ro.boot.selinux" to "enforcing"),
            // Budget MediaTek/Unisoc ROMs that ship several of these at once
            mapOf(
                "ro.build.type" to "user", "ro.secure" to "1", "ro.debuggable" to "1",
                "ro.build.tags" to "test-keys", "ro.boot.selinux" to "permissive",
                "ro.allow.mock.location" to "1", "ro.boot.verifiedbootstate" to "orange",
            ),
            // Custom-ROM-like OEM builds that keep the LineageOS property
            mapOf("ro.build.type" to "user", "ro.secure" to "1", "persist.sys.root_access" to "1"),
        )
        for (props in roms) {
            val s = SystemPropsChecker.signals { props[it] }
            assertTrue(s.none { it.highRisk }, "high-risk on a stock ROM $props: $s")
        }
    }

    @Test
    fun developerBuildPropertiesAreLowRisk() {
        val props = mapOf(
            "ro.build.type" to "userdebug",
            "ro.debuggable" to "1",
            "ro.boot.vbmeta.device_state" to "unlocked",
            "ro.allow.mock.location" to "1",
        )
        val s = SystemPropsChecker.signals { props[it] }
        // ro.debuggable on a userdebug build is expected, not an inconsistency.
        assertTrue(s.none { it.highRisk }, "$s")
        assertEquals(
            setOf("root.debug_build", "root.bootloader_unlocked", "root.mock_location_allowed"),
            s.map { it.id.substringBefore(':') }.toSet(),
        )
    }

    @Test
    fun mountsShowSystemlessRoot() {
        val lines = sequenceOf(
            "/dev/block/dm-0 / ext4 ro,seclabel,relatime 0 0",
            "tmpfs /apex tmpfs rw,seclabel,nosuid 0 0",
            "magisk /system/bin tmpfs rw,seclabel 0 0",
            "KSU /vendor/bin overlay ro,seclabel 0 0",
            "overlay /product overlay ro,lowerdir=/data/adb/modules/x/product:/product 0 0",
            "/dev/block/dm-4 /system ext4 rw,seclabel 0 0",
            "/dev/block/dm-1 /system_ext ext4 rw,seclabel 0 0",
            "tmpfs /system/xbin tmpfs rw,seclabel 0 0",
            "/dev/block/sda1 /data f2fs rw,lazytime 0 0",
        )
        assertEquals(
            listOf(
                "root.mount_marker:/system/bin" to true,
                "root.mount_marker:/vendor/bin" to true,
                "root.mount_marker:/product" to true,
                // Stock OEM ROMs do these too: reported, but low risk.
                "root.system_rw:/system" to false,
                "root.system_rw_partition:/system_ext" to false,
                "root.system_overlay:/system/xbin" to false,
            ),
            MountChecker.signals(lines).map { it.id to it.highRisk },
        )
    }

    @Test
    fun stockMountsAreClean() {
        val lines = sequenceOf(
            "/dev/block/dm-0 / erofs ro,seclabel 0 0",
            "/dev/block/dm-3 /vendor erofs ro,seclabel 0 0",
            "tmpfs /dev tmpfs rw,seclabel,nosuid 0 0",
            "/dev/block/sda1 /data f2fs rw,lazytime 0 0",
            "short",
        )
        assertTrue(MountChecker.signals(lines).isEmpty())
    }

    @Test
    fun stockOemRomMountsAreNeverHighRisk() {
        // Mount layouts of stock ROMs: OEM partitions layered onto system folders, read-write
        // vendor/product partitions. None of these may block a genuine phone.
        val oemLines = sequenceOf(
            // Xiaomi / Redmi / POCO (MIUI, HyperOS)
            "overlay /product/app overlay ro,seclabel,lowerdir=/mnt/vendor/mi_ext/product/app/:/product/app 0 0",
            "overlay /product/priv-app overlay ro,seclabel,lowerdir=/mnt/vendor/mi_ext/product/priv-app/:/product/priv-app 0 0",
            "/dev/block/dm-6 /cust ext4 ro,seclabel 0 0",
            // Oppo / realme / OnePlus (ColorOS, realme UI, OxygenOS)
            "/dev/block/dm-7 /my_product erofs ro,seclabel 0 0",
            "overlay /system/etc/permissions overlay ro,seclabel,lowerdir=/my_product/etc/permissions:/system/etc/permissions 0 0",
            "tmpfs /product/overlay tmpfs ro,seclabel 0 0",
            // vivo / iQOO, Huawei / Honor, Motorola: OEM partitions inside system folders
            "overlay /system/app overlay ro,seclabel,lowerdir=/vgc/app:/system/app 0 0",
            "/dev/block/dm-8 /system/cust ext4 ro,seclabel 0 0",
            "tmpfs /vendor/oem tmpfs rw,seclabel 0 0",
            // Samsung and MediaTek budget ROMs: read-write vendor/product partitions
            "/dev/block/dm-2 /vendor ext4 rw,seclabel,relatime 0 0",
            "/dev/block/dm-5 /product ext4 rw,seclabel 0 0",
            "/dev/block/dm-9 /odm erofs ro,seclabel 0 0",
            // Sony, Asus, Nothing, Nokia/HMD: OEM and carrier partitions
            "/dev/block/dm-10 /oem ext4 ro,seclabel 0 0",
            "overlay /system/vendor/overlay overlay ro,seclabel,lowerdir=/oem/overlay:/system/vendor/overlay 0 0",
            "/dev/block/dm-11 /system/product/carrier ext4 ro,seclabel 0 0",
            // Lenovo, Motorola, ZTE/nubia, TCL: preload and region partitions
            "tmpfs /system/preload tmpfs ro,seclabel 0 0",
            "overlay /product/etc overlay ro,lowerdir=/mnt/region/product/etc:/product/etc 0 0",
            // Budget MediaTek/Unisoc (Lava, Micromax, Blackview, Doogee, Umidigi, Cubot)
            "/dev/block/platform/bootdevice/by-name/vendor /vendor ext4 rw,seclabel,relatime 0 0",
            "tmpfs /vendor/firmware tmpfs rw,seclabel 0 0",
            "/dev/block/dm-12 /system_ext ext4 rw,seclabel 0 0",
            // Samsung: carrier partitions
            "/dev/block/dm-13 /prism ext4 ro,seclabel 0 0",
            "/dev/block/dm-14 /optics ext4 ro,seclabel 0 0",
            // Older or unusual stock ROMs with a read-write root or system partition
            "/dev/root / ext4 rw,seclabel,relatime 0 0",
            "/dev/block/dm-0 /system ext4 rw,seclabel 0 0",
            "overlay /system/carrier overlay ro,lowerdir=/prism/carrier:/system/carrier 0 0",
        )
        val signals = MountChecker.signals(oemLines)
        assertTrue(signals.none { it.highRisk }, "high-risk on a stock ROM: $signals")
    }

    @Test
    fun rootManagerAppsAreHighAndCloakingAppsLow() {
        val installed = setOf("com.topjohnwu.magisk", "com.tsng.hidemyapplist", "com.example.app")
        val s = RootPackagesChecker.signals(isInstalled = { it in installed })
        assertEquals(
            listOf(
                "root.manager_app:com.topjohnwu.magisk" to true,
                "root.cloak_app:com.tsng.hidemyapplist" to false,
            ),
            s.map { it.id to it.highRisk },
        )
    }

    @Test
    fun oneClickRootAppsAloneAreLowRisk() {
        // Often installed on budget phones where rooting failed or never ran.
        val installed = setOf("com.kingroot.kinguser", "de.robv.android.xposed.installer")
        val s = RootPackagesChecker.signals(isInstalled = { it in installed })
        assertEquals(
            listOf(
                "root.root_tool_app:com.kingroot.kinguser" to false,
                "root.root_tool_app:de.robv.android.xposed.installer" to false,
            ),
            s.map { it.id to it.highRisk },
        )
    }
}

class HookingTest {

    private val noMaps = MemoryMapsScanner.Findings(emptySet(), emptySet())

    @Test
    fun cleanProcessReportsNothing() {
        val r = HookDetector.hookReport(
            exists = { false },
            classLoadable = { false },
            stackTrace = { listOf("com.example.Main.run", "android.os.Looper.loop") },
            maps = { noMaps },
        )
        assertTrue(r.signals.isEmpty())
    }

    @Test
    fun xposedFramesMappedFrameworksAndServersAreHighRisk() {
        val r = HookDetector.hookReport(
            exists = { it == "/system/bin/frida-server" },
            classLoadable = { false },
            stackTrace = {
                listOf("de.robv.android.xposed.XposedBridge.handleHookedMethod", "com.example.Main.run")
            },
            maps = { MemoryMapsScanner.Findings(setOf("libevil.so"), setOf("liblspd")) },
        )
        assertEquals(
            listOf(
                "hooking.frida_server:/system/bin/frida-server" to true,
                "hooking.stack_frame:de.robv.android.xposed" to true,
                "hooking.framework_mapped:liblspd" to true,
                "hooking.rwx_library:libevil.so" to false,
            ),
            r.signals.map { it.id to it.highRisk },
        )
    }

    @Test
    fun shadowHookInSystemIsLowRiskButXposedIsHigh() {
        val shadow = HookDetector.hookReport(
            exists = { it == "/system/lib64/libshadowhook.so" },
            classLoadable = { false },
            stackTrace = { emptyList() },
            maps = { noMaps },
        )
        assertEquals(
            listOf("hooking.inline_hook_library:libshadowhook.so" to false),
            shadow.signals.map { it.id to it.highRisk },
        )

        val xposed = HookDetector.hookReport(
            exists = { it == "/system/lib/libxposed.so" },
            classLoadable = { false },
            stackTrace = { emptyList() },
            maps = { noMaps },
        )
        assertEquals(
            listOf("hooking.system_library:libxposed.so" to true),
            xposed.signals.map { it.id to it.highRisk },
        )
    }

    @Test
    fun mapsScanFindsZygiskEraFrameworks() {
        val lines = sequenceOf(
            "7f00-7f01 r-xp 0 fd:01 9 /apex/com.android.runtime/lib64/bionic/libc.so",
            "7f02-7f03 r-xp 0 fd:01 9 /data/adb/modules/zygisk_lsposed/lib/arm64-v8a/liblspd.so",
            "7f04-7f05 r-xp 0 fd:01 9 /data/adb/modules/zygisk_shamiko/zygisk/arm64-v8a.so",
        )
        val found = MemoryMapsScanner.scan(lines)
        // One marker per mapping: the first one in the list that matches.
        assertEquals(setOf("liblspd", "zygisk"), found.hookMarkers)
        assertTrue(found.rwxLibraries.isEmpty())
    }
}

class EmulatorHintsTest {

    private val realPhone = mapOf(
        "fingerprint" to "samsung/r9qxeea/r9q:14/UP1A/S711BXXU:user/release-keys",
        "model" to "SM-S711B",
        "manufacturer" to "samsung",
        "brand" to "samsung",
        "device" to "r9q",
        "product" to "r9qxeea",
    )

    @Test
    fun vendorEmulatorFilesAndPropsAreHighRisk() {
        val r = RealDeviceCheck.evaluate(
            hardware = "qcom",
            buildFields = realPhone,
            exists = { it == "/data/.bluestacks.prop" },
        ) { if (it == "init.svc.qemu-props") "running" else null }
        assertEquals(
            setOf("emulator.qemu_prop:init.svc.qemu-props", "emulator.file:/data/.bluestacks.prop"),
            r.signals.filter { it.highRisk }.map { it.id }.toSet(),
        )
    }

    @Test
    fun deviceShapeHintsAreLowRiskOnly() {
        val r = RealDeviceCheck.evaluate(
            hardware = "qcom",
            buildFields = realPhone,
            supportedAbis = listOf("x86_64", "x86"),
            hasMotionSensors = false,
            networkOperatorName = "Android",
        ) { null }
        assertFalse(r.isHighRisk)
        assertEquals(
            setOf("emulator.x86_only", "emulator.no_motion_sensors", "emulator.network_operator"),
            r.signals.map { it.id }.toSet(),
        )
    }

    @Test
    fun armPhoneWithSensorsIsClean() {
        val r = RealDeviceCheck.evaluate(
            hardware = "qcom",
            buildFields = realPhone,
            supportedAbis = listOf("arm64-v8a", "armeabi-v7a"),
            hasMotionSensors = true,
            networkOperatorName = "Vodafone",
        ) { null }
        assertTrue(r.signals.isEmpty(), "${r.signals}")
    }
}

class SigningInfoTest {

    @Test
    fun digestIsLowercaseHexSha256() {
        assertEquals(
            "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
            SigningInfoReader.sha256Hex(ByteArray(0)),
        )
    }
}
