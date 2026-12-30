# CMake Build Bar

通用 CMake 构建与运行工具栏（声明式 Winc 插件，Windows 平台），面向任意根目录包含 `CMakeLists.txt` 的 CMake 工程，不绑定特定项目、语言目标或 Qt 版本。

[中文文档](README.zh-CN.md) · License: MIT · Requires Winc >= 0.4.0

## Features

- **Five toolbar buttons**: Stop (`结束运行`), Run (`运行`), Clean (`清理`), Reconfigure (`重新配置`), and Build (`构建`). Buttons only appear when `CMakeLists.txt` exists at the project root.
- **Build type selection**: `Debug`, `RelWithDebInfo` (initial selection), `Release`, `MinSizeRel` — passed via `-DCMAKE_BUILD_TYPE` for single-config generators and `--config` for multi-config generators.
- **Generator selection**: `auto` (default), Ninja, Ninja Multi-Config, Visual Studio 18 2026 / 17 2022 / 16 2019 (MSBuild), NMake Makefiles, MinGW Makefiles.
- **Compiler selection**: `auto` (default), `msvc` (auto-imports `vcvars64.bat` via `vswhere` lookup), `clang-cl` (LLVM for MSVC, auto-loads MSVC environment), `gcc` (MinGW-w64). Incompatible generator/compiler combinations are rejected up front with clear Chinese error messages instead of failing mid-build.
- **Toolchain file support**: Optional `CMAKE_TOOLCHAIN_FILE` field with a file picker; empty value reuses any toolchain file already recorded in the build cache.
- **Full auto-detection**:
  - *Build directory*: reuses an existing build folder (such as `build`, `out/build/...`, etc.) whose `CMakeCache.txt` matches your chosen generator/compiler/toolchain, and creates `build/` otherwise. Refuses to use the project root itself as a build directory.
  - *Cache mismatch handling*: when generator, compiler family, or toolchain file changes, stale CMake cache and generated build-system files are removed automatically before reconfiguring.
  - *Generator/compiler defaults*: `auto` reuses compatible cache entries first; for fresh folders it prefers Ninja, then an installed Visual Studio generator. MSVC auto-activation uses `vswhere` and sets `$env:TrackFileAccess='false'` to avoid MSBuild tracker hangs.
  - *Qt*: `qtDir` defaults to `auto` — reuses cached Qt paths or discovers a matching kit (e.g. under `C:\Qt`) when the project uses Qt. Set `-` to omit Qt hints.
  - *Run/Stop executable lookup*: finds the built `.exe` by target name or by scoring candidates (matching config subfolder, project name, newest timestamp), excluding CMake helper tools. `stop` matches processes by full executable path to avoid killing unrelated processes with the same name.
- **Problems integration**: Build, reconfigure, and clean run in Winc's background output panel (`"in": "background"`) with `problemPatterns` covering GCC/Clang (`winc:gcc`), MSVC (`file(line,col): error/warning ...`, including MSBuild `1>` prefixes and trailing `[...vcxproj]` groups), and CMake error headers (`CMake Error at file:line (...)`). Diagnostics show up in the Problems panel and inline in the editor.

## External dependency: PowerShell 7

The helper script (`scripts/cmake-build.ps1`) requires **PowerShell 7** (`pwsh.exe`, declared via `#requires -Version 7.0`). The manifest declares `requires` for `pwsh.exe`, so Winc checks `PATH` before running commands and offers a direct link to Microsoft's installation guide if PowerShell 7 is missing.

CMake itself does not have to be on `PATH`: the script locates it via `PATH`, Visual Studio's bundled CMake, or Qt's CMake.

## How the input form works

Clicking **构建 (Build)** or **重新配置 (Reconfigure)** opens **one modal form dialog** showing four fields at once — Build Type, Generator, Compiler, and Toolchain File (it is **not** a sequence of four pop-ups). All four fields have `remember: false`, so every invocation shows their initial values (`RelWithDebInfo`, `auto`, `auto`, empty) rather than remembering your previous answer. Click **运行 (Run)** in the form to confirm or **取消 (Cancel)** to abort without running anything. **运行 (Run)** and **清理 (Clean)** show the same single form with just the Build Type field; **结束运行 (Stop)** runs immediately with no form.

## Settings

All settings are global by default and can also be set **per project** in Winc's settings UI (per-project override switch in the plugin settings page), which is handy when a particular repository needs a fixed `target` or `qtDir` while everything else stays automatic.

| Setting key | Default | Description |
|---|---|---|
| `buildDir` | `""` | Empty or `auto` for auto-detection; otherwise a path relative to the project root (e.g. `build/debug`) or an absolute path. |
| `target` | `""` | Target passed to `cmake --build --target`. Empty, `-`, or `all` builds all targets. |
| `runExe` | `""` | Explicit executable path for Run/Stop (absolute, or relative to the build directory / project root; `<BuildType>` placeholder supported). Empty = auto-detect. |
| `qtDir` | `"auto"` | `auto` reuses cached or auto-detected Qt; `-` disables Qt hints; or provide an explicit Qt prefix path such as `C:/Qt/5.15.2/msvc2019_64`. |
| `extraArgs` | `""` | Extra arguments appended to the CMake configure command (whitespace-separated), e.g. `-DCMAKE_RUNTIME_OUTPUT_DIRECTORY=bin`. |

## Installation

### From the Winc plugin registry

Once published to the registry, search for `jfly-tk.cmake-build-bar` in Winc's plugin store and click Install. Grant the `process` permission when prompted on first run, and ensure PowerShell 7 (`pwsh.exe`) is installed and on `PATH`.

### Development mode (local folder)

Add this plugin's absolute folder path to `plugins.dev` and `plugins.active` (set value to `true`) in Winc's `config.json`, then reload the Winc window (Developer: Reload Window).

### Sideload ZIP

```powershell
winc plugin pack <path-to-plugin-dir> -o jfly-tk.cmake-build-bar-0.0.1.zip
```

`winc plugin pack` validates the manifest and bundles `plugin.json`, `LICENSE`, README files, and `scripts/cmake-build.ps1`. Import the resulting zip from Winc's plugin page.

## Running the script manually

You can also invoke `scripts/cmake-build.ps1` directly from a terminal:

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File scripts/cmake-build.ps1 `
  -Action build -ProjectRoot "D:\path\to\project" `
  -BuildType Debug -Generator auto -Compiler auto

# Dry run: resolve everything and print the CMake commands without touching files
pwsh -NoProfile -ExecutionPolicy Bypass -File scripts/cmake-build.ps1 `
  -Action build -ProjectRoot "D:\path\to\project" -DryRun
```

Parameters: `-Action` (`build`, `configure`, `clean`, `run`, `stop`), `-ProjectRoot`, `-BuildType`, `-Generator`, `-Compiler`, `-ToolchainFile`, `-BuildDir`, `-TargetName`, `-RunExe`, `-QtDir`, `-ExtraArgs`, and `-DryRun`. Environment variables prefixed with `CMAKE_BAR_` (`CMAKE_BAR_ACTION`, `CMAKE_BAR_BUILD_TYPE`, etc.) are also honored.
