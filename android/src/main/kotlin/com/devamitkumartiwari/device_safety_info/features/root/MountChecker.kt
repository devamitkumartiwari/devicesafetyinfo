package com.devamitkumartiwari.device_safety_info.features.root

import com.devamitkumartiwari.device_safety_info.core.RiskLevel
import com.devamitkumartiwari.device_safety_info.core.RiskSignal
import com.devamitkumartiwari.device_safety_info.generated.Signatures
import java.io.File

/**
 * Looks for systemless-root mounts in this process's mount namespace (`/proc/self/mounts`).
 *
 * High risk, only what root tools do: a mount whose source is Magisk, KernelSU or APatch, or
 * whose options point into `/data/adb` (module overlays) or `/debug_ramdisk`
 * (`root.mount_marker`).
 *
 * Medium: `/` or `/system` mounted read-write (`root.system_rw`). Root tools remount it this
 * way, but some older or unusual stock ROMs ship it.
 *
 * Low risk, because stock OEM ROMs do it too:
 *  - another system partition (`/vendor`, `/product`, `/system_ext`, `/odm`) mounted
 *    read-write (`root.system_rw_partition`);
 *  - a tmpfs or overlay mounted inside a system partition (`root.system_overlay`). Xiaomi
 *    (`mi_ext`), Oppo/realme/OnePlus (`my_*`), Samsung, vivo, Huawei and others layer their own
 *    partitions onto system folders this way.
 *
 * Magisk's DenyList and Shamiko unmount these from processes they hide root from, so an empty
 * result is not proof. The C side runs the high-risk part of this check with direct syscalls.
 */
object MountChecker {

    private val whitespace = Regex("""\s+""")
    private val diskFs = setOf("ext4", "erofs", "f2fs", "squashfs", "overlay")
    private val overlayFs = setOf("tmpfs", "overlay")

    /** Signals for [lines] in `/proc/mounts` format: `source mountpoint fstype options ...`. */
    fun signals(
        lines: Sequence<String>,
        sources: List<String> = Signatures.mountSources,
        optionMarkers: List<String> = Signatures.mountOptionMarkers,
        rootPoints: List<String> = Signatures.rootMountPoints,
        protectedPoints: List<String> = Signatures.protectedMountPoints,
        protectedPrefixes: List<String> = Signatures.protectedMountPrefixes,
    ): List<RiskSignal> {
        val found = linkedSetOf<RiskSignal>()
        for (line in lines) {
            val parts = line.trim().split(whitespace)
            if (parts.size < 4) continue
            val (source, point, fs, options) = parts
            if (sources.any { source.equals(it, ignoreCase = true) } ||
                optionMarkers.any { options.contains(it) }
            ) {
                found += RiskSignal("root.mount_marker:$point", highRisk = true)
                continue
            }
            val rw = options.split(',').first() == "rw"
            if (rw && fs in diskFs && point in rootPoints) {
                found += RiskSignal("root.system_rw:$point", RiskLevel.MEDIUM)
                continue
            }
            if (rw && fs in diskFs && point in protectedPoints) {
                found += RiskSignal("root.system_rw_partition:$point", highRisk = false)
                continue
            }
            if (fs in overlayFs && protectedPrefixes.any { point.startsWith(it) }) {
                found += RiskSignal("root.system_overlay:$point", highRisk = false)
            }
        }
        return found.toList()
    }

    /** Reads this process's mounts; empty if they can't be read. */
    fun signals(): List<RiskSignal> = try {
        File("/proc/self/mounts").useLines { signals(it) }
    } catch (_: Exception) {
        emptyList()
    }
}
