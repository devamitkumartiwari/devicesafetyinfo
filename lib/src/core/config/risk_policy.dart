/// Which indicators make a check report `detected`. Pick one per check, or one for all of them
/// with `DeviceSafetyConfig.defaultPolicy`.
///
/// | Policy | Detected when a signal is |
/// |---|---|
/// | [light] (default) | `RiskLevel.high` |
/// | [standard] | `RiskLevel.medium` or `high` |
/// | [strict] | any level |
enum RiskPolicy {
  /// The check doesn't run. Its result has status `CheckStatus.skipped` and is never detected.
  off,

  /// Only clear evidence (`RiskLevel.high`) counts: what an attack tool or emulator produces.
  /// The default. Genuine phones aren't flagged, even ones with unusual stock firmware.
  light,

  /// Clear evidence and meaningful indicators (`RiskLevel.medium` and `high`) count. Catches
  /// more, but some genuine phones (budget ROMs that ship `su` or debuggable builds, x86
  /// Chromebooks) are flagged.
  standard,

  /// Any indicator (`RiskLevel.low`, `medium` or `high`) counts. Expect normal devices, often
  /// budget phones and custom ROMs, to be flagged.
  strict,
}
