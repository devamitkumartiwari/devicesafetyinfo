import '../../../core/result/check_type.dart';
import '../../../core/runner/check_runner.dart';
import '../../../core/runner/detection_api.dart';
import '../domain/emulator_repository.dart';

/// Emulator (Android) and simulator (iOS) detection.
///
/// High (every policy): emulator hardware (goldfish, ranchu), QEMU properties, emulator-only
/// build names, the iOS simulator. Medium (standard and strict): a `generic` fingerprint alone,
/// an x86-only CPU, `qemu.hw.mainkeys`. Low (strict only): generic or unknown words in other
/// build fields, no motion sensors, which some budget phones and custom ROMs also report.
final class EmulatorApi extends DetectionApi {
  /// Created by `DeviceSafety`; apps use `DeviceSafety.emulator`.
  EmulatorApi(CheckRunner runner, EmulatorRepository repository)
    : super(CheckType.emulator, runner, repository.emulatorReport);
}
