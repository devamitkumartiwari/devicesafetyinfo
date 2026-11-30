import IOSSecuritySuite

/// Swift-side hooking and debugger signals. The native checks (dyld image scan, P_TRACED) run
/// in C through FFI and are merged in Dart.
enum HookingSignals {
    static func hookReport() -> RiskReport {
        // IOSSecuritySuite's file and localhost-port checks see the Mac's own files and
        // servers. The C checks (injected dylibs, DYLD_INSERT_LIBRARIES) still run and merge.
        if PluginSupport.isiOSAppOnMac {
            return RiskReport(
                signals: [RiskSignal(id: "hooking.ios_app_on_mac", highRisk: false)],
                supported: false)
        }
        let result = IOSSecuritySuite.amIReverseEngineeredWithFailedChecks()
        return hookReport(
            reverseEngineered: result.reverseEngineered,
            failedChecks: result.failedChecks.map { String(describing: $0.check) })
    }

    /// The mapping, independent of the device.
    static func hookReport(reverseEngineered: Bool, failedChecks: [String]) -> RiskReport {
        guard reverseEngineered else { return .empty }
        let signals = failedChecks.map { RiskSignal(id: "hooking.\($0)", highRisk: true) }
        return RiskReport(
            signals: signals.isEmpty
                ? [RiskSignal(id: "hooking.reverse_engineering", highRisk: true)] : signals)
    }

    static func debuggerReport() -> RiskReport {
        var signals: [RiskSignal] = []
        if IOSSecuritySuite.amIDebugged() {
            signals.append(RiskSignal(id: "debugger.attached", highRisk: true))
        }
        #if DEBUG
            signals.append(RiskSignal(id: "debugger.debuggable_build", highRisk: false))
        #endif
        return RiskReport(signals: signals)
    }
}

final class HookingHostApiImpl: HookingHostApi {
    func hookCheck() async throws -> CheckReportMsg {
        try await PluginSupport.background { HookingSignals.hookReport().msg }
    }

    func debuggerCheck() throws -> CheckReportMsg {
        HookingSignals.debuggerReport().msg
    }
}
