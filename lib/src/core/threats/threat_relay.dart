import 'dart:async';

import 'threat_bus.dart';

/// Threat events raised by optional parts of the package that don't depend on
/// `DeviceSafety` (such as `package:device_safety_info/env.dart`). `DeviceSafety.threats`
/// includes them.
abstract final class ThreatRelay {
  static final StreamController<ThreatEvent> _controller =
      StreamController<ThreatEvent>.broadcast();

  /// The relayed events.
  static Stream<ThreatEvent> get events => _controller.stream;

  /// Relays [event].
  static void emit(ThreatEvent event) {
    if (_controller.hasListener) _controller.add(event);
  }
}
