# CMake Build Bar (`jfly-tk.cmake-build-bar`)

通用 CMake 工具栏插件（Winc 声明式插件，平台：Windows）。面向任意含 `CMakeLists.txt` 的 CMake 项目，在工具栏提供 **结束运行 / 运行 / 清理 / 重新配置 / 构建** 五个按钮，支持 Debug、生成器、编译器与工具链文件选择，并内置自动检测。

- 中文说明：见 [README.zh-CN.md](README.zh-CN.md)
- 版本：`0.0.1` · 许可证：MIT · 最低 Winc 版本：`>=0.4.0`

## 外部依赖

- **PowerShell 7（`pwsh.exe`）**：脚本通过 `#requires -Version 7.0` 运行。插件清单已声明顶层 `requires`，Winc 在运行命令前会自动检测 `pwsh.exe` 是否在 `PATH` 中；缺失时会弹出提示并附带官方安装文档链接。
- **CMake**：优先取 `PATH` 中的 `cmake`，找不到时自动查找 Visual Studio（含 Build Tools）和 Qt 自带 CMake；不强制要求把 CMake 加入 `PATH`。
- **编译环境**：
  - `msvc`（默认）：自动通过 `vswhere` 定位 Visual Studio / Build Tools 并调用 `vcvars64.bat`。
  - `clang-cl`：自动查找 PATH 或 Visual Studio 的 `VC\Tools\Llvm\x64\bin\clang-cl.exe`（仍需 LLVM/Clang 工具组件已安装）。
  - `gcc`：查找 PATH 或 `C:\Qt\Tools\mingw*\bin` 下的 MinGW-w64。

## 工具栏按钮

| 按钮 | 命令 ID | 作用 | 是否弹出参数表单 |
|---|---|---|---|
| 结束运行 | `stop` | 按目标 exe 完整路径匹配并结束进程（exe 已被清理时按名称兜底） | 否，立即执行 |
| 运行 | `run` | 自动定位可执行文件并在其所在目录启动（不自动重编） | 是，仅 `buildType` 一项 |
| 清理 | `clean` | `cmake --build <dir> --config <type> --target clean` | 是，仅 `buildType` 一项 |
| 重新配置 | `configure` | 清理当前构建目录的 CMake 缓存/生成文件后重新执行 CMake 配置 | 是，一次列出 4 项字段 |
| 构建 | `build` | 自动检测并配置（必要时重配）后执行 `cmake --build --parallel` | 是，一次列出 4 项字段 |

> **关于输入表单的行为**：点击 `构建` / `重新配置` 时，Winc **只弹出一个模态表单对话框**，在同一张表单里一次展示「构建类型、生成器、编译器、工具链文件」4 个字段（不是连续弹 4 个窗口）。字段初始值分别为 `RelWithDebInfo`、`auto`（自动检测）、`auto`（自动检测）和留空；点击「运行」提交，点击「取消」直接中止、不执行任何操作。由于 4 个字段均设为 `remember: false`，插件不会记忆上次选择、每次点击都按上述初始值展示，表单底部也不显示「记住选择」勾选框。

所有命令都带有 `"when": { "projectFiles": ["CMakeLists.txt"] }`，只在当前打开的项目根目录包含 `CMakeLists.txt` 时显示。

## 参数与选项

### 表单输入（`inputs`）

- **`buildType`（构建类型）**：`Debug`（调试）/ `RelWithDebInfo`（默认）/ `Release` / `MinSizeRel`。单配置生成器（Ninja、NMake、MinGW Makefiles）传 `-DCMAKE_BUILD_TYPE=`，多配置生成器（Visual Studio、Ninja Multi-Config）传 `--config`。
- **`generator`（生成器）**：`auto`（默认）、`Ninja`、`Ninja Multi-Config`、`Visual Studio 18 2026`、`Visual Studio 17 2022`、`Visual Studio 16 2019`、`NMake Makefiles`、`MinGW Makefiles`。
- **`compiler`（编译器）**：`auto`（默认）、`msvc`、`clang-cl`、`gcc`。Visual Studio 与 NMake 生成器固定搭配 MSVC，若组合不兼容会提前给出中文提示而不会盲目编译。
- **`toolchainFile`（工具链文件，可选）**：`file` 类型字段（路径输入框 + 浏览按钮），留空表示不指定或自动沿用已有 CMake 缓存中的 `CMAKE_TOOLCHAIN_FILE`；非空相对路径会被 Winc 解析为基于项目根目录的绝对路径，并传入 `-DCMAKE_TOOLCHAIN_FILE=`。

