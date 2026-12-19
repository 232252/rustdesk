import 'package:flutter/material.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:window_manager/window_manager.dart';

/// Asked for the administrator password before the client removes itself.
///
/// Reached from the uninstall entry (`--uninstall`), which the core redirects here
/// whenever a password is configured, so neither the Start menu shortcut nor
/// Apps & features can remove the client without it.
class EduUninstallPage extends StatefulWidget {
  const EduUninstallPage({super.key});

  @override
  State<EduUninstallPage> createState() => _EduUninstallPageState();
}

class _EduUninstallPageState extends State<EduUninstallPage> {
  final _password = TextEditingController();
  String _error = '';
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    if (!bind.mainEduIsPasswordSet()) {
      _error = '管理密码未配置，请重新安装修复';
    }
  }

  @override
  void dispose() {
    _password.dispose();
    super.dispose();
  }

  Future<void> _uninstall() async {
    if (_busy) return;
    if (!bind.mainEduIsPasswordSet()) {
      setState(() => _error = '管理密码未配置，请重新安装修复');
      return;
    }
    if (_password.text.isEmpty) {
      setState(() => _error = '请输入管理密码');
      return;
    }
    setState(() {
      _busy = true;
      _error = '';
    });
    final result = bind.mainEduUninstall(password: _password.text);
    if (!mounted) return;
    // On success the process exits from the Rust side, so only a failure returns.
    setState(() {
      _busy = false;
      _error = result.isEmpty ? '卸载失败' : result;
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: Card(
          child: Container(
            width: 420,
            padding: const EdgeInsets.all(28),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  '卸载 ${bind.mainGetDisplayName()}',
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                const SizedBox(height: 8),
                const Text('卸载前需要验证管理密码。'),
                const SizedBox(height: 20),
                TextField(
                  controller: _password,
                  autofocus: true,
                  obscureText: true,
                  enabled: !_busy,
                  onSubmitted: (_) => _uninstall(),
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
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    OutlinedButton(
                      onPressed: _busy ? null : () => windowManager.close(),
                      child: const Text('取消'),
                    ),
                    const SizedBox(width: 12),
                    ElevatedButton(
                      onPressed: (_busy || !bind.mainEduIsPasswordSet())
                          ? null
                          : _uninstall,
                      child: const Text('确认卸载'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
