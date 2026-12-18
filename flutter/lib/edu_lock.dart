import 'package:flutter/material.dart';

/// Holds the lock state of the local user interface.
///
/// The state lives in memory only, so restarting the process locks the UI again and
/// nothing on disk can be edited to skip it. The password check is injected so the
/// gate can be tested without the FFI bridge.
class EduLockController extends ChangeNotifier {
  EduLockController({required this.isPasswordSet, required this.verify})
      : _isLocked = isPasswordSet;

  /// Whether an administrator password is configured. Without one the stock UI is
  /// shown untouched, so an install that never got a password still works.
  final bool isPasswordSet;

  /// Returns true when the password matches.
  final Future<bool> Function(String password) verify;

  bool _isLocked;

  bool get isLocked => _isLocked;

  Future<bool> unlock(String password) async {
    if (!isPasswordSet) {
      _setLocked(false);
      return true;
    }
    if (password.isEmpty) {
      return false;
    }
    final ok = await verify(password);
    if (ok) {
      _setLocked(false);
    }
    return ok;
  }

  void _setLocked(bool value) {
    if (_isLocked == value) {
      return;
    }
    _isLocked = value;
    notifyListeners();
  }
}

/// Shows [buildLockPage] instead of [child] while the UI is locked.
class EduGate extends StatelessWidget {
  const EduGate({
    super.key,
    required this.controller,
    required this.child,
    required this.buildLockPage,
  });

  final EduLockController controller;
  final Widget child;
  final Widget Function(BuildContext context, EduLockController controller)
      buildLockPage;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) {
        if (controller.isPasswordSet && controller.isLocked) {
          return buildLockPage(context, controller);
        }
        return child;
      },
    );
  }
}
