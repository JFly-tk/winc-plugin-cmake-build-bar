# Changelog

## 0.0.1 (Initial release)

- Initial release of the general-purpose CMake build toolbar for Windows (`jfly-tk.cmake-build-bar`).
- Five toolbar buttons: Build, Reconfigure, Clean, Run, and Stop, scoped to projects containing `CMakeLists.txt`.
- Build types `Debug`, `RelWithDebInfo`, `Release`, `MinSizeRel`, plus generator, compiler, and optional toolchain-file selection in a single modal input form.
- Auto-detection of existing CMake build directories, compatible generators/compilers, CMake and Ninja binaries, MSVC (`vcvars64.bat`) environments, Qt kits, and built executables.
- Automatic CMake cache cleanup when switching generator, compiler family, or toolchain file; root-directory safety guards.
- `problemPatterns` for GCC/Clang, MSVC, and CMake errors, surfaced to the Problems panel via background commands.
- Declared `requires` check for `pwsh.exe` (PowerShell 7).
