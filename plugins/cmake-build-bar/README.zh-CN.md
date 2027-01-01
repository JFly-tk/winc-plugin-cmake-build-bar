# CMake 构建调试栏

[English README](README.md)

通用 CMake 工具栏插件（`jfly-tk.cmake-build-bar`），纯声明式实现（`type: declarative`），使用 Winc 原生插件设置（`contributes.settings`）与终端命令，支持 Windows、macOS 与 Linux。面向任意包含 `CMakeLists.txt` 的工程，不绑定特定语言目标或 Qt 版本（Qt 项目可选支持，非必需）。

- **Windows**：由 PowerShell 7（`pwsh.exe`）运行 `scripts/cmake-build.ps1`。
- **Linux / macOS**：由系统自带的 `sh` 运行 `scripts/cmake-build.sh`（POSIX sh），**不依赖 PowerShell / pwsh**，也不需要 Python。

每个命令通过环境变量 `CMAKE_BAR_HOST_OS: "${host:os}"` 把 Winc 判定出的宿主平台传给脚本，脚本优先采用该值；脱离 Winc 手动运行时退回内置检测（`uname -s` / PowerShell 自动变量）。两个脚本实现相同的检测与构建逻辑、输出一致的中文日志，按系统自动选用。

## 工具栏按钮（固定 4 个）

仅当项目根目录存在 `CMakeLists.txt` 时显示（`when.projectFiles`）：

| 按钮 | 图标 | 行为 |
| --- | --- | --- |
| 结束 | `winc:stop` | 结束可执行文件路径位于当前构建目录内、与构建目录 / 配置的 `runExe` 对应的运行中进程，或可执行路径恰好等于解析后目标程序的进程（`runExe` 可指向构建目录外）；其余同名进程不会被误杀 |
| 构建运行 | `winc:run` | 先静默结束旧目标进程，再按需配置、编译并启动可执行文件；编译错误/警告同步到问题面板 |
| 清理 | `winc:clean` | 执行 `cmake --build <构建目录> --config <类型> --target clean` |
| 配置 | `winc:configure` | 调用内置 `settings` 命令打开 Winc 设置页，在左侧列表选择「CMake 构建调试栏」即可修改参数 |

**点执行按钮永不弹输入框**，日志在 Winc 集成终端实时输出；执行前自动保存未落盘的编辑文件（`save: "all"`）。命令面板还提供「运行」「仅构建」「重新配置」等命令。

## 参数配置（原生插件设置）

所有参数在 Winc「设置 → 插件 → CMake 构建调试栏」中配置，关闭再打开始终回显已保存的值；不同工程需要不同配置时可开启 Winc 的「仅对当前项目单独设置」。

| 设置项 key | 标题 | 默认值 | 说明 |
| --- | --- | --- | --- |
| `buildType` | 构建类型 | `RelWithDebInfo` | `Debug` / `RelWithDebInfo` / `Release` / `MinSizeRel` |
| `generator` | 生成器 | `auto` | `auto` 优先沿用缓存生成器；新构建目录在 Windows 上优先 Ninja，其次本机 VS，再次 NMake；在 Linux / macOS 上优先 Ninja，否则 `Unix Makefiles`；也可手填 `Ninja`、`Unix Makefiles`、`Xcode`、`Visual Studio 17 2022` 等 |
| `compiler` | 编译器 | `auto` | `auto` / `msvc` / `clang-cl` / `gcc` / `clang`；`msvc`、`clang-cl` 仅支持 Windows。`auto` 优先沿用缓存编译器（包括普通 `clang` / `clang++`）；新目录 Windows 依次尝试 MSVC / Clang-CL / GCC / Clang，Linux 优先 GCC 再 Clang，macOS 优先 Clang 再 GCC；切换编译器或生成器导致与缓存不一致时会自动清理 CMake 缓存后重配 |
| `toolchainFile` | 工具链文件 | 留空 | 可选 `CMAKE_TOOLCHAIN_FILE`；留空自动沿用缓存中的工具链文件 |
| `buildDir` | 构建目录 | `auto` | `auto` 在常见构建目录中按生成器/编译器匹配度自动选择，无缓存则用 `<项目>/build` |
| `target` | 构建目标 | `all` | `all` 编译全部目标；指定具体 target 名时也便于「结束 / 运行」精确查找可执行文件 |
| `runExe` | 运行可执行文件 | `auto` | `auto` 自动定位产物（Windows 为 exe，Linux / macOS 按可执行权限位查找，优先与项目同名）；支持显式路径和 `<BuildType>` 占位符 |
| `qtDir` | Qt 根目录 | `auto` | 工程引用 Qt 时才自动探测本机 Qt 套件（支持 Windows Qt 套件，以及 macOS / Linux 的 Qt 安装与 Homebrew 前缀；或沿用缓存）；填 `-` 强制完全不传 Qt；也可指定 Qt 套件目录 |
| `extraArgs` | 额外 CMake 参数 | 留空 | 追加给 `cmake` 配置命令的额外参数 |
| `pwshPath` | PowerShell 7 路径（Windows） | 留空 | **仅 Windows 使用**：`pwsh.exe` 的路径；留空则在 `PATH` 中查找 `pwsh`。Linux / macOS 使用系统自带 `sh`，不读取此项 |