### 插件设置（`settings`）

在 Winc 的「设置 → 插件」中修改。Winc 支持将设置仅对当前项目生效（按项目单独保存），因此可以保持全局默认留空自动检测，只为特定仓库覆盖 `target` 或 `qtDir` 等设置。

| 键 | 默认值 | 说明 |
|---|---|---|
| `buildDir` | `""`（自动） | 留空或 `auto` 自动选择/创建构建目录；也可填相对项目根目录的路径（如 `build/debug`）或绝对路径 |
| `target` | `""`（全部目标） | 指定 `cmake --build --target` 目标名；留空、`-`、`all` 均表示构建全部目标 |
| `runExe` | `""`（自动探测） | 指定运行/结束时使用的可执行文件路径（绝对路径，或相对构建目录/项目根目录路径，支持 `<BuildType>` 占位） |
| `qtDir` | `"auto"` | 自动沿用缓存或检测 Qt 套件；填 `-` 则不向 CMake 传 Qt 路径；也可显式指定如 `C:/Qt/5.15.2/msvc2019_64` |
| `extraArgs` | `""` | 追加到 CMake 配置命令末尾的额外参数，按空白分隔（如 `-DCMAKE_RUNTIME_OUTPUT_DIRECTORY=bin`） |

## 自动检测规则

### 1. 构建目录（`buildDir = ""` / `auto`）

- 在项目根目录下按深度有限搜索 `CMakeCache.txt`（跳过 `.git`、`build` 内部的深层依赖子目录等噪声位置，同时覆盖 `build`、`out/build`、`cmake-build-*` 等常见布局）。
- 按「本次选择的生成器、编译器家族、工具链文件」匹配程度给候选缓存打分，优先复用已有构建目录；同等匹配下优先选择最近构建过的目录。
- 若没有可复用的缓存，默认新建并使用项目根目录下的 `build/`。
- 若选择的生成器、编译器家族或工具链文件与已有缓存不一致，插件会先删除该构建目录中的 `CMakeCache.txt`、`CMakeFiles`、生成器构建文件（`build.ninja`、`.sln`/`.vcxproj`、Makefile 等），再重新配置，避免 CMake 缓存冲突报错。
- **安全保护**：拒绝把项目根目录本身或磁盘根目录当作构建目录；不会删除根目录之外的任意路径。

### 2. 生成器与编译器（`generator = auto`、`compiler = auto`）

- `generator = auto`：若构建目录已有缓存且缓存生成器与本次显式选择的编译器兼容，直接沿用缓存生成器；否则新目录优先 `Ninja`（自动从 PATH、VS、Qt 查找 `ninja.exe`），无 Ninja 时选本机已安装最新版本的 Visual Studio 生成器（找不到对应 VS 版本时提前中文报错）。
- `compiler = auto`：优先沿用缓存中的编译器家族，但会先校验它与最终生成器的兼容性；无缓存时优先 `msvc`（自动加载 `vcvars64.bat`），无 MSVC 环境时回退 `clang-cl` / `gcc`。

### 3. Qt 与运行程序定位

