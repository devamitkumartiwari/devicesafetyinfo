package com.devamitkumartiwari.device_safety_info.core

import com.devamitkumartiwari.device_safety_info.generated.CheckReportMsg
import com.devamitkumartiwari.device_safety_info.generated.SignalLevelMsg
import com.devamitkumartiwari.device_safety_info.generated.SignalMsg

/** How strongly a signal points to a risky environment. Mirrors Dart's `RiskLevel`. */
enum class RiskLevel {
    /** Also occurs on normal devices; counts only under the strict policy. */
    LOW,

    /** Meaningful, but some genuine phones show it; counts under standard and strict. */
    MEDIUM,

    /** Only an attack tool or emulator produces it; counts under every policy. */
    HIGH,
}

/**
 * One indicator found by a check.
 *
 * @property id `<check>.<signal>` optionally followed by `:<detail>`, e.g.
 *   `root.manager_file:/data/adb/ksu`. The part before `:` is what apps override by.
 * @property level how strong the evidence is.
 */
data class RiskSignal(val id: String, val level: RiskLevel) {
    /** [RiskLevel.HIGH] when [highRisk], otherwise [RiskLevel.LOW]. */
    constructor(id: String, highRisk: Boolean) : this(id, if (highRisk) RiskLevel.HIGH else RiskLevel.LOW)

    /** Evidence that essentially never appears on a normal device. */
    val highRisk: Boolean get() = level == RiskLevel.HIGH

    fun toMsg(): SignalMsg = SignalMsg(
        id,
        when (level) {
            RiskLevel.HIGH -> SignalLevelMsg.HIGH
            RiskLevel.MEDIUM -> SignalLevelMsg.MEDIUM
            RiskLevel.LOW -> SignalLevelMsg.LOW
        },
    )
}

/** Everything one check found. Policy is applied in Dart, not here. */
data class RiskReport(val signals: List<RiskSignal>, val supported: Boolean = true) {
    val isHighRisk: Boolean get() = signals.any { it.highRisk }

    fun toMsg(): CheckReportMsg = CheckReportMsg(signals.map { it.toMsg() }, supported)

    companion object {
        val EMPTY = RiskReport(emptyList())
        val UNSUPPORTED = RiskReport(emptyList(), supported = false)

        /** A report with a single signal when [condition] holds, otherwise empty. */
        fun of(condition: Boolean, id: String, highRisk: Boolean): RiskReport =
            if (condition) RiskReport(listOf(RiskSignal(id, highRisk))) else EMPTY
    }
}
