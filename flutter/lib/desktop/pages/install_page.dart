import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/desktop/widgets/install_directory_confirmation.dart';
import 'package:flutter_hbb/desktop/widgets/tabbar_widget.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/models/state_model.dart';
import 'package:get/get.dart';
import 'package:path/path.dart';
import 'package:url_launcher/url_launcher_string.dart';
import 'package:window_manager/window_manager.dart';

class InstallPage extends StatefulWidget {
  const InstallPage({Key? key}) : super(key: key);

  @override
  State<InstallPage> createState() => _InstallPageState();
}

class _InstallPageState extends State<InstallPage> {
  final tabController = DesktopTabController(tabType: DesktopTabType.main);

  _InstallPageState() {
    Get.put<DesktopTabController>(tabController);
    const label = "install";
    tabController.add(TabInfo(
        key: label,
        label: label,
        closable: false,
        page: _InstallPageBody(
          key: const ValueKey(label),
        )));
  }

  @override
  void dispose() {
    super.dispose();
    Get.delete<DesktopTabController>();
  }

  @override
  Widget build(BuildContext context) {
    return DragToResizeArea(
      resizeEdgeSize: stateGlobal.resizeEdgeSize.value,
      enableResizeEdges: windowManagerEnableResizeEdges,
      child: Container(
        child: Scaffold(
            backgroundColor: Theme.of(context).colorScheme.background,
            body: DesktopTab(controller: tabController)),
      ),
    );
  }
}

class _InstallPageBody extends StatefulWidget {
  const _InstallPageBody({Key? key}) : super(key: key);

  @override
  State<_InstallPageBody> createState() => _InstallPageBodyState();
}

