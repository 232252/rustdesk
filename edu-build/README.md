# 教育多媒体专版：本地构建说明

在 Windows 上把本仓库编译成 `EduMedia-<版本>-install.exe`（免 MSI）。全部改动已在 `edu-edition` 分支上。

## 1. 前置条件

| 组件 | 版本 / 要求 | 检查命令 |
| --- | --- | --- |
| Windows | 10/11 x64 | — |
| Visual Studio 2022 | 勾选“使用 C++ 的桌面开发”+ Windows 11 SDK | `where cl` |
| Rust | 1.75，带 `x86_64-pc-windows-msvc` | `rustup target list --installed` |
| Flutter | **3.24.5**（版本必须固定） | `flutter --version` |
| vcpkg | 放在 `C:\vcpkg`，`VCPKG_ROOT` 指向它 | `echo $env:VCPKG_ROOT` |
| LLVM | 15.x（vcpkg 编译 ffmpeg 需要 libclang） | `where clang` |
| Python | 3.x（能 `pip install`） | `python --version` |
| Git | 任意较新版本 | `git --version` |

准备 vcpkg（只做一次）：

```powershell
git clone https://github.com/microsoft/vcpkg C:\vcpkg
C:\vcpkg\bootstrap-vcpkg.bat
setx VCPKG_ROOT C:\vcpkg
```

## 2. 构建

```powershell
cd <仓库根目录>
powershell -ExecutionPolicy Bypass -File .\edu-build\build-edu.ps1
```

脚本按顺序做这些事，任一步失败会直接报错停下：

1. 检查工具链与 MSVC target；
2. `git submodule update --init --recursive`（`libs/hbb_common` 必须检出）；
3. `vcpkg install --triplet x64-windows-static`（首次会编 ffmpeg/libvpx/opus，30 分钟量级）；
4. 安装 `cargo-expand 1.0.95` 与 `flutter_rust_bridge_codegen 1.80.1`；
5. `flutter pub get --enforce-lockfile`（锁文件必须匹配 Flutter 3.24.5）；
6. 换上 RustDesk 官方构建用的 Flutter 引擎（含 SHA-256 校验）；
7. **生成 FFI 桥接代码**（`generated_bridge.dart` / `bridge_generated*.rs` 都是 gitignore 的，跳过这步构建必失败）；
8. `python build.py --portable --flutter --hwcodec --vram`；
9. 把 `rustdesk-<版本>-install.exe` 改名为 `EduMedia-<版本>-install.exe`。

可用开关：`-SkipEnginePatch`（不换引擎）、`-SkipCodegen`（已生成过桥接代码时）、`-ApplyFlutterPatch`（给 SDK 打下拉框补丁，仅影响一个下拉筛选的运行时小问题）。

首次全量构建约 30–60 分钟；之后的增量构建约 5–10 分钟。

## 3. 安装与验收

1. 双击 `EduMedia-<版本>-install.exe`；
2. 安装页要求**设置管理密码**（≥6 位，不自动去空格，输入两次）——这个密码同时用于：解锁本机界面、卸载、远程连接；
   升级安装保留现有密码；若服务密码缺失，安装页要求输入现有管理密码做修复安装；
3. 装完检查：
   - `C:\Program Files\EduMedia\EduMedia.exe` 存在（安装脚本会断言该文件存在）；
   - 服务名 `EduMedia` 存在、启动类型为自动、当前 Running、二进制路径指向 `EduMedia.exe`（`sc qc EduMedia` / `sc query EduMedia`）；
   - 快捷方式、`UninstallString`、登录启动项 `ProgramData\Microsoft\Windows\Start Menu\Programs\Startup\EduMedia Tray.lnk` 均指向 `EduMedia.exe`；
   - `HKLM\SOFTWARE\EduMedia` 存在 64 位视图的 `EduAdminSalt`/`EduAdminHash`（只检查存在，不读取/打印内容）；
   - **没有托盘图标**（`hide-tray=Y`）；
   - 双击桌面/开始菜单图标 → 直接是中文密码界面；输错停在原地，输对进入主界面；
   - 关闭主窗口后进程仍驻留，再次打开仍是密码界面；
   - 锁定状态下点退出按钮/托盘退出 → 不退出并显示密码界面；解锁后可退出；
   - 设置页里**没有**“停止服务”开关；界面中审批模式、验证方式、隐藏连接管理器等固定不可改；
   - “应用和功能”里点卸载 → 先弹密码页，密码错则无法卸载；直接运行 `EduMedia.exe --uninstall-service` 必须失败且服务保持 Running；
   - 卸载成功后 `HKLM\SOFTWARE\EduMedia` 密码值、服务、目录、开始菜单项均被清理；
   - 另一台机器用*该密码*连接本机 → 本机全程无任何窗口/托盘变化，画面正常；断开后服务仍在；
   - 同一台/另一台用错误密码或空密码连接 → 连接被拒绝，本机无接受窗口、无 CM 窗口；
   - 结束服务进程或重启服务 → 服务自动恢复运行（失败恢复动作 5s/10s/30s 重启，60s 后重置计数）。

