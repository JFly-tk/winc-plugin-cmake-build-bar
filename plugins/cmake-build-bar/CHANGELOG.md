# Changelog

## 0.0.3

- Added **Linux and macOS** support. `plugin.json` now declares `platforms: ["windows", "macos", "linux"]`. Windows keeps PowerShell 7 (`scripts/cmake-build.ps1`, launched as `pwsh.exe`), while Linux and macOS run a dedicated POSIX sh script (`scripts/cmake-build.sh`, launched as `sh <plugin>/scripts/cmake-build.sh`) with the system-provided `sh` — **pwsh is no longer required on other platforms**.
- Added a new POSIX sh script `scripts/cmake-build.sh` implementing the same behavior as the Windows script on Linux / macOS:
  - Automatic build directory scoring among existing `CMakeCache.txt` candidates, generator / compiler auto selection with cache reuse (Linux prefers GCC then Clang; macOS prefers Apple Clang, and the `/usr/bin/gcc` shim is recognized as Clang), toolchain file reuse, and Qt kit / prefix detection (`~/Qt`, `/opt/Qt`, Homebrew `qt` prefixes; `gcc_64` / `clang_64` kits).
  - Generator / compiler compatibility checks: Unix only allows `gcc` / `clang` with `Ninja`, `Ninja Multi-Config` or `Unix Makefiles` (and `Xcode` on macOS, which requires `xcodebuild`); `msvc` / `clang-cl` and Visual Studio / NMake / MinGW generators are rejected with clear messages.
  - Executable discovery by the executable permission bit (excluding shared libraries, `*.dylib`, `*.so*`, `CMakeFiles`, helper tools), preferring a binary named after the project, then the newest build under the selected build type.
  - `结束` / `构建运行` resolve process paths (via `/proc/<pid>/exe` on Linux and `ps -o comm=` on macOS) and only stop processes whose executable path is inside the current build directory **or exactly equals the resolved program path** — the latter covers `runExe` pointing outside the build directory (e.g. `bin/App.exe` in the project), which Run can start but Stop used to skip, leaving the file locked during linking (review follow-up on winc-registry PR #253); detached launching on Run; `-DryRun` support.
  - Error output alignment with `android-build-bar`: `fail()` writes to stderr and passes through the original tool exit code (configure / build / clean failures exit with the CMake exit code instead of a constant 1), and colors are only emitted on an interactive terminal (`[ -t 1 ]`) or when `NO_COLOR` is unset, so redirected output is plain text.
- Permission and requirement handling:
  - Permissions are narrowed to what each platform runs: `{"kind": "process", "command": "pwsh", "args": ["-NoProfile", "-ExecutionPolicy", "Bypass", "-File", "${plugin:dir}/scripts/cmake-build.ps1"]}` for Windows (only the plugin's own PowerShell script with those exact leading arguments), and `{"kind": "process", "command": "sh", "args": ["${plugin:dir}/scripts/cmake-build.sh"]}` for Linux / macOS (only an argument-scoped `sh` invocation is covered).
  - The `pwsh` requirement now uses a file setting reference with a per-platform fallback (`${setting:pwshPath}`, `{ "windows": "pwsh", "default": "sh" }`), so Windows still gets the friendly "install PowerShell 7" notice and accepts a custom `pwsh.exe` path, while Linux / macOS only require the always-present `sh`. New optional setting `pwshPath` (Windows only; empty = `pwsh` from `PATH`).
- Every command passes Winc's detected host platform to the script as the environment variable `CMAKE_BAR_HOST_OS: "${host:os}"` (matching `android-build-bar`); scripts prefer that value and fall back to the built-in detection when run manually outside Winc.
- Platform detection now follows each platform's official mechanism and never hardcodes a platform:
  - The manifest keeps Winc's official per-platform keys (`windows` / `default`) so Winc resolves the running OS itself, with `default` as the fallback for any unrecognized platform.
  - `scripts/cmake-build.ps1` uses the official PowerShell 7 automatic variables `$IsWindows` / `$IsLinux` / `$IsMacOS`; if none of them is true (unrecognized platform) the script fails fast instead of guessing.
  - `scripts/cmake-build.sh` detects the platform via `uname -s`: `Darwin*` maps to macOS, while Linux and any other Unix flavor fall back to the Linux / generic Unix behavior (also used when `uname` is unavailable).
- A cached compiler whose executable no longer exists (for example the toolchain was uninstalled) is now treated as a stale cache: auto mode ignores it and re-detects, and configure resets the CMake cache instead of reusing the broken compiler path.
- Updated `scripts/cmake-build.ps1` header comments to document that it is the Windows script, and removed Xcode project artifacts during CMake cache reset on macOS.
- Updated `README.md` / `README.zh-CN.md` with per-platform script runtimes, toolchains, generators, the `pwshPath` setting, and the narrowed permission notes.

## 0.0.2

- `结束` / `构建运行` only end processes whose executable path is inside the current build directory. Removed the same-name fallback that could stop an installed release elsewhere; same-name processes outside the build folder are reported and left running.
- Auto mode now recognizes plain `clang` / `clang++` (including versioned names) from `CMakeCache.txt` and keeps the cached compiler, so existing plain-Clang build trees are no longer treated as a compiler change and cleared. Added `clang` as an explicit compiler choice (LLVM `clang.exe` / `clang++.exe` in `PATH` or Visual Studio LLVM).

## 0.0.1

Initial release of `jfly-tk.cmake-build-bar` (Windows, Winc >= 0.4.0).

- Pure declarative plugin (`type: declarative`) with native `contributes.settings` for build type, generator, compiler, toolchain file, build directory, target, run executable, Qt directory, and extra arguments.
- Four toolbar buttons (`结束`, `构建运行`, `清理`, `配置`), visible only when `CMakeLists.txt` exists in the project root; 配置 opens Winc's native Settings page.
- Zero input popups on action buttons; live streaming output in Winc's integrated terminal with `problemPattern` diagnostics and auto-save before build/clean/configure.
- Automatic build directory, generator, compiler, Qt kit, and executable detection for MSVC, Clang-CL, and GCC/MinGW projects; Qt is optional.
- `构建运行` stops previously running target executables before linking; `clean` respects dry-run; target process matching avoids killing unrelated same-name processes.
- Requires only `pwsh.exe` (PowerShell 7) and declares scoped `process` permission for `pwsh.exe`.
