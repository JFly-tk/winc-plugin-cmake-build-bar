# CMake Build Bar (`jfly-tk.cmake-build-bar`)

[English README](README.md)

通用 CMake 工具栏插件，纯声明式实现（`type: declarative`），使用 Winc 原生插件设置（`contributes.settings`）与终端命令，支持 Windows。面向任意包含 `CMakeLists.txt` 的工程，不绑定特定语言目标或 Qt 版本（Qt 项目可选支持，非必需）。

## 工具栏按钮（固定 4 个）

仅当项目根目录存在 `CMakeLists.txt` 时显示（`when.projectFiles`）：

| 按钮 | 图标 | 行为 |
| --- | --- | --- |
| 结束 | `winc:stop` | 结束可执行文件路径位于当前构建目录内、与构建目录 / 配置的 `runExe` 对应的运行中进程；构建目录外的同名进程不会被误杀 |
| 构建运行 | `winc:run` | 先静默结束旧目标进程，再按需配置、编译并启动可执行文件；编译错误/警告同步到问题面板 |
| 清理 | `winc:clean` | 执行 `cmake --build <构建目录> --config <类型> --target clean` |
| 配置 | `winc:configure` | 调用内置 `settings` 命令打开 Winc 设置页，在左侧列表选择「CMake 构建调试栏」即可修改参数 |

**点执行按钮永不弹输入框**，日志在 Winc 集成终端实时输出；执行前自动保存未落盘的编辑文件（`save: "all"`）。命令面板还提供「运行」「仅构建」「重新配置」等命令。

## 参数配置（原生插件设置）

所有参数在 Winc「设置 → 插件 → CMake 构建调试栏」中配置，关闭再打开始终回显已保存的值；不同工程需要不同配置时可开启 Winc 的「仅对当前项目单独设置」。

| 设置项 key | 默认值 | 说明 |
| --- | --- | --- |
| `buildType` | `RelWithDebInfo` | `Debug` / `RelWithDebInfo` / `Release` / `MinSizeRel` |
| `generator` | `auto` | `auto` 优先沿用缓存生成器，否则优先 Ninja、其次本机 VS、再次 NMake；也可手填 `Visual Studio 17 2022` 等 |
| `compiler` | `auto` | `auto` / `msvc` / `clang-cl` / `gcc` / `clang`；`auto` 优先沿用缓存编译器（包括普通 `clang` / `clang++`）；切换编译器或生成器导致与缓存不一致时会自动清理 CMake 缓存后重配 |
| `toolchainFile` | 留空 | 可选 `CMAKE_TOOLCHAIN_FILE`；留空自动沿用缓存中的工具链文件 |
| `buildDir` | `auto` | `auto` 在常见构建目录中按生成器/编译器匹配度自动选择，无缓存则用 `<项目>/build` |
| `target` | `all` | `all` 编译全部目标；指定具体 target 名时也便于「结束 / 运行」精确找 exe |
| `runExe` | `auto` | `auto` 自动定位产物（优先与项目同名的 exe）；支持显式路径和 `<BuildType>` 占位符 |
| `qtDir` | `auto` | 工程引用 Qt 时才自动探测本机 Qt 套件（或沿用缓存）；填 `-` 强制完全不传 Qt；也可指定 Qt 套件目录 |
| `extraArgs` | 留空 | 追加给 `cmake` 配置命令的额外参数 |

## 运行环境与外部工具依赖

- Windows、Winc `>= 0.4.0`、PowerShell 7（`pwsh.exe` 在 `PATH` 中），**不需要安装 Python**。
- CMake（`PATH`、Visual Studio 自带或 `C:\Qt\Tools\CMake_64\bin\cmake.exe`）。
- 与所选编译器匹配的构建工具：MSVC 需 Visual Studio C++ 桌面开发工作负载；`clang-cl` 需 LLVM 或 VS Clang 组件；`clang` 需 LLVM 的 `clang.exe` / `clang++.exe`（在 PATH 中或 VS 自带 LLVM）；`gcc` 需 MinGW-w64；Ninja 生成器需 `ninja.exe`（支持 VS/Qt 自带 Ninja）。

## 权限与数据说明

- 权限声明：仅申请 `pwsh.exe` 的 `process` 权限（`{"kind": "process", "command": "pwsh.exe"}`），不申请宽泛的 `"process"`。Winc 只直接启动这一个 `pwsh.exe`，脚本里的 `cmake`、编译器和生成的程序都作为它的子进程运行。
- **首次安装或权限声明变更后的授权提示**：Winc 对新增/变更的权限默认不自动授予，会显示黄色权限确认通知。在你点「允许」之前，Winc 会暂时跳过注册本插件的 `pwsh.exe` 命令，因此执行按钮暂时不能运行，「设置 → 插件」详情页也可能显示按钮目标警告——这是 Winc 的正常安全机制，不是插件故障。授权方式二选一：
  1. 点击黄色权限通知上的 **「允许」**；或
  2. 打开 **设置 → 插件 → CMake 构建调试栏**，在权限区域打开 `pwsh.exe` 进程权限开关。
- 授权一次后所有执行按钮立即恢复正常，重启不再提示。「配置」按钮使用内置 `settings` 动作，不需要任何进程权限。
- 脚本只读本地 `CMakeLists.txt` 与 `CMakeCache.txt`，调用本地 CMake / 编译工具，并在「结束 / 构建运行」时启动或结束本工程构建产物。
- 插件本身**不发起网络请求、不上传任何数据**；配置由 Winc 本地存储，脚本不写私有配置缓存文件。项目自身 CMake 配置如需拉取依赖，网络行为取决于你的 CMakeLists 配置。
