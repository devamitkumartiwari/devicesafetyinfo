import '../../../core/result/check_type.dart';
import '../../../core/runner/check_runner.dart';
import '../../../core/runner/detection_api.dart';
import '../domain/root_repository.dart';

/// Root (Android) and jailbreak (iOS) detection.
///
/// High (every policy): Magisk, KernelSU, APatch or SuperSU files, mounts or manager apps;
/// executable `magisk`, `ksud` or `resetprop`; `ro.secure=0` or adbd as root; a failed
/// IOSSecuritySuite jailbreak check; jailbreak files found by the native C check.
///
/// Medium (standard and strict): an executable `su`, a read-write `/` or `/system`, SELinux
/// permissive, a debuggable release build, LineageOS root access, one-click root apps. Root
/// tools cause these, but some genuine stock ROMs ship them.
///
/// Low (strict only): a non-executable `su`, busybox, OEM partitions on system folders,
/// `test-keys`, an unlocked bootloader, a root-cloaking app, a jailbreak-app URL scheme. See the
/// advanced guide's signal catalogue for the full list.
final class RootApi extends DetectionApi {
  /// Created by `DeviceSafety`; apps use `DeviceSafety.root`.
  RootApi(CheckRunner runner, RootRepository repository)
    : super(CheckType.root, runner, repository.rootReport);
}
