# CMake Build Bar

[中文文档](README.zh-CN.md)

General-purpose CMake build and run toolbar plugin for [Winc](https://winc.si) (`jfly-tk.cmake-build-bar`), built as a pure **declarative** plugin (`type: declarative`) with native plugin settings and integrated-terminal commands. Supports Windows, macOS and Linux and works with any CMake project (MSVC, Clang-CL, GCC, Clang; Qt optional, never required).

- **Windows**: runs `scripts/cmake-build.ps1` with PowerShell 7 (`pwsh.exe`).
- **Linux / macOS**: runs `scripts/cmake-build.sh` (POSIX `sh`) with the system's built-in `sh` — **no PowerShell / pwsh required**, and no Python either.

Every command passes Winc's detected host platform to the script as the environment variable `CMAKE_BAR_HOST_OS: "${host:os}"`; scripts prefer that value and fall back to the built-in detection (`uname -s` / PowerShell automatic variables) when run manually outside Winc. Both scripts implement the same detection and build logic and print the same messages; the right one is chosen by platform.

## Toolbar buttons

The plugin contributes **4 buttons** on the plugin toolbar and only appears when `CMakeLists.txt` exists at the project root (`when.projectFiles`):

| Button | Icon | Action |
| --- | --- | --- |
| 结束 | stop | Stops running executable(s) whose image path is inside the current build directory (matching the build directory / configured `runExe`), or whose path exactly equals the resolved program (`runExe` may point outside the build directory). Other same-name processes are left running. |
| 构建运行 | run | Stops old target processes, configures (if needed), builds, and launches the executable. Compiler errors/warnings are matched into Winc's Problems panel. |
| 清理 | clean | Runs `cmake --build <buildDir> --target clean`. |
| 配置 | configure | Opens Winc's native Settings window (`settings` command), where plugin settings are listed. |

Clicking an action button runs **immediately without input dialogs** and streams output live in Winc's integrated terminal. Additional commands (`仅构建`, `运行`, `重新配置`) are available from the Command Palette.

## Settings (插件设置)

Parameters are declared with `contributes.settings` and edited in **Settings → Plugins → CMake 构建调试栏** (click the toolbar **配置** button to open Settings, then select the plugin in the sidebar). Settings persist across restarts, always display their saved values when reopened, and can be overridden per project with Winc's per-project setting mode.

| Setting key | Title | Default | Description |
| --- | --- | --- | --- |
| `buildType` | 构建类型 | `RelWithDebInfo` | `Debug`, `RelWithDebInfo`, `Release`, or `MinSizeRel`. |
| `generator` | 生成器 | `auto` | CMake generator (e.g. `Ninja`, `Ninja Multi-Config`, `Unix Makefiles`, `Xcode`, `Visual Studio 17 2022`). `auto` reuses the cached generator; on a new build directory it prefers Ninja, then (Windows) Visual Studio / NMake or (Linux/macOS) Unix Makefiles. |
| `compiler` | 编译器 | `auto` | `auto`, `msvc`, `clang-cl`, `gcc`, or `clang`. `msvc` and `clang-cl` are Windows-only. `auto` reuses the cached compiler, including plain `clang` / `clang++`; otherwise it picks MSVC / Clang-CL / GCC / Clang on Windows, GCC then Clang on Linux, and Clang then GCC on macOS. |
| `toolchainFile` | 工具链文件 | `""` | Optional `CMAKE_TOOLCHAIN_FILE` path; empty reuses cache value if present. |
| `buildDir` | 构建目录 | `auto` | `auto` scores existing build directories (`build`, `build/*`, `out/build/*`, etc.) by matching generator/compiler, or falls back to `<root>/build`. |
| `target` | 构建目标 | `all` | `all` builds everything; a specific target name also guides executable lookup for Run/Stop. |
| `runExe` | 运行可执行文件 | `auto` | `auto` finds the target/project executable in the build directory; supports explicit relative/absolute path and `<BuildType>` placeholder. |
| `qtDir` | Qt 根目录 | `auto` | `auto` detects Qt only if the project references Qt (Windows Qt kits, Linux/macOS Qt installs and Homebrew prefixes); `-` disables Qt detection entirely; or provide a Qt kit directory. |
| `extraArgs` | 额外 CMake 参数 | `""` | Extra flags appended to `cmake -S ... -B ...` configure command. |
| `pwshPath` | PowerShell 7 路径（Windows） | `""` | **Windows only**: path to `pwsh.exe`; empty looks up `pwsh` in `PATH`. Linux/macOS use the system `sh` and ignore this setting. |

## Requirements and external tools

- Winc `>= 0.4.0` on Windows, macOS or Linux.
- Script runtime:
  - **Windows**: PowerShell 7 (`pwsh.exe`) in `PATH`. When it is missing, the plugin page and the pre-run notice point to the install page; you can also set `pwshPath` to the `pwsh.exe` location.
  - **Linux / macOS**: the system's POSIX `sh` (`/bin/sh`) — nothing extra to install. **No pwsh and no Python required.**
- CMake: `cmake` in `PATH`; on Windows also Visual Studio bundled CMake or `C:\Qt\Tools\CMake_64\bin\cmake.exe`; on macOS also `/opt/homebrew/bin/cmake`, `/usr/local/bin/cmake` or `/Applications/CMake.app/Contents/bin/cmake`.
- A compiler toolchain matching your settings:
  - **Windows**: Visual Studio C++ desktop workload (`vcvars64.bat` / MSBuild) for `msvc`, LLVM or Visual Studio `clang-cl.exe` for `clang-cl`, LLVM `clang.exe` / `clang++.exe` for `clang`, or MinGW-w64 (`gcc.exe` / `g++.exe`) for `gcc`.
  - **Linux**: GCC (`gcc` / `g++`, e.g. `build-essential`) for `gcc`, or Clang (`clang` / `clang++`) for `clang`.
  - **macOS**: Apple Clang from Xcode Command Line Tools (`xcode-select --install`) for `clang`; Homebrew GCC (`gcc-*` / `g++-*`) for `gcc`. The `/usr/bin/gcc` / `/usr/bin/g++` shims are recognized as Clang.
- Generators:
  - `Ninja` / `Ninja Multi-Config`: `ninja` in `PATH` (on Windows also bundled with Visual Studio/Qt). When Ninja is not installed, `auto` falls back to `Unix Makefiles` on Linux/macOS.
  - `Unix Makefiles`: `make` (`build-essential` on Linux, Command Line Tools on macOS).
  - `Xcode` (macOS only): full Xcode (`xcodebuild`).
  - Windows-only generators: `Visual Studio ...`, `NMake Makefiles`, `MinGW Makefiles`.

## Permissions and data behavior

- Declared permissions: only the narrow `process` permissions needed to launch the plugin's build script entry points, never blanket `process`:
  - `{"kind": "process", "command": "pwsh", "args": ["-NoProfile", "-ExecutionPolicy", "Bypass", "-File", "${plugin:dir}/scripts/cmake-build.ps1"]}` — on Windows, allows `pwsh.exe` only with those exact leading arguments for the plugin's own PowerShell script (`pwsh` covers `pwsh.exe` on Windows); other `pwsh` invocations are not covered.
  - `{"kind": "process", "command": "sh", "args": ["${plugin:dir}/scripts/cmake-build.sh"]}` — on Linux/macOS, allows `sh` only when its first argument is the plugin's own `scripts/cmake-build.sh`; other `sh` invocations are not covered.
  - Winc launches only these entry processes; `cmake`, build tools and the built executable run as their child processes.
- **First install / permission change prompt**: Winc holds newly declared or changed permissions as *pending* and shows a yellow permission notice. Until you approve it, Winc skips registering the plugin commands that need the permission, so the execution buttons cannot run yet and Settings → Plugins may list button-target warnings for them (this is Winc's normal permission mechanism, not a plugin fault). To grant it:
  1. Click **Allow (允许)** on the yellow permission notification, **or**
  2. Open **Settings → Plugins → CMake Build Bar (CMake 构建调试栏)** and turn on the `pwsh` (Windows) / `sh` (Linux, macOS) process permission toggle.
- After granting once, all execution buttons work immediately and no prompt appears again on restart. The **配置** button uses Winc's built-in `settings` action and needs no process permission.
- The scripts read local `CMakeLists.txt` and `CMakeCache.txt`, invoke local CMake / build tools, and start or stop the built executable for the Run/Stop buttons. On Linux/macOS executables are located by the executable permission bit (not a `.exe` suffix); Stop only ends processes whose executable path lies inside the current build directory or exactly matches the resolved program path (covering `runExe` pointing outside the build directory, e.g. `bin/App.exe`).
- The plugin itself makes **no network requests and uploads no data**. Winc stores plugin settings locally. Normal CMake/build operations may download dependencies or access files according to your project's CMake configuration.