## 4. 实现要点（排查时看这里）

- 身份与强制项在 `src/edu.rs`：应用名 `EduMedia`、`hide-tray`、`hide-stop-service` 写入 `BUILTIN_SETTINGS`，`approve-mode=password`、`verification-method=use-permanent-password`、`allow-hide-cm=Y`、`enable-check-update=N`、`allow-auto-update=N` 写入最高优先级 `OVERWRITE_SETTINGS`（`Config::get_option` 先看它，且 `is_option_fixed` 因它显示为固定）；`stop-service`/强制项在 `ui_interface`、`flutter_ffi`、`ipc`、CLI 都被拦截；
- 密码存 `HKLM\SOFTWARE\EduMedia`（salt + SHA-256，普通账号改不了）；安装页通过进程内暂存 -> 受保护文件（`ProtectedInstallFile`）-> 提权脚本中的 `EduMedia.exe --edu-provision <file>` 写入（仅提权进程运行）；不进入命令行明文/日志；
- 安装脚本在 XCOPY 后执行 `move /Y rustdesk.exe EduMedia.exe` 并断言 `EduMedia.exe` 存在，否则非零退出；服务创建保持自动启动并写入失败重启动作（Rust 侧 `edu_configure_service_failure_actions` + runner `ConfigureServiceFailureActions`）；
- `--edu-provision` 写注册表后通过 IPC `set_permanent_password_with_ack` 重试最多 30s，并等待 `check_edu_service_ready`（exe、服务自动启动、Running、服务密码查询为已设置）通过；失败回滚首次安装写入的密码值；
- 卸载拦截在 `src/core_main.rs`：`--uninstall` 始终转成 `--edu-uninstall` 走 Flutter 密码页；密码缺失/错误不卸载；`--uninstall-service`、`--before-uninstall`、`--install-service` 对已安装环境直接拒绝；卸载脚本清理 `HKLM\SOFTWARE\EduMedia` 的密码值；
- 界面锁在 `flutter/lib/edu_lock.dart` + `edu_lock_page.dart`：主窗口、`--cm`、多窗口根均包 `EduGate`；关闭/隐藏主窗口时 `eduRelock()` 重锁并通知 Rust 内存状态 `UI_UNLOCKED=false`；退出路径（退出按钮、托盘退出/活动窗口清空、URL close）经 `eduCanExit()` 检查，锁定状态拒绝退出并显示锁页；
- 服务密码就绪缺失时界面保持锁定并显示“服务密码未就绪，请使用安装器修复安装”提示。

## 5. 已知限制

- **未签名**：安装时会有 SmartScreen 提示；要消除需代码签名证书。
- **管理员可绕过**：拥有本机管理员权限的人可以强杀服务、删注册表项、直接用系统工具卸载——密码门禁挡的是普通账号，不是本机管理员。
- 中文名只用在窗口标题与安装包名；安装目录/服务名是 ASCII `EduMedia`（中文服务名与路径有兼容风险，故意避开）。
- 只产出 exe（免 MSI）；MSI 安装不在支持范围内。

## 6. 常见故障

| 现象 | 处理 |
| --- | --- |
| `flutter pub get --enforce-lockfile` 失败 | Flutter 版本不是 3.24.5 |
| 构建报缺失 `generated_bridge.dart` | 加 `-SkipCodegen:$false` 重跑，或手工执行脚本第 7 步的命令 |
| `vcpkg install` 卡在 ffmpeg | 首次正常，30 分钟量级；不要中断 |
| 引擎下载哈希不匹配 | 上游 `rustdesk/engine` 的 `main` 是原地更新的；核对脚本里的 SHA 或先 `-SkipEnginePatch` 试构建 |
| `link.exe` 找不到 | 没有装 VS2022 的 C++ 工作负载，或没在 VS 开发者命令行里运行 |