class _InstallPageBodyState extends State<_InstallPageBody>
    with WindowListener {
  static const _printerStatusTimeout = Duration(seconds: 5);

  late final TextEditingController controller;
  final RxBool startmenu = true.obs;
  final RxBool desktopicon = true.obs;
  final RxBool printer = false.obs;
  final RxBool showProgress = false.obs;
  final RxBool btnEnabled = true.obs;
  final RxBool cancelEnabled = true.obs;
  // A first install sets the administrator password; upgrades keep the stored one.
  // When an upgrade finds the service not ready, the existing password is required
  // to run a repair provisioning pass instead of installing silently broken.
  final bool needsAdminPassword = !bind.mainEduIsPasswordSet();
  final bool needsRepair = bind.mainEduIsPasswordSet() &&
      bind.mainEduNeedsRepair().isNotEmpty;
  late final TextEditingController passwordController;
  late final TextEditingController confirmController;
  final RxString passwordError = ''.obs;
  final RxString installError = ''.obs;

  // todo move to theme.
  final buttonStyle = OutlinedButton.styleFrom(
    textStyle: TextStyle(fontSize: 14, fontWeight: FontWeight.normal),
    padding: EdgeInsets.symmetric(vertical: 15, horizontal: 12),
  );

  _InstallPageBodyState() {
    controller = TextEditingController(text: bind.installInstallPath());
    passwordController = TextEditingController();
    confirmController = TextEditingController();
    final installOptions = jsonDecode(bind.installInstallOptions());
    startmenu.value = installOptions['STARTMENUSHORTCUTS'] != '0';
    desktopicon.value = installOptions['DESKTOPSHORTCUTS'] != '0';
    printer.value = installOptions['PRINTER'] == '1';
  }

  Future<void> _loadPrinterStatus() async {
    btnEnabled.value = false;
    showProgress.value = true;
    try {
      final status = await bind
          .mainGetCommon(key: 'is-printer-installed')
          .timeout(_printerStatusTimeout);
      printer.value = status == 'true';
      if (status != 'true' && status != 'false') {
        debugPrint('Failed to check printer installation status: $status');
      }
    } catch (e) {
      printer.value = false;
      debugPrint('Failed to check printer installation status: $e');
    } finally {
      showProgress.value = false;
      btnEnabled.value = true;
    }
  }

  @override
  void initState() {
    windowManager.addListener(this);
    super.initState();
    if (printer.value) {
      _loadPrinterStatus();
    }
  }

  @override
  void dispose() {
    windowManager.removeListener(this);
    passwordController.dispose();
    confirmController.dispose();
    super.dispose();
  }

  @override
  void onWindowClose() {
    gFFI.close();
    super.onWindowClose();
    windowManager.setPreventClose(false);
    windowManager.close();
  }

  InkWell Option(RxBool option, {String label = ''}) {
    return InkWell(
      // todo mouseCursor: "SystemMouseCursors.forbidden" or no cursor on btnEnabled == false
      borderRadius: BorderRadius.circular(6),
      onTap: () => btnEnabled.value ? option.value = !option.value : null,
      child: Row(
        children: [
          Obx(
            () => Checkbox(
              visualDensity: VisualDensity(horizontal: -4, vertical: -4),
              value: option.value,
              onChanged: (v) =>
                  btnEnabled.value ? option.value = !option.value : null,
            ).marginOnly(right: 8),
          ),
          Expanded(
            child: Text(translate(label)),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final double em = 13;
    final isDarkTheme = MyTheme.currentThemeMode() == ThemeMode.dark;
    return Scaffold(
        backgroundColor: null,
        body: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(translate('Installation'),
                  style: Theme.of(context).textTheme.headlineMedium),
              Table(
                columnWidths: const {
                  0: IntrinsicColumnWidth(),
                  2: IntrinsicColumnWidth(),
                },
                defaultVerticalAlignment: TableCellVerticalAlignment.middle,
                children: [
                  TableRow(
                    children: [
                      Text('${translate('Installation Path')}:')
                          .marginOnly(right: 10),
                      TextField(
                        controller: controller,
                        readOnly: true,
                        decoration: InputDecoration(
                          contentPadding: EdgeInsets.all(0.75 * em),
                        ),
                      ).workaroundFreezeLinuxMint().marginOnly(right: 10),
                      Obx(
                        () => OutlinedButton.icon(
                          icon: Icon(Icons.folder_outlined, size: 16),
                          onPressed:
                              btnEnabled.value ? selectInstallPath : null,
                          style: buttonStyle,
                          label: Text(translate('Change Path')),
                        ),
                      ),
                    ],
                  ),
                  TableRow(
                    children: [
                      const SizedBox.shrink(),
                      ValueListenableBuilder<TextEditingValue>(
                        valueListenable: controller,
                        builder: (context, value, child) =>
                            InstallDirectoryWarning(directoryPath: value.text),
                      ).marginOnly(right: 10),
                      const SizedBox.shrink(),
                    ],
                  ),
                ],
              ).marginSymmetric(vertical: 2 * em),
              Option(startmenu, label: 'Create start menu shortcuts')
                  .marginOnly(bottom: 7),
              Option(desktopicon, label: 'Create desktop icon')
                  .marginOnly(bottom: 7),
              Option(printer, label: 'Install {$appName} Printer'),
              Container(
                  padding: EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: isDarkTheme
                        ? Color.fromARGB(135, 87, 87, 90)
                        : Colors.grey[100],
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: Colors.grey),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.info_outline_rounded, size: 32)
                          .marginOnly(right: 16),
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(translate('agreement_tip'))
                              .marginOnly(bottom: em),
                          InkWell(
                            hoverColor: Colors.transparent,
                            onTap: () => launchUrlString(
                                'https://rustdesk.com/privacy.html'),
                            child: Tooltip(
                              message: 'https://rustdesk.com/privacy.html',
                              child: Row(children: [
                                Icon(Icons.launch_outlined, size: 16)
                                    .marginOnly(right: 5),
                                Text(
                                  translate('End-user license agreement'),
                                  style: const TextStyle(
                                      decoration: TextDecoration.underline),
                                )
                              ]),
                            ),
                          ),
                        ],
                      )
                    ],
                  )).marginSymmetric(vertical: 2 * em),
              if (needsRepair) ...[
                Text('修复安装',
                    style: Theme.of(context).textTheme.titleSmall)
                    .marginSymmetric(vertical: em / 2),
                Text('服务密码未就绪，请输入现有管理密码以修复安装。',
                    style: TextStyle(
                        color: Theme.of(context).colorScheme.error))
                    .marginOnly(bottom: em / 2),
                TextField(
                  controller: passwordController,
                  autofocus: true,
                  obscureText: true,
                  onSubmitted: (_) => install(),
                  decoration: const InputDecoration(
                    labelText: '现有管理密码',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ).marginOnly(bottom: em / 2),
              ] else if (needsAdminPassword) ...[
                Text('设置管理密码',
                    style: Theme.of(context).textTheme.titleSmall)
                    .marginSymmetric(vertical: em / 2),
                const Text('该密码用于解锁本机界面、卸载客户端和远程连接，请妥善保管。'),
                Table(
                  columnWidths: const {
                    0: IntrinsicColumnWidth(),
                    2: IntrinsicColumnWidth(),
                  },
                  defaultVerticalAlignment: TableCellVerticalAlignment.middle,
                  children: [
                    TableRow(
                      children: [
                        Text('${translate('Password')}:')
                            .marginOnly(right: 10),
                        TextField(
                          controller: passwordController,
                          autofocus: true,
                          obscureText: true,
                          decoration: const InputDecoration(
                            border: OutlineInputBorder(),
                            isDense: true,
                          ),
                        ).marginOnly(right: 10),
                        const SizedBox.shrink(),
                      ],
                    ),
                    TableRow(
                      children: [
                        Text('确认密码:').marginOnly(right: 10),
                        TextField(
                          controller: confirmController,
                          obscureText: true,
                          onSubmitted: (_) => install(),
                          decoration: const InputDecoration(
                            border: OutlineInputBorder(),
                            isDense: true,
                          ),
                        ).marginOnly(right: 10),
                        const SizedBox.shrink(),
                      ],
                    ),
                  ],
                ),
                Obx(() => passwordError.value.isEmpty
                    ? const SizedBox.shrink()
                    : Text(passwordError.value,
                            style: TextStyle(
                                color: Theme.of(context).colorScheme.error))
                        .marginOnly(top: em / 2)),
              ],
              Obx(() => installError.value.isEmpty
                  ? const SizedBox.shrink()
                  : Text(installError.value,
                          style: TextStyle(
                              color: Theme.of(context).colorScheme.error))
                      .marginOnly(top: em / 2)),
              Row(
                children: [
                  Expanded(
                    // NOT use Offstage to wrap LinearProgressIndicator
                    child: Obx(() => showProgress.value
                        ? LinearProgressIndicator().marginOnly(right: 10)
                        : Offstage()),
                  ),
                  Obx(
                    () => OutlinedButton.icon(
                      icon: Icon(Icons.close_rounded, size: 16),
                      label: Text(translate('Cancel')),
                      onPressed: cancelEnabled.value
                          ? () => windowManager.close()
                          : null,
                      style: buttonStyle,
                    ).marginOnly(right: 10),
                  ),
                  Obx(
                    () => ElevatedButton.icon(
                      icon: Icon(Icons.done_rounded, size: 16),
                      label: Text(translate('Accept and Install')),
                      onPressed: btnEnabled.value ? install : null,
                      style: buttonStyle,
                    ),
                  ),
                  // Run without install is not offered on the education edition;
                  // installation is the only way to set the administrator password.
                  if (!bind.mainEduIsEduBuild())
                    Offstage(
                      offstage: bind.installShowRunWithoutInstall(),
                      child: Obx(
                        () => OutlinedButton.icon(
                          icon: Icon(Icons.screen_share_outlined, size: 16),
                          label: Text(translate('Run without install')),
                          onPressed: btnEnabled.value
                              ? () => bind.installRunWithoutInstall()
                              : null,
                          style: buttonStyle,
                        ).marginOnly(left: 10),
                      ),
                    ),
                ],
              )
            ],
          ).paddingSymmetric(horizontal: 4 * em, vertical: 3 * em),
        ));
  }

  /// Returns true when the password fields are acceptable. Leading/trailing spaces
  /// are kept as typed; the confirmation field catches mismatches.
  Future<bool> _validateAdminPassword() async {
    if (needsRepair) {
      final password = passwordController.text;
      if (password.isEmpty) {
        passwordError.value = '请输入现有管理密码';
        return false;
      }
      final error = bind.mainEduRepairInstall(password: password);
      if (error.isNotEmpty) {
        passwordError.value = error;
        return false;
      }
      passwordError.value = '';
      return true;
    }
    if (!needsAdminPassword) return true;
    final password = passwordController.text;
    final ruleError = bind.mainEduValidatePassword(password: password);
    if (ruleError.isNotEmpty) {
      passwordError.value = '密码至少 6 位';
      return false;
    }
    if (password != confirmController.text) {
      passwordError.value = '两次输入的密码不一致';
      return false;
    }
    passwordError.value = '';
    // Handed to the install step in the same process, so it never reaches a command line.
    await bind.mainEduStageInstallPassword(password: password);
    return true;
  }

  Future<void> install() async {
    if (!btnEnabled.value) return;
    installError.value = '';
    if (!await _validateAdminPassword()) return;
    final installPath = controller.text;
    do_install() async {
      btnEnabled.value = false;
      cancelEnabled.value = false;
      showProgress.value = true;
      String args = '';
      if (startmenu.value) args += ' startmenu';
      if (desktopicon.value) args += ' desktopicon';
      if (printer.value) args += ' printer';
      final error =
          await bind.installInstallMeResult(options: args, path: installPath);
      if (!mounted) return;
      showProgress.value = false;
      if (error.isNotEmpty) {
        installError.value = '安装失败: $error';
        passwordError.value = '';
        // Clear staged secret and allow a retry.
        if (needsAdminPassword) {
          await bind.mainEduStageInstallPassword(password: '');
        }
        btnEnabled.value = true;
        cancelEnabled.value = true;
        return;
      }
      // Success: the Rust side starts the installed app; close the installer window.
      windowManager.close();
    }

    btnEnabled.value = false;
    try {
      final confirmed =
          await confirmInstallDirectory(this.context, targetPath: installPath);
      if (!mounted || !confirmed) return;
      await do_install();
    } finally {
      if (mounted && !showProgress.value) btnEnabled.value = true;
    }
  }

  void selectInstallPath() async {
    String? install_path = await FilePicker.platform
        .getDirectoryPath(initialDirectory: controller.text);
    if (install_path != null) {
      controller.text = join(install_path, await bind.mainGetAppName());
    }
  }
}
