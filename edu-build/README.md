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
2. 安装页要求**设置管理密码**（≥4 位，输入两次）——这个密码同时用于：解锁本机界面、卸载、远程连接；
3. 装完检查：
   - `C:\Program Files\EduMedia\` 存在，服务名 `EduMedia` 处于运行状态（`sc query EduMedia`）；
   - **没有托盘图标**；
   - 双击桌面/开始菜单图标 → 直接是中文密码界面；输错停在原地，输对进入主界面；
   - 设置页里**没有**“停止服务”开关；
   - “应用和功能”里点卸载 → 先弹密码页，密码错则无法卸载；
   - 另一台机器用*该密码*连接本机 → 本机全程无任何窗口/托盘变化，画面正常；断开后服务仍在。

## 4. 实现要点（排查时看这里）

- 身份与强制项在 `src/edu.rs`：应用名 `EduMedia`、`hide-tray`、`hide-stop-service`、`approve-mode=password`；
- 密码存 `HKLM\SOFTWARE\EduMedia`（salt + SHA-256，普通账号改不了）；安装页通过进程内暂存交给 `install_me`，不进命令行；
- 卸载拦截在 `src/core_main.rs`：`--uninstall` 转成 `--edu-uninstall` 走 Flutter 密码页；`--uninstall-service` 需要内部令牌；
- 界面锁在 `flutter/lib/edu_lock.dart` + `edu_lock_page.dart`，挂在 `main.dart` 的 `home` 外层；
- 远程连接用同一密码做永久密码，靠 IPC 设置并重试（10×3s），失败会记 `log::warn`，此时可在解锁后到设置页手动补设一次。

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
