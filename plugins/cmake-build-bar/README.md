# CMake Build Bar

[中文文档](README.zh-CN.md)

General-purpose CMake build and run toolbar plugin for [Winc](https://winc.si) (`jfly-tk.cmake-build-bar`), built as a pure **declarative** plugin (`type: declarative`) with native plugin settings and integrated-terminal commands. Supports Windows and works with any CMake project (MSVC, Clang-CL, GCC/MinGW; Qt optional, never required).

## Toolbar buttons

The plugin contributes **4 buttons** on the plugin toolbar and only appears when `CMakeLists.txt` exists at the project root (`when.projectFiles`):

| Button | Icon | Action |
| --- | --- | --- |
| 结束 | stop | Stops running executable(s) whose image path is inside the current build directory (matching the build directory / configured `runExe`). Same-name processes outside the build directory are left running. |
| 构建运行 | run | Stops old target processes, configures (if needed), builds, and launches the executable. Compiler errors/warnings are matched into Winc's Problems panel. |
| 清理 | clean | Runs `cmake --build <buildDir> --target clean`. |
| 配置 | configure | Opens Winc's native Settings window (`settings` command), where plugin settings are listed. |

Clicking an action button runs **immediately without input dialogs** and streams output live in Winc's integrated terminal. Additional commands (`仅构建`, `运行`, `重新配置`) are available from the Command Palette.

## Settings (插件设置)

Parameters are declared with `contributes.settings` and edited in **Settings → Plugins → CMake 构建调试栏** (click the toolbar **配置** button to open Settings, then select the plugin in the sidebar). Settings persist across restarts, always display their saved values when reopened, and can be overridden per project with Winc's per-project setting mode.

| Setting key | Title | Default | Description |
| --- | --- | --- | --- |
| `buildType` | 构建类型 | `RelWithDebInfo` | `Debug`, `RelWithDebInfo`, `Release`, or `MinSizeRel`. |
| `generator` | 生成器 | `auto` | CMake generator (e.g. `Ninja`, `Ninja Multi-Config`, `Visual Studio 17 2022`). `auto` reuses existing cache or picks Ninja / VS automatically. |
| `compiler` | 编译器 | `auto` | `auto`, `msvc`, `clang-cl`, `gcc`, or `clang`. `auto` reuses the cached compiler, including plain `clang` / `clang++`. |
| `toolchainFile` | 工具链文件 | `""` | Optional `CMAKE_TOOLCHAIN_FILE` path; empty reuses cache value if present. |
| `buildDir` | 构建目录 | `auto` | `auto` scores existing build directories (`build`, `build/*`, `out/build/*`, etc.) by matching generator/compiler, or falls back to `<root>/build`. |
| `target` | 构建目标 | `all` | `all` builds everything; a specific target name also guides executable lookup for Run/Stop. |
| `runExe` | 运行可执行文件 | `auto` | `auto` finds the target/project executable in the build directory; supports explicit relative/absolute path and `<BuildType>` placeholder. |
| `qtDir` | Qt 根目录 | `auto` | `auto` detects Qt only if the project references Qt; `-` disables Qt detection entirely; or provide a Qt kit directory. |
| `extraArgs` | 额外 CMake 参数 | `""` | Extra flags appended to `cmake -S ... -B ...` configure command. |

## Requirements and external tools

- Windows, Winc `>= 0.4.0`.
- PowerShell 7 (`pwsh.exe` available in `PATH`). **Python is not required.**
- CMake (`cmake.exe` in `PATH`, Visual Studio bundled CMake, or `C:\Qt\Tools\CMake_64\bin\cmake.exe`).
- Toolchain matching your settings: Visual Studio C++ desktop workload (`vcvars64.bat` / MSBuild) for `msvc`, LLVM/Visual Studio `clang-cl` for `clang-cl`, LLVM `clang.exe` / `clang++.exe` for `clang`, or MinGW-w64 for `gcc`. Ninja (`ninja.exe` in `PATH` or bundled with VS/Qt) is used for Ninja generators.

## Permissions and data behavior

- Declared permission: `process` limited to launching `pwsh.exe` (`{"kind": "process", "command": "pwsh.exe"}`), not blanket `process`. Only this PowerShell process is launched by Winc; child tools (`cmake`, build tools, the built executable) run as its child processes.
- **First install / permission change prompt**: Winc holds newly declared or changed permissions as *pending* and shows a yellow permission notice. Until you approve it, Winc skips registering the plugin's `pwsh.exe` commands, so the execution buttons cannot run yet and Settings → Plugins may list button-target warnings for them (this is Winc's normal permission mechanism, not a plugin fault). To grant it:
  1. Click **Allow (允许)** on the yellow permission notification, **or**
  2. Open **Settings → Plugins → CMake Build Bar (CMake 构建调试栏)** and turn on the `pwsh.exe` process permission toggle.
- After granting once, all execution buttons work immediately and no prompt appears again on restart. The **配置** button uses Winc's built-in `settings` action and needs no process permission.
- The script reads local `CMakeLists.txt` and `CMakeCache.txt`, invokes local CMake / build tools, and starts or stops the built executable for the Run/Stop buttons.
- The plugin itself makes **no network requests and uploads no data**. Winc stores plugin settings locally. Normal CMake/build operations may download dependencies or access files according to your project's CMake configuration.
