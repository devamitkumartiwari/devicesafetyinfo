// Entry point the Dart analysis server loads (see README.md for how to enable it).
import 'package:analysis_server_plugin/plugin.dart';
import 'package:analysis_server_plugin/registry.dart';

import 'src/rules.dart';

/// The plugin instance the analysis server looks for.
final plugin = DeviceSafetyInfoLints();

/// Registers the secure env rules.
class DeviceSafetyInfoLints extends Plugin {
  @override
  String get name => 'device_safety_info_lints';

  @override
  void register(PluginRegistry registry) {
    registry
      ..registerWarningRule(SecretInLog())
      ..registerWarningRule(SecretNotDisposed())
      ..registerLintRule(UnsafeSecretString());
  }
}
