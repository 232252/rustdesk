import 'package:flutter/material.dart';

import '../../edu_lock.dart';

/// First screen of the local UI when an administrator password is configured.
///
/// Deliberately self-contained (no app-wide models) so it can be widget tested.
class EduLockPage extends StatefulWidget {
  const EduLockPage({
    super.key,
    required this.controller,
    required this.appName,
    this.notice,
  });

  final EduLockController controller;
  final String appName;

  /// Shown above the password field, e.g. when the service password is missing
  /// and the installer must repair the installation first.
  final String? notice;

  @override
  State<EduLockPage> createState() => _EduLockPageState();
}

class _EduLockPageState extends State<EduLockPage> {
  final _password = TextEditingController();
  String _error = '';
  bool _busy = false;

  @override
  void dispose() {
    _password.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy) return;
    if (_password.text.isEmpty) {
      setState(() => _error = '请输入管理密码');
      return;
    }
    setState(() {
      _busy = true;
      _error = '';
    });
    final ok = await widget.controller.unlock(_password.text);
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (!ok) _error = '密码错误';
    });
  }

  @override
  Widget build(BuildContext context) {
    final notice = widget.notice;
    return Scaffold(
      body: Center(
        child: Card(
          child: Container(
            width: 360,
            padding: const EdgeInsets.all(28),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Icon(Icons.lock_outline,
                    size: 44, color: Theme.of(context).colorScheme.primary),
                const SizedBox(height: 16),
                Text(
                  widget.appName,
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                const SizedBox(height: 8),
                if (notice != null && notice.isNotEmpty) ...[
                  Text(
                    notice,
                    textAlign: TextAlign.center,
                    style: TextStyle(color: Theme.of(context).colorScheme.error),
                  ),
                  const SizedBox(height: 12),
                ],
                const Text(
                  '请输入管理密码',
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 20),
                TextField(
                  controller: _password,
                  autofocus: true,
                  obscureText: true,
                  enabled: !_busy,
                  onSubmitted: (_) => _submit(),
                  decoration: const InputDecoration(
                    labelText: '管理密码',
                    border: OutlineInputBorder(),
                  ),
                ),
                if (_error.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  Text(
                    _error,
                    style: TextStyle(
                        color: Theme.of(context).colorScheme.error),
                  ),
                ],
                const SizedBox(height: 20),
                ElevatedButton(
                  onPressed: _busy ? null : _submit,
                  child: _busy
                      ? const SizedBox(
                          height: 18,
                          width: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Text('解锁'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
