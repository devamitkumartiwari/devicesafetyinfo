package com.devamitkumartiwari.device_safety_info.features.root

import android.content.Context
import com.devamitkumartiwari.device_safety_info.core.RiskSignal
import com.devamitkumartiwari.device_safety_info.core.RiskReport

/**
 * Root detection on the JVM side.
 *
 * Every checker reports what it found as [RiskSignal]s tagged high- or low-risk:
 *  - Root-related files (`su`, Magisk, KernelSU, APatch, SuperSU) — [RootFilesChecker].
 *  - Root-related binaries in `PATH` — [RootCommandsChecker].
 *  - System properties that indicate an insecure or modified build — [SystemPropsChecker].
 *  - Systemless-root mounts and read-write system partitions — [MountChecker].
 *  - Installed root-manager and root-cloaking apps — [RootPackagesChecker] (needs a context).
 *
 * The Dart policy decides what counts as "rooted": under the default (light) policy only
 * high-risk signals do; standard adds medium ones (an executable `su`, a read-write `/system`);
 * only strict counts low ones (a stock `busybox`, an unlocked bootloader).
 */
object RootedDeviceCheck {

    /** Thrown when every checker failed, so Dart reports an error instead of a clean result. */
    class AllCheckersFailed(cause: Throwable) : RuntimeException("Every root checker failed", cause)

    private fun checkers(context: Context?): List<Pair<String, () -> List<RiskSignal>>> = listOfNotNull(
        "files" to { RootFilesChecker.signals() },
        "commands" to { RootCommandsChecker.signals() },
        "props" to { SystemPropsChecker.signals() },
        "mounts" to { MountChecker.signals() },
        context?.let { ctx -> "packages" to { RootPackagesChecker.signals(ctx) } },
    )

    /** Runs every checker on this device. [context] enables the installed-app check. */
    fun evaluate(context: Context?): RiskReport = evaluate(checkers(context))

    /**
     * Runs [checkers] and returns every indicator found.
     *
     * A checker that throws doesn't silently count as clean: it adds a low-risk
     * `root.checker_error:<name>` signal (a hook that makes `File.exists` throw is a known
     * bypass). If every checker throws, [AllCheckersFailed] is thrown so the configured fail
     * mode applies.
     */
    fun evaluate(checkers: List<Pair<String, () -> List<RiskSignal>>>): RiskReport {
        val signals = mutableListOf<RiskSignal>()
        var failures = 0
        var firstFailure: Throwable? = null
        for ((name, checker) in checkers) {
            try {
                signals += checker()
            } catch (e: Exception) {
                failures++
                if (firstFailure == null) firstFailure = e
                signals += RiskSignal("root.checker_error:$name", highRisk = false)
            }
        }
        if (checkers.isNotEmpty() && failures == checkers.size) {
            throw AllCheckersFailed(firstFailure!!)
        }
        return RiskReport(signals.distinctBy { it.id })
    }
}
