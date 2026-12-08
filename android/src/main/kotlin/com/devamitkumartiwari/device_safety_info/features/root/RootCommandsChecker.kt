package com.devamitkumartiwari.device_safety_info.features.root

import com.devamitkumartiwari.device_safety_info.core.RiskLevel
import com.devamitkumartiwari.device_safety_info.core.RiskSignal
import com.devamitkumartiwari.device_safety_info.generated.Signatures
import java.io.File

/**
 * Looks up root binaries in every directory of the process's `PATH`: the lookup `which su`
 * performs, but in-process, so no subprocess is spawned.
 *
 * Root-tool binaries (`magisk`, KernelSU's `ksud`, `resetprop`, ...) are high-risk when this app
 * can execute them, low-risk when they merely exist. `su` and the generic name `apd` are never
 * high (medium when executable, otherwise low): engineering, carrier and budget OEM ROMs ship an
 * `su`, and an app can't tell whether it actually grants root. `busybox` is always low-risk: several OEMs ship it on stock firmware.
 */
object RootCommandsChecker {

    /** All inputs are injectable for tests. */
    fun signals(
        path: String? = System.getenv("PATH"),
        isFile: (File) -> Boolean = { it.isFile },
        canExecute: (File) -> Boolean = { it.canExecute() },
        rootBinaries: List<String> = Signatures.rootBinaries,
        weakRootBinaries: List<String> = Signatures.weakRootBinaries,
        lowRiskBinaries: List<String> = Signatures.lowRiskBinaries,
    ): List<RiskSignal> {
        val dirs = (path ?: return emptyList())
            .split(':')
            .filter { it.isNotEmpty() }
            .distinct()
        val found = mutableListOf<RiskSignal>()
        for (dir in dirs) {
            for (bin in rootBinaries) {
                val f = File(dir, bin)
                if (isFile(f)) {
                    val exec = canExecute(f)
                    found += RiskSignal(
                        if (exec) "root.binary_executable:${f.path}" else "root.binary_present:${f.path}",
                        exec,
                    )
                }
            }
            for (bin in weakRootBinaries) {
                val f = File(dir, bin)
                if (isFile(f)) {
                    found += if (canExecute(f)) {
                        RiskSignal("root.binary_executable:${f.path}", RiskLevel.MEDIUM)
                    } else {
                        RiskSignal("root.binary_present:${f.path}", RiskLevel.LOW)
                    }
                }
            }
            for (bin in lowRiskBinaries) {
                val f = File(dir, bin)
                if (isFile(f)) found += RiskSignal("root.busybox:${f.path}", highRisk = false)
            }
        }
        return found
    }
}
