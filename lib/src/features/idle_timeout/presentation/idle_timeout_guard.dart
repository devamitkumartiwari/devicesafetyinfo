import 'dart:async';

import 'package:flutter/services.dart' show HardwareKeyboard, KeyEvent;
import 'package:flutter/widgets.dart';

/// Calls [onTimeout] after [timeout] without user activity inside [child]. Use it to lock a
/// banking session after inactivity.
///
/// Activity is a pointer event (tap, drag, scroll), a hardware key press, or a call to
/// [IdleTimeoutGuard.reset] (`SecureEditableText` calls it on every change, so typing on the
/// on-screen keyboard counts too). Time is measured on the wall clock, so time spent in the
/// background counts: if the app comes back after [timeout] has passed, [onTimeout] runs right
/// away.
///
/// ```dart
/// IdleTimeoutGuard(
///   timeout: const Duration(minutes: 5),
///   onTimeout: () => auth.lock(),
///   child: const HomePage(),
/// )
/// ```
class IdleTimeoutGuard extends StatefulWidget {
  /// Creates the guard.
  const IdleTimeoutGuard({
    super.key,
    required this.timeout,
    required this.onTimeout,
    required this.child,
    @visibleForTesting this.clock = DateTime.now,
  });

  /// How long the user may be inactive.
  final Duration timeout;

  /// Called once when [timeout] elapses without activity.
  final VoidCallback onTimeout;

  /// The guarded subtree.
  final Widget child;

  /// The wall clock. Replaceable in tests.
  final DateTime Function() clock;

  /// Records user activity for the nearest [IdleTimeoutGuard] above [context], for input the
  /// guard can't see itself (such as typing on the on-screen keyboard). Does nothing without
  /// a guard.
  static void reset(BuildContext context) =>
      context.findAncestorStateOfType<_IdleTimeoutGuardState>()?._activity();

  @override
  State<IdleTimeoutGuard> createState() => _IdleTimeoutGuardState();
}

class _IdleTimeoutGuardState extends State<IdleTimeoutGuard> {
  Timer? _timer;
  late DateTime _lastActivity;
  bool _fired = false;
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onResume: _onResume);
    HardwareKeyboard.instance.addHandler(_onKey);
    _activity();
  }

  @override
  void didUpdateWidget(covariant IdleTimeoutGuard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.timeout != widget.timeout) _schedule();
  }

  @override
  void dispose() {
    _timer?.cancel();
    _lifecycle.dispose();
    HardwareKeyboard.instance.removeHandler(_onKey);
    super.dispose();
  }

  bool _onKey(KeyEvent _) {
    _activity();
    return false; // Never consume the key.
  }

  void _activity() {
    _lastActivity = widget.clock();
    _fired = false;
    _schedule();
  }

  /// Arms the timer for whatever is left of the timeout. Capped at [IdleTimeoutGuard.timeout],
  /// so setting the device clock back can't postpone the lock.
  void _schedule() {
    _timer?.cancel();
    if (_fired) return;
    var left = widget.timeout - widget.clock().difference(_lastActivity);
    if (left.isNegative) left = Duration.zero;
    if (left > widget.timeout) left = widget.timeout;
    _timer = Timer(left, _fire);
  }

  /// Back in the foreground: timers don't run while the app is suspended, so check the wall
  /// clock for time spent in the background.
  void _onResume() {
    if (!mounted || _fired) return;
    if (widget.clock().difference(_lastActivity) >= widget.timeout) {
      _fire();
    } else {
      _schedule();
    }
  }

  void _fire() {
    if (!mounted || _fired) return;
    _timer?.cancel();
    _fired = true;
    widget.onTimeout();
  }

  @override
  Widget build(BuildContext context) => Listener(
    behavior: HitTestBehavior.translucent,
    onPointerDown: (_) => _activity(),
    onPointerMove: (_) => _activity(),
    onPointerSignal: (_) => _activity(),
    child: widget.child,
  );
}