- **Qt（`qtDir = "auto"`）**：优先复用构建缓存中已配置的 Qt 路径（如 `CMAKE_PREFIX_PATH` / `Qt5_DIR`）；若工程引用 Qt 且未配置过，则从 `PATH` 中的 `qmake` 或 `C:\Qt` 下寻找与当前编译器匹配的套件。若工程未用 Qt 或找不到对应套件，不传 Qt 参数。
- **运行 / 结束（`runExe` 留空时）**：若设置了 `target`，按 `<target>.exe` 在常见输出目录（`<BuildDir>/<Config>`、`bin`、`bin/<Config>`、构建根目录）及递归子目录查找；未设 `target` 时自动排除安装/卸载/CMake 辅助工具，优先与项目目录同名、且匹配当前 `BuildType` 目录的最新 exe。停止进程时严格按 exe 完整路径比对，避免误杀其它同名进程。

## 错误诊断与后台输出

- `build`、`configure`、`clean` 命令以 `"in": "background"` 在 Winc 输出面板中运行，并挂载 `"problemPattern": "build"`。
- 命名匹配器 `build` 同时包含内置 `winc:gcc`（GCC / Clang 风格）、MSVC 输出格式（含 MSBuild `1>` 项目前缀、`fatal error` / `warning` 及错误码、`.vcxproj` 尾缀剥离）与 CMake 的 `CMake Error at <file>:<line> (...)` 格式。
- 编译错误与警告会自动收集到 Winc 的「问题（Problems）」面板并在编辑器对应行内联标记，点击可跳转源码。构建过程的实时输出显示在 Winc 的「输出（Output）」面板中；由于后台模式不打开交互式终端，运行期间无法向进程标准输入手动键入内容（本插件本身也不需要交互输入）。

## 安装与使用

### 从 Winc 插件市场安装（收录后）

在 Winc 插件页面搜索 `jfly-tk.cmake-build-bar` 安装。安装后打开任意根目录含 `CMakeLists.txt` 的项目即可看到工具栏按钮。首次执行插件命令时，Winc 会请求 `process`（运行外部进程）权限授权，请允许。

### 本地开发 / 侧载安装

1. 安装 PowerShell 7（确保 `pwsh.exe` 在 `PATH`）。
2. 方式 A（开发目录挂载）：在 Winc 配置文件 `config.json` 的 `plugins.dev` 数组中加入本插件目录绝对路径（`plugins/<dir>`，包含 `plugin.json`），并确保 `plugins.active` 中该路径为 `true`，然后重载 Winc 窗口。
3. 方式 B（打包 zip 安装）：运行 `winc plugin pack <插件目录> -o cmake-build-bar-0.0.1.zip`，然后在 Winc 插件页导入该 zip（打包内容包含 `plugin.json`、`LICENSE`、README 文档及 `scripts/cmake-build.ps1`）。

## 手工调试脚本

脚本位置：`scripts/cmake-build.ps1`，可脱离 Winc 直接调用（支持 `-DryRun` 只解析并打印将执行的 CMake 命令而不修改文件）：

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File scripts/cmake-build.ps1 `
  -Action build -ProjectRoot "D:\path\to\project" `
  -BuildType Debug -Generator Ninja -Compiler msvc

# 只查看自动检测结果，不执行配置或编译
pwsh -NoProfile -ExecutionPolicy Bypass -File scripts/cmake-build.ps1 `
  -Action build -ProjectRoot "D:\path\to\project" -DryRun
```

其他参数：`-ToolchainFile`、`-BuildDir`、`-TargetName`、`-RunExe`、`-QtDir`、`-ExtraArgs`。也可以通过环境变量 `CMAKE_BAR_*` 传入。

## 常见问题

- **提示找不到 `pwsh.exe`**：需要安装 PowerShell 7（Windows 自带的 `powershell.exe` 5.1 不满足 `#requires -Version 7.0`），安装后重开 Winc。
- **切换 Debug / Release 后不需要清缓存吗？** 单配置生成器（如 Ninja）只需改 `CMAKE_BUILD_TYPE` 参数即可原地切换；生成器、编译器家族或工具链文件变化时插件会自动清 CMake 缓存重配。
- **点击构建没有反应 / 权限弹窗未点允许**：检查 Winc 是否授予了该插件 `process` 权限；或确认 `pwsh.exe` 是否已在 PATH。