## 运行环境与外部工具依赖

- Winc `>= 0.4.0`，支持 Windows / macOS / Linux。
- 构建脚本运行器：
  - **Windows**：PowerShell 7（`pwsh.exe`）在 `PATH` 中。未安装时插件页与命令执行前会提示并给出安装链接；也可在设置 `pwshPath` 中指出 `pwsh.exe` 的实际路径。
  - **Linux / macOS**：系统自带的 POSIX `sh`（`/bin/sh`），无需额外安装；**不需要 pwsh，也不需要 Python**。
- CMake：`cmake` 在 `PATH` 中；Windows 还可使用 Visual Studio 自带 CMake 或 `C:\Qt\Tools\CMake_64\bin\cmake.exe`；macOS 还会查找 `/opt/homebrew/bin/cmake`、`/usr/local/bin/cmake`、`/Applications/CMake.app/Contents/bin/cmake`。
- 与所选编译器匹配的工具链：
  - **Windows**：`msvc` 需 Visual Studio C++ 桌面开发工作负载（`vcvars64.bat` / MSBuild）；`clang-cl` 需 LLVM 或 VS Clang 组件；`clang` 需 LLVM 的 `clang.exe` / `clang++.exe`（在 PATH 中或 VS 自带 LLVM）；`gcc` 需 MinGW-w64。
  - **Linux**：`gcc` 需 GCC（`gcc` / `g++`，如 `build-essential`）；`clang` 需 Clang（`clang` / `clang++`）。
  - **macOS**：`clang` 使用 Xcode 命令行工具自带的 Apple Clang（`xcode-select --install`）；`gcc` 使用 Homebrew GCC（`gcc-*` / `g++-*`）。`/usr/bin/gcc`、`/usr/bin/g++` 实际是 Clang 别名，会按 Clang 识别。
- 生成器工具：
  - `Ninja` / `Ninja Multi-Config`：`ninja` 在 `PATH` 中（Windows 也可用 VS / Qt 自带 Ninja）；Linux / macOS 上没有 Ninja 时 `auto` 会退回 `Unix Makefiles`。
  - `Unix Makefiles`：需要 `make`（Linux 由 `build-essential` 提供，macOS 由命令行工具提供）。
  - `Xcode`（仅 macOS）：需要完整安装 Xcode（`xcodebuild`）。
  - 仅 Windows 可用的生成器：`Visual Studio ...`、`NMake Makefiles`、`MinGW Makefiles`。

## 权限与数据说明

- 权限声明：只申请运行本插件构建脚本所需的最小 `process` 权限，不申请宽泛的 `"process"`：
  - `{"kind": "process", "command": "pwsh", "args": ["-NoProfile", "-ExecutionPolicy", "Bypass", "-File", "${plugin:dir}/scripts/cmake-build.ps1"]}`：Windows 上仅允许按这组固定参数启动插件自带的 PowerShell 脚本（`pwsh` 按规则匹配 `pwsh.exe`），不能用于其它 `pwsh` 调用。
  - `{"kind": "process", "command": "sh", "args": ["${plugin:dir}/scripts/cmake-build.sh"]}`：Linux / macOS 上仅允许以插件目录内 `scripts/cmake-build.sh` 为首个参数启动 `sh`，不能用于其它 `sh` 调用。
  - Winc 只直接启动上述入口进程；脚本里的 `cmake`、编译器和生成的程序都作为它的子进程运行。
- **首次安装或权限声明变更后的授权提示**：Winc 对新增/变更的权限默认不自动授予，会显示黄色权限确认通知。在你点「允许」之前，Winc 会暂时跳过注册需要该权限的插件命令，因此执行按钮暂时不能运行，「设置 → 插件」详情页也可能显示按钮目标警告——这是 Winc 的正常安全机制，不是插件故障。授权方式二选一：
  1. 点击黄色权限通知上的 **「允许」**；或
  2. 打开 **设置 → 插件 → CMake 构建调试栏**，在权限区域打开 `pwsh`（Windows）/ `sh`（Linux、macOS）进程权限开关。
- 授权一次后所有执行按钮立即恢复正常，重启不再提示。「配置」按钮使用内置 `settings` 动作，不需要任何进程权限。
- 脚本只读本地 `CMakeLists.txt` 与 `CMakeCache.txt`，调用本地 CMake / 编译工具，并在「结束 / 构建运行」时启动或结束本工程构建产物。Linux / macOS 上按可执行权限位（而非 `.exe` 后缀）识别产物，「结束」只结束可执行文件路径位于当前构建目录内、或恰好等于解析后目标程序路径的进程（覆盖 `runExe` 指向构建目录外的情况，如 `bin/App.exe`）。
- 插件本身**不发起网络请求、不上传任何数据**；配置由 Winc 本地存储，脚本不写私有配置缓存文件。项目自身 CMake 配置如需拉取依赖，网络行为取决于你的 CMakeLists 配置。
