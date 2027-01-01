# Changelog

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
