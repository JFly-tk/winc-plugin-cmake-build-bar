#requires -Version 7.0
<#
.SYNOPSIS
  Winc 插件「CMake 构建调试栏」的 Windows 构建脚本（自动检测版，由 PowerShell 7 运行）。
  Linux / macOS 使用同目录的 POSIX sh 脚本 cmake-build.sh。

.DESCRIPTION
  由 Winc 插件 jfly-tk.cmake-build-bar 在 Windows 上通过 pwsh.exe 调用；
  Linux / macOS 调用同目录的 cmake-build.sh（sh），不依赖 PowerShell。
  参数通过环境变量 CMAKE_BAR_* 传入，也可通过命令行参数单独调试。
  传 -DryRun 只打印解析结果，不执行任何修改操作。

  动作（-Action / CMAKE_BAR_ACTION）：
    build      按需配置并编译目标（生成器/编译器/工具链不一致时自动清理 CMake 缓存）
    build-run  先执行 build，编译成功后再启动可执行文件
    configure  清理构建目录的 CMake 缓存状态后重新配置
    clean      清理编译产物（cmake --build --target clean）
    run        启动已构建的可执行文件
    stop       结束正在运行的可执行文件（限路径位于当前构建目录内、或恰好为解析后的目标程序，如构建目录外的 runExe）

  自动检测规则：
    buildDir 为空或 auto  ：优先在 build、build/*、build-*、out/build/* 及顶层含 CMakeCache.txt 的目录中，
                           选择已有缓存里与本次生成器/编译器/构建类型最匹配的一个；无缓存则使用 <项目>/build。
    generator 为 auto     ：优先沿用已选构建目录缓存中的生成器；新目录在 Windows 上优先 Ninja，其次本机最新 VS，
                           再次 NMake；在 Linux / macOS 上优先 Ninja，否则 Unix Makefiles。
    compiler 为 auto      ：优先沿用缓存编译器（含普通 clang / clang++）；Windows 新目录优先 MSVC（有 vcvars64 时），
                           否则 Clang-CL，再否则 GCC / Clang；Linux 优先 GCC，其次 Clang；macOS 优先 Clang。
    toolchainFile 为空    ：若缓存中已有 CMAKE_TOOLCHAIN_FILE 则自动沿用。
    qtDir 为 auto         ：优先沿用缓存中的 Qt 根目录；若工程引用了 Qt 且未配置过，自动查找本机 Qt 套件；否则不传。
    target 为空 / - / all ：构建全部目标；运行/结束时自动在构建目录下查找可执行文件（Windows 为 *.exe，Unix 按可执行权限）。
#>
[CmdletBinding()]
param(
  [string]$Action = $env:CMAKE_BAR_ACTION,
  [string]$ProjectRoot = '',

  [string]$BuildType = $(if ($env:CMAKE_BAR_BUILD_TYPE) { $env:CMAKE_BAR_BUILD_TYPE } else { 'RelWithDebInfo' }),
  [string]$Generator = $(if ($null -ne $env:CMAKE_BAR_GENERATOR) { $env:CMAKE_BAR_GENERATOR } else { 'auto' }),
  [string]$Compiler = $(if ($null -ne $env:CMAKE_BAR_COMPILER) { $env:CMAKE_BAR_COMPILER } else { 'auto' }),
  [string]$ToolchainFile = $env:CMAKE_BAR_TOOLCHAIN_FILE,

  [string]$BuildDir = $env:CMAKE_BAR_BUILD_DIR,
  [string]$TargetName = $env:CMAKE_BAR_TARGET,
  [string]$RunExe = $env:CMAKE_BAR_RUN_EXE,
  [string]$QtDir = $(if ($env:CMAKE_BAR_QT_DIR) { $env:CMAKE_BAR_QT_DIR } else { 'auto' }),
  [string]$ExtraArgs = $env:CMAKE_BAR_EXTRA_ARGS,

  [switch]$DryRun
)

$ErrorActionPreference = 'Stop'

# 平台判断：优先采用 Winc 按 ${host:os} 传入的 CMAKE_BAR_HOST_OS；
# 脱离 Winc 手动运行时使用 PowerShell 7 官方自动变量 $IsWindows / $IsLinux / $IsMacOS，不写死平台类型。
# 本脚本在 Windows 上由 pwsh.exe 运行；Linux / macOS 走同目录的 cmake-build.sh（sh）。
# 两者都无法识别平台（理论上不会出现）时直接终止，不猜测平台。
$script:HostOs = if ($env:CMAKE_BAR_HOST_OS) { $env:CMAKE_BAR_HOST_OS.Trim().ToLowerInvariant() } else { '' }
$script:PlatformLabel = switch ($script:HostOs) {
  'windows' { 'Windows' }
  'macos'   { 'macOS' }
  'linux'   { 'Linux' }
  default {
    if ($IsWindows) { 'Windows' }
    elseif ($IsMacOS) { 'macOS' }
    elseif ($IsLinux) { 'Linux' }
    else { throw '无法识别的运行平台：CMAKE_BAR_HOST_OS 与 $IsWindows / $IsLinux / $IsMacOS 均无法识别。' }
  }
}
$script:IsWin = $script:PlatformLabel -eq 'Windows'
$script:IsMac = $script:PlatformLabel -eq 'macOS'

# MSBuild 的 FileTracker（Tracker.exe）在部分环境下（安全软件介入文件追踪）会让 VS 生成器的
# try_compile 或 link 卡死不动；禁用文件跟踪后 MSBuild 可正常完成。
# 该变量仅对本进程的子进程生效，Ninja / NMake 生成器不受影响。
$env:TrackFileAccess = 'false'

# ============================================================
# 输出辅助
# ============================================================
function Write-Title([string]$Text) {
  Write-Host ''
  Write-Host "▶ $Text" -ForegroundColor Cyan
}

function Write-Detail([string]$Text) {
  Write-Host "  $Text" -ForegroundColor DarkGray
}

function Fail([string]$Text) {
  Write-Host ''
  Write-Host "[错误] $Text" -ForegroundColor Red
  exit 1
}

function Test-AutoValue([string]$Value) {
  return (-not $Value -or $Value -eq '-' -or $Value.ToLowerInvariant() -eq 'auto')
}

# 兜底：若调用方把未展开的 ${input:...} / ${setting:...} 字面量原样传入，按留空处理
foreach ($paramName in @('Generator', 'Compiler', 'ToolchainFile', 'BuildDir', 'TargetName', 'RunExe', 'QtDir', 'ExtraArgs', 'BuildType', 'Action')) {
  $val = Get-Variable -Name $paramName -ValueOnly -ErrorAction SilentlyContinue
  if ($val -is [string] -and $val -match '^\$\{(input|setting):[A-Za-z0-9_-]+\}$') {
    Set-Variable -Name $paramName -Value ''
  }
}

# 配置来源：命令行显式 -Param > Winc 插件设置透传的 CMAKE_BAR_* 环境变量 > 内置默认（auto 自动检测）。
# 不在磁盘另存私有配置缓存，确保 Winc 原生「插件设置」是唯一配置入口。

# ============================================================
# Visual Studio / 工具链发现
# ============================================================
function Get-VsWherePath {
  if (-not $script:IsWin) { return $null }
  $p = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
  if (Test-Path -LiteralPath $p) { return $p }
  return $null
}

function Get-VsInstances {
  if ($null -ne $script:VsInstancesCache) { return $script:VsInstancesCache }
  if (-not $script:IsWin) { $script:VsInstancesCache = @(); return $script:VsInstancesCache }
  $vw = Get-VsWherePath
  if (-not $vw) { $script:VsInstancesCache = @(); return $script:VsInstancesCache }
  $json = & $vw -all -products * -format json -utf8 2>$null | Out-String
  if (-not $json -or -not $json.Trim()) { $script:VsInstancesCache = @(); return $script:VsInstancesCache }
  try { $script:VsInstancesCache = @($json | ConvertFrom-Json) } catch { $script:VsInstancesCache = @() }
  return $script:VsInstancesCache
}

function Get-VsGeneratorMajor([string]$GenName) {
  if ($GenName -match '^Visual Studio (\d+)(?:\s+\d{4})?') { return [int]$Matches[1] }
  return 0
}

function Get-VsGeneratorNameForVersion([string]$VersionText) {
  $major = 0
  [void][int]::TryParse(($VersionText -split '\.')[0], [ref]$major)
  if ($major -eq 16) { return 'Visual Studio 16 2019' }
  if ($major -eq 17) { return 'Visual Studio 17 2022' }
  if ($major -eq 18) { return 'Visual Studio 18 2026' }
  return $null
}

function Find-VcVars([string]$PreferredGenerator = '') {
  if (-not $script:IsWin) { return $null }
  $instances = @(Get-VsInstances | Sort-Object { [version]($_.installationVersion -replace '[^\d.].*$', '') } -Descending)
  $wantMajor = Get-VsGeneratorMajor $PreferredGenerator
  if ($wantMajor -gt 0) {
    foreach ($inst in $instances) {
      if (-not $inst.installationPath -or -not $inst.installationVersion) { continue }
      $instMajor = [int](($inst.installationVersion -split '\.')[0])
      if ($instMajor -ne $wantMajor) { continue }
      $p = Join-Path $inst.installationPath 'VC\Auxiliary\Build\vcvars64.bat'
      if (Test-Path -LiteralPath $p) { return $p }
    }
  }
  foreach ($inst in $instances) {
    if (-not $inst.installationPath) { continue }
    $p = Join-Path $inst.installationPath 'VC\Auxiliary\Build\vcvars64.bat'
    if (Test-Path -LiteralPath $p) { return $p }
  }
  foreach ($base in @(${env:ProgramFiles(x86)}, ${env:ProgramFiles})) {
    if (-not $base) { continue }
    $globs = @(
      "$base\Microsoft Visual Studio\202*\*\VC\Auxiliary\Build\vcvars64.bat",
      "$base\Microsoft Visual Studio\18\*\VC\Auxiliary\Build\vcvars64.bat",
      "$base\Microsoft Visual Studio\2019\*\VC\Auxiliary\Build\vcvars64.bat"
    )
    foreach ($g in $globs) {
      $hit = Get-Item -Path $g -ErrorAction SilentlyContinue | Sort-Object FullName -Descending | Select-Object -First 1
      if ($hit) { return $hit.FullName }
    }
  }
  return $null
}

function Import-MsvcEnvironment([string]$PreferredGenerator = '') {
  if (-not $script:IsWin) { Fail 'MSVC 环境（vcvars64）仅在 Windows 上可用。' }
  if ($env:VCVARS_ALL_DONE_FOR -eq $PreferredGenerator) { return }
  $vcvars = Find-VcVars $PreferredGenerator
  if (-not $vcvars) { Fail '未找到 vcvars64.bat，请安装 Visual Studio（含“使用 C++ 的桌面开发”工作负载）。' }
  Write-Detail "加载 MSVC 环境：$vcvars"
  $lines = & cmd.exe /d /s /c "call `"$vcvars`" x64 >nul 2>&1 && set" 2>$null
  if ($LASTEXITCODE -ne 0 -or -not $lines) { Fail "加载 vcvars64 环境失败：$vcvars" }
  foreach ($line in $lines) {
    if ($line -match '^([^=]+)=(.*)$') {
      [Environment]::SetEnvironmentVariable($Matches[1], $Matches[2], 'Process')
    }
  }
  $env:VCVARS_ALL_DONE_FOR = $PreferredGenerator
}

function Find-CMakeExe {
  foreach ($name in @($(if ($script:IsWin) { 'cmake.exe' } else { 'cmake' }))) {
    $inPath = Get-Command $name -ErrorAction SilentlyContinue
    if ($inPath) { return $inPath.Source }
  }
  $cands = @()
  if ($script:IsWin) {
    foreach ($inst in (Get-VsInstances | Sort-Object { [version]($_.installationVersion -replace '[^\d.].*$', '') } -Descending)) {
      if ($inst.installationPath) { $cands += (Join-Path $inst.installationPath 'Common7/IDE/CommonExtensions/Microsoft/CMake/CMake/bin/cmake.exe') }
    }
    if (${env:ProgramFiles}) { $cands += (Join-Path ${env:ProgramFiles} 'CMake/bin/cmake.exe') }
    $cands += 'C:\Qt\Tools\CMake_64\bin\cmake.exe'
  } elseif ($script:IsMac) {
    $cands += @('/opt/homebrew/bin/cmake', '/usr/local/bin/cmake', '/Applications/CMake.app/Contents/bin/cmake')
  } else {
    $cands += @('/usr/local/bin/cmake', '/usr/bin/cmake', '/snap/bin/cmake')
  }
  foreach ($c in $cands) { if ($c -and (Test-Path -LiteralPath $c -PathType Leaf)) { return $c } }
  return $null
}

function Find-NinjaExe {
  foreach ($name in @($(if ($script:IsWin) { 'ninja.exe' } else { 'ninja' }))) {
    $inPath = Get-Command $name -ErrorAction SilentlyContinue
    if ($inPath) { return $inPath.Source }
  }
  $cands = @()
  if ($script:IsWin) {
    foreach ($inst in (Get-VsInstances | Sort-Object { [version]($_.installationVersion -replace '[^\d.].*$', '') } -Descending)) {
      if ($inst.installationPath) { $cands += (Join-Path $inst.installationPath 'Common7/IDE/CommonExtensions/Microsoft/CMake/Ninja/ninja.exe') }
    }
    $cands += 'C:\Qt\Tools\Ninja\ninja.exe'
    $qtNinja = Get-ChildItem 'C:\Qt\Tools\Ninja*\ninja.exe' -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($qtNinja) { $cands += $qtNinja.FullName }
  } elseif ($script:IsMac) {
    $cands += @('/opt/homebrew/bin/ninja', '/usr/local/bin/ninja')
  } else {
    $cands += @('/usr/local/bin/ninja', '/usr/bin/ninja')
  }
  foreach ($c in $cands) { if ($c -and (Test-Path -LiteralPath $c -PathType Leaf)) { return $c } }
  return $null
}

# 查找 GCC 工具链（gcc + g++），返回 @{ C = gcc 路径; Cxx = g++ 路径 } 或 $null
function Find-GccPair {
  if ($script:IsWin) {
    foreach ($name in @('gcc.exe', 'x86_64-w64-mingw32-gcc.exe')) {
      $cmd = Get-Command $name -ErrorAction SilentlyContinue
      if ($cmd) {
        $cxx = Join-Path (Split-Path -Parent $cmd.Source) 'g++.exe'
        if (Test-Path -LiteralPath $cxx -PathType Leaf) { return @{ C = $cmd.Source; Cxx = $cxx } }
      }
    }
    $qtGcc = Get-ChildItem 'C:\Qt\Tools\mingw*\bin\gcc.exe' -ErrorAction SilentlyContinue | Sort-Object FullName -Descending | Select-Object -First 1
    if ($qtGcc) {
      $cxx = Join-Path $qtGcc.DirectoryName 'g++.exe'
      if (Test-Path -LiteralPath $cxx -PathType Leaf) { return @{ C = $qtGcc.FullName; Cxx = $cxx } }
    }
    return $null
  }
  if ($script:IsMac) {
    # macOS 的 /usr/bin/gcc、/usr/bin/g++ 是 Apple Clang 的别名；真正的 GCC 由 Homebrew 以 gcc-<版本> 安装
    foreach ($dir in @('/opt/homebrew/bin', '/usr/local/bin')) {
      if (-not (Test-Path -LiteralPath $dir -PathType Container)) { continue }
      foreach ($g in @(Get-ChildItem -LiteralPath $dir -Filter 'gcc-*' -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -match '^gcc-\d+$' } | Sort-Object Name -Descending)) {
        $suffix = $g.Name -replace '^gcc-', ''
        $cxx = Join-Path $dir "g++-$suffix"
        if (Test-Path -LiteralPath $cxx -PathType Leaf) { return @{ C = $g.FullName; Cxx = $cxx } }
      }
    }
    return $null
  }
  foreach ($cName in @('gcc', 'cc')) {
    $c = Get-Command $cName -ErrorAction SilentlyContinue
    if (-not $c) { continue }
    $cxxName = if ($cName -eq 'gcc') { 'g++' } else { 'c++' }
    $cxx = Join-Path (Split-Path -Parent $c.Source) $cxxName
    if (Test-Path -LiteralPath $cxx -PathType Leaf) { return @{ C = $c.Source; Cxx = $cxx } }
    $alt = Get-Command $cxxName -ErrorAction SilentlyContinue
    if ($alt) { return @{ C = $c.Source; Cxx = $alt.Source } }
  }
  return $null
}

# 查找 Clang 工具链（clang + clang++），返回 @{ C = clang 路径; Cxx = clang++ 路径（可能为 $null）} 或 $null
function Find-ClangPair {
  $cPath = $null
  if ($script:IsWin) {
    $cmd = Get-Command clang.exe -ErrorAction SilentlyContinue
    if ($cmd) { $cPath = $cmd.Source }
    if (-not $cPath) {
      foreach ($inst in (Get-VsInstances | Sort-Object { [version]($_.installationVersion -replace '[^\d.].*$', '') } -Descending)) {
        if (-not $inst.installationPath) { continue }
        $p = Join-Path $inst.installationPath 'VC/Tools/Llvm/x64/bin/clang.exe'
        if (Test-Path -LiteralPath $p -PathType Leaf) { $cPath = $p; break }
      }
    }
    if (-not $cPath) {
      foreach ($p in @(
        $(if (${env:ProgramFiles}) { Join-Path ${env:ProgramFiles} 'LLVM/bin/clang.exe' }),
        'C:\Program Files\LLVM\bin\clang.exe'
      )) {
        if ($p -and (Test-Path -LiteralPath $p -PathType Leaf)) { $cPath = $p; break }
      }
    }
  } else {
    $cmd = Get-Command clang -ErrorAction SilentlyContinue
    if ($cmd) { $cPath = $cmd.Source }
    if (-not $cPath) {
      foreach ($p in @('/usr/bin/clang', '/usr/local/bin/clang', '/Library/Developer/CommandLineTools/usr/bin/clang')) {
        if (Test-Path -LiteralPath $p -PathType Leaf) { $cPath = $p; break }
      }
    }
  }
  if (-not $cPath) { return $null }
  $dir = Split-Path -Parent $cPath
  $leaf = [IO.Path]::GetFileName($cPath)
  $cxxLeaf = if ($script:IsWin) { 'clang++.exe' } else { $leaf -replace '^clang', 'clang++' }
  $cxx = Join-Path $dir $cxxLeaf
  if (-not (Test-Path -LiteralPath $cxx -PathType Leaf)) {
    $alt = Get-Command $(if ($script:IsWin) { 'clang++.exe' } else { 'clang++' }) -ErrorAction SilentlyContinue
    if ($alt) { $cxx = $alt.Source } else { return @{ C = $cPath; Cxx = $null } }
  }
  return @{ C = $cPath; Cxx = $cxx }
}

function Find-ClangClExe {
  if (-not $script:IsWin) { return $null }
  $cmd = Get-Command clang-cl.exe -ErrorAction SilentlyContinue
  if ($cmd) { return $cmd.Source }
  foreach ($inst in (Get-VsInstances | Sort-Object { [version]($_.installationVersion -replace '[^\d.].*$', '') } -Descending)) {
    if (-not $inst.installationPath) { continue }
    $p = Join-Path $inst.installationPath 'VC/Tools/Llvm/x64/bin/clang-cl.exe'
    if (Test-Path -LiteralPath $p) { return $p }
  }
  return $null
}

function Add-ToPath([string]$Dir) {
  if (-not $Dir) { return }
  $sep = [string][IO.Path]::PathSeparator
  $cur = [Environment]::GetEnvironmentVariable('PATH', 'Process')
  if (-not $cur) { $cur = '' }
  $parts = @($cur -split [regex]::Escape($sep) | Where-Object { $_ })
  if ($parts -notcontains $Dir) {
    $trimmed = $Dir.TrimEnd([IO.Path]::DirectorySeparatorChar, [IO.Path]::AltDirectorySeparatorChar)
    if (-not $trimmed) { $trimmed = $Dir }
    [Environment]::SetEnvironmentVariable('PATH', ($trimmed + $sep + $cur), 'Process')
  }
}

# ============================================================
# CMake 缓存读写与构建目录自动检测
# ============================================================
function Read-CMakeCache([string]$CacheFile) {
  $map = @{}
  if (-not (Test-Path -LiteralPath $CacheFile)) { return $map }
  foreach ($line in [System.IO.File]::ReadLines($CacheFile)) {
    if ($line -match '^([A-Za-z0-9_]+):[A-Z]+=(.*)$') {
      $map[$Matches[1]] = $Matches[2].Trim()
    }
  }
  return $map
}

function Get-CompilerFamily([string]$ExePath) {
  if (-not $ExePath) { return '' }
  $name = [IO.Path]::GetFileNameWithoutExtension($ExePath).ToLowerInvariant()
  if ($name -like '*clang-cl*') { return 'clang-cl' }
  if ($name -match '^clang(\+\+)?(-\d+(\.\d+)*)?$') { return 'clang' }
  if ($name -eq 'cl') { return 'msvc' }
  # macOS 的 /usr/bin/gcc、/usr/bin/g++、/usr/bin/cc、/usr/bin/c++ 实际是 Apple Clang 的别名
  if ($script:IsMac -and $ExePath -match '^/usr/bin/' -and $name -match '^(gcc|g\+\+|cc|c\+\+)$') { return 'clang' }
  if ($name -match '^(gcc|g\+\+|cc|c\+\+)$' -or $name -like 'gcc*' -or $name -like 'g++*' -or $name -like '*-gcc*' -or $name -like '*-g++*') { return 'gcc' }
  return $name
}

function Normalize-PathKey([string]$PathValue) {
  if (-not $PathValue) { return '' }
  $full = $PathValue
  try { $full = [IO.Path]::GetFullPath($PathValue) } catch { }
  if ($script:IsWin) {
    return ($full -replace '/', '\').TrimEnd('\').ToLowerInvariant()
  }
  $trimmed = $full.TrimEnd('/')
  if (-not $trimmed) { return '/' }
  return $trimmed
}

# 返回用于比较的规范路径：Windows 下转小写并统一反斜杠；Unix 下解析符号链接（如 macOS 的 /tmp -> /private/tmp）
function Get-CanonicalKey([string]$PathValue) {
  if (-not $PathValue) { return '' }
  $full = $PathValue
  try { $full = [IO.Path]::GetFullPath($PathValue) } catch { }
  if ($script:IsWin) { return ($full -replace '/', '\').TrimEnd('\').ToLowerInvariant() }
  $trimmed = $full.TrimEnd('/')
  if (-not $trimmed) { return '/' }
  $dir = $trimmed
  $leaf = ''
  if (Test-Path -LiteralPath $trimmed -PathType Leaf) {
    $leaf = Split-Path -Leaf $trimmed
    $dir = Split-Path -Parent $trimmed
  }
  if ($dir -and (Test-Path -LiteralPath $dir -PathType Container)) {
    try {
      $real = @(& sh -c 'cd "$1" && pwd -P' sh $dir 2>$null)
      if ($LASTEXITCODE -eq 0 -and $real.Count -and $real[0]) {
        $realDir = [string]$real[0]
        if ($leaf) { return (Join-Path $realDir $leaf).TrimEnd('/') }
        return $realDir.TrimEnd('/')
      }
    } catch { }
  }
  return $trimmed
}

# 判断路径是否位于目录内（含子目录），Windows 忽略大小写，Unix 区分大小写
function Test-PathWithin([string]$PathValue, [string]$DirValue) {
  $p = Get-CanonicalKey $PathValue
  $d = Get-CanonicalKey $DirValue
  if (-not $p -or -not $d) { return $false }
  if ($p -eq $d) { return $true }
  $sep = [string][IO.Path]::DirectorySeparatorChar
  return $p.StartsWith($d.TrimEnd([IO.Path]::DirectorySeparatorChar, [IO.Path]::AltDirectorySeparatorChar) + $sep)
}

# 判断文件是否可执行：Windows 上普通文件即可；Unix 上要求设置了执行权限位
function Test-ExecutableFile([string]$PathValue) {
  if (-not $PathValue) { return $false }
  if (-not (Test-Path -LiteralPath $PathValue -PathType Leaf)) { return $false }
  if ($script:IsWin) { return $true }
  try {
    $mode = [int][IO.File]::GetUnixFileMode($PathValue)
    return (($mode -band 0x49) -ne 0)  # 0o111：任意执行位
  } catch {
    try { & sh -c 'test -x "$1"' sh $PathValue; return ($LASTEXITCODE -eq 0) } catch { return $true }
  }
}

function Resolve-BuildDirectory {
  # 显式指定了构建目录：直接使用
  if (-not (Test-AutoValue $BuildDir)) {
    $abs = if ([IO.Path]::IsPathRooted($BuildDir)) { [IO.Path]::GetFullPath($BuildDir) } else { [IO.Path]::GetFullPath((Join-Path $root $BuildDir)) }
    $key = (Normalize-PathKey $abs)
    if ($key -eq (Normalize-PathKey $root) -or $key -eq (Normalize-PathKey ([IO.Path]::GetPathRoot($abs)))) {
      Fail "构建目录不能设为项目根目录或磁盘根目录（避免误清理源码）：$abs"
    }
    return $abs
  }

  # 自动模式：收集常见位置的 CMakeCache.txt，按与本次选择的匹配程度排序
  $comparer = if ($script:IsWin) { [StringComparer]::OrdinalIgnoreCase } else { [StringComparer]::Ordinal }
  $candidateDirs = [System.Collections.Generic.HashSet[string]]::new($comparer)
  foreach ($dir in @(Get-ChildItem -LiteralPath $root -Directory -ErrorAction SilentlyContinue)) {
    $leaf = $dir.Name.ToLowerInvariant()
    if ($leaf -like 'build*' -or $leaf -eq 'out') {
      [void]$candidateDirs.Add($dir.FullName)
      # 支持 build/vs_build、build/debug、out/build/<preset> 等二级目录
      $sub1 = Get-ChildItem -LiteralPath $dir.FullName -Directory -ErrorAction SilentlyContinue
      foreach ($s1 in $sub1) {
        [void]$candidateDirs.Add($s1.FullName)
        if ($leaf -eq 'build' -or $leaf -eq 'out') {
          $sub2 = Get-ChildItem -LiteralPath $s1.FullName -Directory -ErrorAction SilentlyContinue
          foreach ($s2 in $sub2) { [void]$candidateDirs.Add($s2.FullName) }
        }
      }
    }
  }

  $withCache = @()
  foreach ($p in $candidateDirs) {
    $cf = Join-Path $p 'CMakeCache.txt'
    if (Test-Path -LiteralPath $cf -PathType Leaf) {
      $withCache += [pscustomobject]@{ Dir = (Resolve-Path -LiteralPath $p).Path; CacheFile = $cf; WriteTime = (Get-Item -LiteralPath $cf).LastWriteTimeUtc }
    }
  }

  $reqGen = if (Test-AutoValue $Generator) { '' } else { $Generator }
  $reqComp = if (Test-AutoValue $Compiler) { '' } else { $Compiler }

  $best = $withCache | ForEach-Object {
    $c = Read-CMakeCache $_.CacheFile
    $score = 0
    if ($reqGen -and $c['CMAKE_GENERATOR'] -eq $reqGen) { $score += 100 }
    elseif ($reqGen) { $score -= 100 }
    $fam = Get-CompilerFamily $(if ($c['CMAKE_CXX_COMPILER']) { $c['CMAKE_CXX_COMPILER'] } else { $c['CMAKE_C_COMPILER'] })
    if ($reqComp -and $fam -eq $reqComp) { $score += 50 }
    elseif ($reqComp) { $score -= 50 }
    $isMulti = ($c['CMAKE_GENERATOR'] -like 'Visual Studio*' -or $c['CMAKE_GENERATOR'] -like '*Multi-Config*')
    if ($isMulti) { $score += 20 } elseif ($c['CMAKE_BUILD_TYPE'] -eq $BuildType) { $score += 20 }
    [pscustomobject]@{ Dir = $_.Dir; Score = $score; WriteTime = $_.WriteTime }
  } | Sort-Object -Property @{ Expression = 'Score'; Descending = $true }, @{ Expression = 'WriteTime'; Descending = $true } | Select-Object -First 1

  if ($best) { return $best.Dir }
  return [IO.Path]::GetFullPath((Join-Path $root 'build'))
}

function Test-GeneratorCompilerMatch([string]$Gen, [string]$Comp) {
  if (-not $Comp -or $Comp -eq 'auto') { return $true }
  $supported = if ($script:IsWin) { @('msvc', 'clang-cl', 'gcc', 'clang') } else { @('gcc', 'clang') }
  if ($Comp -notin $supported) { return $false }
  if ($script:IsWin) {
    if ($Gen -like 'Visual Studio*' -or $Gen -eq 'NMake Makefiles') { return $Comp -eq 'msvc' }
    if ($Gen -eq 'MinGW Makefiles') { return $Comp -in @('gcc', 'clang') }
    if ($Gen -eq 'Xcode') { return $false }
  } else {
    if ($Gen -like 'Visual Studio*' -or $Gen -in @('NMake Makefiles', 'MinGW Makefiles')) { return $false }
    if ($Gen -eq 'Xcode') { return ($script:IsMac -and $Comp -in @('gcc', 'clang')) }
  }
  if ($Comp -eq 'gcc') { return $Gen -in @('Ninja', 'Ninja Multi-Config', 'MinGW Makefiles', 'Unix Makefiles') }
  if ($Comp -eq 'clang-cl') { return $Gen -in @('Ninja', 'Ninja Multi-Config', 'Unix Makefiles') }
  if ($Comp -eq 'clang') { return $Gen -in @('Ninja', 'Ninja Multi-Config', 'MinGW Makefiles', 'Unix Makefiles', 'Xcode') }
  return $true
}

function Resolve-GeneratorAndCompiler {
  # 显式指定的编译器须适用于当前系统（msvc / clang-cl 仅 Windows）
  if (-not (Test-AutoValue $script:Compiler) -and -not $script:IsWin) {
    if ($script:Compiler -in @('msvc', 'clang-cl')) {
      Fail "编译器「$($script:Compiler)」仅支持 Windows；$($script:PlatformLabel) 可选：gcc / clang（或 auto）"
    }
  }

  $cache = Read-CMakeCache (Join-Path $buildDirAbs 'CMakeCache.txt')
  $cachedGen = $cache['CMAKE_GENERATOR']
  $cachedCompRaw = $(if ($cache['CMAKE_CXX_COMPILER']) { $cache['CMAKE_CXX_COMPILER'] } else { $cache['CMAKE_C_COMPILER'] })
  $cachedFamily = Get-CompilerFamily $cachedCompRaw
  # 缓存指向的编译器文件已不存在（如工具链被卸载）时视为缓存失效，按无缓存处理重新检测编译器
  if ($cachedFamily -and $cachedCompRaw -and -not (Test-Path -LiteralPath $cachedCompRaw -PathType Leaf)) {
    Write-Detail "缓存编译器 $cachedCompRaw 已不存在，忽略缓存编译器并重新检测"
    $cachedFamily = $null
  }

  # 缓存生成器若与显式指定的编译器不兼容（例如显式选 gcc 但缓存是 VS 生成器），不沿用该生成器
  $explicitComp = if (Test-AutoValue $script:Compiler) { '' } else { $script:Compiler }
  if (Test-AutoValue $script:Generator) {
    if ($cachedGen -and (Test-GeneratorCompilerMatch $cachedGen $explicitComp)) {
      $script:Generator = $cachedGen
      Write-Detail "自动沿用缓存生成器：$($script:Generator)"
    } else {
      if ($cachedGen) { Write-Detail "缓存生成器 $cachedGen 与指定编译器 $explicitComp 不匹配，改用兼容的生成器" }
      $hasNinja = [bool](Find-NinjaExe)
      if (-not $script:IsWin) {
        $script:Generator = if ($hasNinja) { 'Ninja' } else { 'Unix Makefiles' }
      } elseif ($script:Compiler -eq 'gcc') {
        if ($hasNinja) { $script:Generator = 'Ninja' } else { $script:Generator = 'MinGW Makefiles' }
      } elseif ($script:Compiler -eq 'clang-cl') {
        $script:Generator = 'Ninja'
      } elseif ($hasNinja) {
        $script:Generator = 'Ninja'
      } else {
        $vsName = $null
        foreach ($inst in (Get-VsInstances | Sort-Object { [version]($_.installationVersion -replace '[^\d.].*$', '') } -Descending)) {
          if ($inst.installationPath -and (Test-Path -LiteralPath (Join-Path $inst.installationPath 'VC/Auxiliary/Build/vcvars64.bat'))) {
            $vsName = Get-VsGeneratorNameForVersion $inst.installationVersion
            if ($vsName) { break }
          }
        }
        if ($vsName) { $script:Generator = $vsName }
        elseif (Get-Command nmake.exe -ErrorAction SilentlyContinue) { $script:Generator = 'NMake Makefiles' }
        else { $script:Generator = 'Ninja' }
      }
      Write-Detail "自动选择生成器：$($script:Generator)"
    }
  }

  if (Test-AutoValue $script:Compiler) {
    if ($cachedFamily -in @('msvc', 'clang-cl', 'gcc', 'clang') -and (Test-GeneratorCompilerMatch $script:Generator $cachedFamily)) {
      $script:Compiler = $cachedFamily
      Write-Detail "自动沿用缓存编译器：$($script:Compiler)"
    } elseif (-not $script:IsWin) {
      # macOS 默认 Apple Clang，Linux 优先 GCC，其次 Clang
      if ($script:IsMac) {
        if (Find-ClangPair) { $script:Compiler = 'clang' } elseif (Find-GccPair) { $script:Compiler = 'gcc' } else { $script:Compiler = 'clang' }
      } else {
        if (Find-GccPair) { $script:Compiler = 'gcc' } elseif (Find-ClangPair) { $script:Compiler = 'clang' } else { $script:Compiler = 'gcc' }
      }
      Write-Detail "根据当前系统自动选择编译器：$($script:Compiler)"
    } elseif ($script:Generator -like 'Visual Studio*' -or $script:Generator -eq 'NMake Makefiles') {
      $script:Compiler = 'msvc'
      Write-Detail "根据生成器自动选择编译器：$($script:Compiler)"
    } elseif ($script:Generator -eq 'MinGW Makefiles') {
      $script:Compiler = if (Find-GccPair) { 'gcc' } else { 'msvc' }
      Write-Detail "根据生成器自动选择编译器：$($script:Compiler)"
    } else {
      if (Find-VcVars $script:Generator) { $script:Compiler = 'msvc' }
      elseif (Find-ClangClExe) { $script:Compiler = 'clang-cl' }
      elseif (Find-GccPair) { $script:Compiler = 'gcc' }
      elseif (Find-ClangPair) { $script:Compiler = 'clang' }
      else { $script:Compiler = 'msvc' }
      Write-Detail "自动选择编译器：$($script:Compiler)"
    }
  }

  # 沿用缓存中的工具链文件
  if (-not $script:ToolchainFile -and $cache['CMAKE_TOOLCHAIN_FILE']) {
    $script:ToolchainFile = $cache['CMAKE_TOOLCHAIN_FILE']
    Write-Detail "自动沿用缓存工具链文件：$($script:ToolchainFile)"
  }
}

function Resolve-QtDir {
  if ($QtDir -eq '-' -or $null -eq $QtDir) { return '' }
  if ($QtDir.ToLowerInvariant() -ne 'auto') { return $QtDir }

  $cache = Read-CMakeCache (Join-Path $buildDirAbs 'CMakeCache.txt')
  foreach ($key in @('QT_DIR', 'Qt5_DIR', 'Qt6_DIR')) {
    $dirVal = $cache[$key]
    if ($dirVal -and (Test-Path -LiteralPath $dirVal -PathType Container)) {
      # .../<kit>/lib/cmake/Qt5 -> <kit>
      $kitRoot = (Get-Item -LiteralPath $dirVal).Parent.Parent.Parent.FullName
      if (Test-Path -LiteralPath (Join-Path $kitRoot 'lib/cmake') -PathType Container) {
        Write-Detail "自动沿用缓存 Qt 路径：$kitRoot"
        return $kitRoot
      }
    }
  }
  if ($cache['CMAKE_PREFIX_PATH']) {
    foreach ($p in ($cache['CMAKE_PREFIX_PATH'] -split ';')) {
      $pClean = $p.Trim()
      if ($pClean -match 'Qt' -and (Test-Path -LiteralPath (Join-Path $pClean 'lib/cmake') -PathType Container)) {
        Write-Detail "自动沿用缓存前缀路径中的 Qt：$pClean"
        return $pClean
      }
    }
  }

  # 检查工程是否引用 Qt（CMakeLists.txt 与 cmake/*.cmake）
  $files = @((Join-Path $root 'CMakeLists.txt'))
  $cmakeModDir = Join-Path $root 'cmake'
  if (Test-Path -LiteralPath $cmakeModDir -PathType Container) {
    $files += @(Get-ChildItem -LiteralPath $cmakeModDir -Filter '*.cmake' -File -ErrorAction SilentlyContinue | ForEach-Object { $_.FullName })
  }
  $usesQt = $false
  foreach ($f in $files) {
    if ((Test-Path -LiteralPath $f -PathType Leaf) -and (Select-String -LiteralPath $f -Pattern 'find_package\s*\(\s*Qt[56]|Qt[56]_DIR' -Quiet -ErrorAction SilentlyContinue)) {
      $usesQt = $true; break
    }
  }
  if (-not $usesQt) { return '' }

  $qtRoots = @()
  if ($script:IsWin) {
    $qtRoots += @($env:QTDIR, 'C:\Qt', 'D:\Qt', 'C:\tools\Qt')
  } elseif ($script:IsMac) {
    $qtRoots += @($env:QTDIR, (Join-Path $HOME 'Qt'), '/opt/Qt', '/Applications/Qt',
      '/opt/homebrew/opt/qt', '/opt/homebrew/opt/qt@5', '/opt/homebrew/opt/qt@6',
      '/usr/local/opt/qt', '/usr/local/opt/qt@5', '/usr/local/opt/qt@6')
  } else {
    $qtRoots += @($env:QTDIR, (Join-Path $HOME 'Qt'), '/opt/Qt', '/usr/local/Qt')
  }
  $qtRoots = @($qtRoots | Where-Object { $_ -and (Test-Path -LiteralPath $_ -PathType Container) } | Select-Object -Unique)

  # 按系统与编译器选择套件目录命名规则
  $kitPatterns = if ($script:IsWin) {
    if ($Compiler -eq 'gcc') { @('mingw*') }
    elseif ($Compiler -eq 'clang-cl') { @('msvc*', 'clang*') }
    else { @('msvc*') }
  } elseif ($script:IsMac) {
    @('macos*')
  } elseif ($Compiler -eq 'clang') {
    @('clang_64', 'clang*', 'linux-clang*', 'gcc_64', 'gcc*')
  } else {
    @('gcc_64', 'gcc*', 'linux-g++*', 'clang_64', 'clang*')
  }

  $isQtPrefix = {
    param([string]$d)
    return ((Test-Path -LiteralPath (Join-Path $d 'lib/cmake/Qt5') -PathType Container) -or
            (Test-Path -LiteralPath (Join-Path $d 'lib/cmake/Qt6') -PathType Container))
  }
  $kits = @()
  foreach ($qr in $qtRoots) {
    # Homebrew / 系统包：根目录本身即为 Qt 前缀
    if ((& $isQtPrefix $qr) -and ((Split-Path -Leaf $qr) -match '^qt')) { $kits += $qr; continue }
    foreach ($child in @(Get-ChildItem -LiteralPath $qr -Directory -ErrorAction SilentlyContinue)) {
      if (& $isQtPrefix $child.FullName) {
        $kits += $child.FullName
      } elseif ($child.Name -match '^\d') {
        foreach ($sub in @(Get-ChildItem -LiteralPath $child.FullName -Directory -ErrorAction SilentlyContinue)) {
          if (& $isQtPrefix $sub.FullName) { $kits += $sub.FullName }
        }
      }
    }
  }

  $kit = $kits | Where-Object {
    $leaf = Split-Path -Leaf $_
    foreach ($pat in $kitPatterns) { if ($leaf -like $pat) { return $true } }
    return $false
  } | Sort-Object -Descending | Select-Object -First 1
  if ($kit) {
    Write-Detail "自动检测到本机 Qt 套件：$kit"
    return $kit
  }
  Write-Detail '工程引用了 Qt 但未自动找到 Qt 套件（可在插件设置 qtDir 中指定，或通过 extraArgs 传 CMAKE_PREFIX_PATH）'
  return ''
}

# ============================================================
# 构建工具准备与校验
# ============================================================
function Prepare-BuildTools {
  $script:IsVsGenerator = ($script:IsWin -and $Generator -like 'Visual Studio*')
  $script:IsMultiConfig = $script:IsVsGenerator -or ($Generator -like '*Multi-Config*') -or ($Generator -eq 'Xcode')

  $validCompilers = if ($script:IsWin) { @('msvc', 'clang-cl', 'gcc', 'clang') } else { @('gcc', 'clang') }
  if ($Compiler -notin $validCompilers) {
    if (-not $script:IsWin) {
      Fail "当前系统（$($script:PlatformLabel)）不支持编译器「$Compiler」，可选：$($validCompilers -join ' / ')（或 auto）；msvc / clang-cl 仅适用于 Windows。"
    }
    Fail "不支持的编译器「$Compiler」，可选：$($validCompilers -join ' / ')（或 auto）"
  }
  if ($BuildType -notin @('Debug', 'RelWithDebInfo', 'Release', 'MinSizeRel')) {
    Fail "不支持的构建类型「$BuildType」，可选：Debug / RelWithDebInfo / Release / MinSizeRel"
  }
  if (-not $script:IsWin) {
    $validGenerators = @('Ninja', 'Ninja Multi-Config', 'Unix Makefiles')
    if ($script:IsMac) { $validGenerators += 'Xcode' }
    if ($Generator -notin $validGenerators) {
      Fail "当前系统（$($script:PlatformLabel)）不支持生成器「$Generator」，可选：$($validGenerators -join ' / ')；Visual Studio / NMake / MinGW 生成器仅适用于 Windows。"
    }
  }
  if ($script:IsVsGenerator) {
    $wantMajor = Get-VsGeneratorMajor $Generator
    if ($wantMajor -gt 0) {
      $hasMatchingVs = $false
      foreach ($inst in Get-VsInstances) {
        if ($inst.installationVersion -and [int](($inst.installationVersion -split '\.')[0]) -eq $wantMajor -and
            (Test-Path -LiteralPath (Join-Path $inst.installationPath 'MSBuild/Current/Bin/MSBuild.exe'))) {
          $hasMatchingVs = $true; break
        }
      }
      if (-not $hasMatchingVs) { Fail "本机未安装与「$Generator」匹配的 Visual Studio 版本（MSBuild），请改选其它生成器或先安装对应版本。" }
    }
  }
  if (-not (Test-GeneratorCompilerMatch $Generator $Compiler)) {
    if ($script:IsVsGenerator) { Fail "生成器「$Generator」使用 MSVC 工具链；使用 $Compiler 请改选 Ninja 或 Ninja Multi-Config 生成器。" }
    if ($Compiler -eq 'gcc') { Fail "GCC 请配合 Ninja、Unix Makefiles 或 MinGW Makefiles 生成器（当前为「$Generator」）。" }
    if ($Compiler -eq 'clang-cl') { Fail "Clang-CL 请配合 Ninja 生成器使用（当前为「$Generator」）。" }
    if ($Compiler -eq 'clang') { Fail "Clang 请配合 Ninja、Ninja Multi-Config、Unix Makefiles 或 Xcode 生成器（当前为「$Generator」）。" }
  }
  if ($Generator -eq 'Xcode' -and -not (Get-Command xcodebuild -ErrorAction SilentlyContinue)) {
    Fail 'Xcode 生成器需要完整安装 Xcode（未找到 xcodebuild）。'
  }

  if ($script:IsWin -and ($Compiler -in @('msvc', 'clang-cl') -or (($Generator -in @('NMake Makefiles', 'Ninja Multi-Config')) -and $Compiler -notin @('gcc', 'clang')))) {
    Import-MsvcEnvironment $(if ($script:IsVsGenerator) { $Generator } else { '' })
  } elseif ($script:IsWin -and $Compiler -eq 'clang') {
    # 普通 Clang 在 Windows 上通常也使用 MSVC 兼容目标，若本机有 VS 则加载其 SDK/链接环境；没有也不强求
    $preferred = if ($script:IsVsGenerator) { $Generator } else { '' }
    if (Find-VcVars $preferred) { Import-MsvcEnvironment $preferred }
  }

  $script:CCompilerPath = $null
  $script:CxxCompilerPath = $null
  if ($Compiler -eq 'msvc') {
    $cl = Get-Command cl.exe -ErrorAction SilentlyContinue
    if (-not $cl) { Fail '加载 MSVC 环境后仍未找到 cl.exe，请检查 Visual Studio C++ 工作负载安装是否完整。' }
    $script:CCompilerPath = $cl.Source
    $script:CxxCompilerPath = $cl.Source
  } elseif ($Compiler -eq 'clang-cl') {
    $clang = Find-ClangClExe
    if (-not $clang) { Fail '未找到 clang-cl.exe，请安装 LLVM 或 Visual Studio 的 C++ Clang 工具组件。' }
    Write-Detail "Clang-CL：$clang"
    $script:CCompilerPath = $clang
    $script:CxxCompilerPath = $clang
  } elseif ($Compiler -eq 'clang') {
    $pair = Find-ClangPair
    if (-not $pair) { Fail '未找到 clang，请安装 Clang / LLVM 并加入 PATH（macOS：xcode-select --install；Linux：安装 clang）。' }
    if (-not $pair.Cxx) { Fail "找到 clang 但未找到配套 clang++：$($pair.C)" }
    Add-ToPath (Split-Path -Parent $pair.C)
    Add-ToPath (Split-Path -Parent $pair.Cxx)
    Write-Detail "Clang：$($pair.C)"
    $script:CCompilerPath = $pair.C
    $script:CxxCompilerPath = $pair.Cxx
  } elseif ($Compiler -eq 'gcc') {
    $pair = Find-GccPair
    if (-not $pair) {
      if ($script:IsMac) { Fail '未找到 gcc / g++，请安装 GCC（如 brew install gcc）并加入 PATH；macOS 默认可用 clang。' }
      Fail '未找到 gcc，请安装 GCC（Linux 可安装 gcc / build-essential；Windows 可安装 MinGW-w64）并加入 PATH。'
    }
    Add-ToPath (Split-Path -Parent $pair.C)
    Add-ToPath (Split-Path -Parent $pair.Cxx)
    Write-Detail "GCC：$($pair.C)"
    $script:CCompilerPath = $pair.C
    $script:CxxCompilerPath = $pair.Cxx
  }

  $script:CmakeExe = Find-CMakeExe
  if (-not $script:CmakeExe) { Fail '未找到 cmake，请安装 CMake 并加入 PATH。' }
  Add-ToPath (Split-Path -Parent $script:CmakeExe)
  Write-Detail "CMake：$($script:CmakeExe)"

  $script:NinjaExe = $null
  $script:MinGwMakeExe = $null
  if ($Generator -like 'Ninja*') {
    $script:NinjaExe = Find-NinjaExe
    if (-not $script:NinjaExe) { Fail '未找到 ninja，请安装 Ninja（或 Visual Studio 的 CMake/Ninja 组件）并加入 PATH。' }
    Add-ToPath (Split-Path -Parent $script:NinjaExe)
    Write-Detail "Ninja：$($script:NinjaExe)"
  }
  if ($Generator -eq 'MinGW Makefiles' -and $script:IsWin -and $script:CCompilerPath) {
    $make = Join-Path (Split-Path -Parent $script:CCompilerPath) 'mingw32-make.exe'
    if (Test-Path -LiteralPath $make -PathType Leaf) {
      $script:MinGwMakeExe = $make
      Write-Detail "Make：$make"
    } elseif (-not (Get-Command mingw32-make.exe -ErrorAction SilentlyContinue)) {
      Fail '未找到 mingw32-make.exe，请确认 MinGW-w64 安装完整。'
    }
  }
  if ($Generator -eq 'Unix Makefiles' -and -not $script:IsWin -and -not (Get-Command make -ErrorAction SilentlyContinue)) {
    Fail '未找到 make，请安装构建工具（Linux：安装 make / build-essential；macOS：运行 xcode-select --install）。'
  }
  if ($script:IsWin -and $Generator -eq 'NMake Makefiles' -and -not (Get-Command nmake.exe -ErrorAction SilentlyContinue)) {
    Fail '未找到 nmake.exe，请确认 Visual Studio 的 C++ 工具链已正确安装。'
  }
}

# ============================================================
# 清理与配置
# ============================================================
function Reset-CMakeState {
  $key = Normalize-PathKey $buildDirAbs
  if ($key -eq (Normalize-PathKey $root) -or $key -eq (Normalize-PathKey ([IO.Path]::GetPathRoot($buildDirAbs)))) {
    Fail "拒绝清理非独立构建目录：$buildDirAbs"
  }
  Write-Title '清理 CMake 缓存状态'
  if (-not (Test-Path -LiteralPath $buildDirAbs)) {
    Write-Detail '构建目录不存在，跳过'
    return
  }
  $script:ResetCount = 0

  $fileNames = @(
    'CMakeCache.txt', 'Makefile', 'cmake_install.cmake', 'compile_commands.json', 'CTestTestfile.cmake',
    '.ninja_deps', '.ninja_log'
  )
  if ($TargetName -and $TargetName -notin @('-', 'all')) {
    $fileNames += @("$TargetName.exp", "$TargetName.ilk", "$TargetName.lib", "$TargetName.pdb")
  }
  foreach ($name in $fileNames) {
    $p = Join-Path $buildDirAbs $name
    if (Test-Path -LiteralPath $p -PathType Leaf) {
      Remove-Item -LiteralPath $p -Force -ErrorAction SilentlyContinue
      $script:ResetCount++
    }
  }

  foreach ($pat in @('*.ninja', '*.sln', '*.vcxproj', '*.vcxproj.filters', '*.vcxproj.user')) {
    Get-ChildItem -LiteralPath $buildDirAbs -Filter $pat -File -ErrorAction SilentlyContinue | ForEach-Object {
      Remove-Item -LiteralPath $_.FullName -Force -ErrorAction SilentlyContinue
      $script:ResetCount++
    }
  }
  # Xcode 生成器的工程文件（macOS）
  foreach ($pat in @('*.xcodeproj', '*.xcworkspace')) {
    Get-ChildItem -LiteralPath $buildDirAbs -Directory -Filter $pat -ErrorAction SilentlyContinue | ForEach-Object {
      Remove-Item -LiteralPath $_.FullName -Recurse -Force -ErrorAction SilentlyContinue
      $script:ResetCount++
    }
  }

  $dirNames = @('CMakeFiles', '.cmake', 'CMakeScripts', 'Debug', 'Release', 'RelWithDebInfo', 'MinSizeRel')
  if ($TargetName -and $TargetName -notin @('-', 'all')) {
    $dirNames += @("$TargetName.dir", "${TargetName}_autogen")
  }
  foreach ($dn in $dirNames) {
    $p = Join-Path $buildDirAbs $dn
    if (Test-Path -LiteralPath $p -PathType Container) {
      Remove-Item -LiteralPath $p -Recurse -Force -ErrorAction SilentlyContinue
      $script:ResetCount++
    }
  }
  # 当目标名为空时，清理 CMake 自动生成的目标子目录（*.dir / *_autogen）
  if (-not $TargetName -or $TargetName -in @('-', 'all')) {
    foreach ($pat in @('*.dir', '*_autogen')) {
      Get-ChildItem -LiteralPath $buildDirAbs -Directory -Filter $pat -ErrorAction SilentlyContinue | ForEach-Object {
        Remove-Item -LiteralPath $_.FullName -Recurse -Force -ErrorAction SilentlyContinue
        $script:ResetCount++
      }
    }
  }
  Write-Detail "已删除 $($script:ResetCount) 项 CMake 生成文件/目录（DLL、assets、config 等其它文件保留）"
}

function Invoke-DoConfigure {
  $isFresh = -not (Test-Path -LiteralPath (Join-Path $buildDirAbs 'CMakeCache.txt'))
  $cache = Read-CMakeCache (Join-Path $buildDirAbs 'CMakeCache.txt')

  $cmakeArgs = @('-S', $root, '-B', $buildDirAbs, '-G', $Generator, '-DCMAKE_EXPORT_COMPILE_COMMANDS=ON')
  $hasArchInExtra = $ExtraArgs -and ($ExtraArgs -match '(^|\s)-A\s')
  if ($script:IsVsGenerator) {
    $arch = if ($cache['CMAKE_GENERATOR_PLATFORM']) { $cache['CMAKE_GENERATOR_PLATFORM'] } else { 'x64' }
    if (-not $hasArchInExtra) { $cmakeArgs += @('-A', $arch) }
  } elseif ($Generator -like '*Multi-Config*' -or $Generator -eq 'Xcode') {
    # 多配置生成器不需要 -DCMAKE_BUILD_TYPE，构建时通过 --config 指定
  } else {
    $cmakeArgs += "-DCMAKE_BUILD_TYPE=$BuildType"
  }

  # 全新配置（或刚清理完缓存）时显式指定编译器与 make 程序，避免 CMake 猜错工具链
  if ($isFresh) {
    if ($script:CCompilerPath -and $script:CxxCompilerPath) {
      $cmakeArgs += @(
        "-DCMAKE_C_COMPILER=$($script:CCompilerPath -replace '\\', '/')",
        "-DCMAKE_CXX_COMPILER=$($script:CxxCompilerPath -replace '\\', '/')"
      )
    }
    if ($Generator -like 'Ninja*' -and $script:NinjaExe) {
      $cmakeArgs += "-DCMAKE_MAKE_PROGRAM=$($script:NinjaExe -replace '\\', '/')"
    } elseif ($Generator -eq 'MinGW Makefiles' -and $script:MinGwMakeExe) {
      $cmakeArgs += "-DCMAKE_MAKE_PROGRAM=$($script:MinGwMakeExe -replace '\\', '/')"
    }
  }

  if ($null -eq $script:ResolvedQt) { $script:ResolvedQt = Resolve-QtDir }
  $resolvedQt = $script:ResolvedQt
  if ($resolvedQt) {
    $qt = ($resolvedQt.TrimEnd('/', '\')) -replace '\\', '/'
    $cmakeArgs += "-DCMAKE_PREFIX_PATH=$qt"
    if (Test-Path -LiteralPath (Join-Path $resolvedQt 'lib/cmake/Qt5') -PathType Container) {
      $cmakeArgs += "-DQT_DIR=$qt/lib/cmake/Qt5"
    }
  }

  if ($ToolchainFile) {
    $tf = $ToolchainFile
    if (-not [IO.Path]::IsPathRooted($tf)) { $tf = Join-Path $root $tf }
    if (-not (Test-Path -LiteralPath $tf -PathType Leaf)) { Fail "工具链文件不存在：$tf" }
    $tf = ([IO.Path]::GetFullPath($tf)) -replace '\\', '/'
    $cmakeArgs += "-DCMAKE_TOOLCHAIN_FILE=$tf"
  }

  if ($ExtraArgs) {
    $extra = @($ExtraArgs -split '\s+' | Where-Object { $_ })
    $cmakeArgs += $extra
  }

  Write-Title "CMake 配置（生成器=$Generator  编译器=$Compiler  构建类型=$BuildType）"
  Write-Detail ("cmake " + ($cmakeArgs -join ' '))
  if ($DryRun) { return }
  & $script:CmakeExe @cmakeArgs
  $code = $LASTEXITCODE
  if ($code -ne 0) { Fail "CMake 配置失败（退出码 $code）" }
  Write-Host '  [完成] CMake 配置成功' -ForegroundColor Green
}

function Invoke-DoBuild {
  $buildArgs = @('--build', $buildDirAbs, '--config', $BuildType, '--parallel')
  if ($TargetName -and $TargetName -notin @('-', 'all')) {
    $buildArgs += @('--target', $TargetName)
  }
  Write-Title "开始编译（$BuildType）"
  Write-Detail ("cmake " + ($buildArgs -join ' '))
  if ($DryRun) { return }
  & $script:CmakeExe @buildArgs
  $code = $LASTEXITCODE
  if ($code -ne 0) { Fail "编译失败（退出码 $code）" }
  Write-Host '  [完成] 编译成功' -ForegroundColor Green
}

function Show-Params {
  Write-Detail "项目目录：$root"
  Write-Detail "构建目录：$buildDirAbs"
  $targetLabel = if ($TargetName -and $TargetName -notin @('-', 'all')) { $TargetName } else { '全部（自动）' }
  $qtLabel = if ($QtDir -eq '-') { '（不传）' } elseif ($script:ResolvedQt) { $script:ResolvedQt } else { '（不传）' }
  Write-Detail "构建类型=$BuildType  生成器=$Generator  编译器=$Compiler  目标=$targetLabel"
  Write-Detail "工具链文件=$(if ($ToolchainFile) { $ToolchainFile } else { '（无）' })  Qt=$qtLabel"
}

function Test-ToolchainChanged([hashtable]$Cache) {
  if (-not $Cache -or -not $Cache.Count) { return $false }
  $reasons = @()
  if ($Cache['CMAKE_GENERATOR'] -and $Cache['CMAKE_GENERATOR'] -ne $Generator) {
    $reasons += "生成器由「$($Cache['CMAKE_GENERATOR'])」变为「$Generator」"
  }
  $cachedCompRaw = $(if ($Cache['CMAKE_CXX_COMPILER']) { $Cache['CMAKE_CXX_COMPILER'] } else { $Cache['CMAKE_C_COMPILER'] })
  $cachedFamily = Get-CompilerFamily $cachedCompRaw
  if ($cachedFamily -and $cachedFamily -ne $Compiler) {
    $reasons += "编译器由「$cachedFamily」变为「$Compiler」"
  }
  # 缓存指向的编译器文件已不存在（如工具链被卸载）：即使编译器类别未变也要重配
  if ($cachedCompRaw -and -not (Test-Path -LiteralPath $cachedCompRaw -PathType Leaf)) {
    $reasons += "缓存编译器 $cachedCompRaw 已不存在"
  }
  $cachedTf = Normalize-PathKey $Cache['CMAKE_TOOLCHAIN_FILE']
  $wantTf = ''
  if ($ToolchainFile) {
    $wantTf = $ToolchainFile
    if (-not [IO.Path]::IsPathRooted($wantTf)) { $wantTf = Join-Path $root $wantTf }
  }
  if ($cachedTf -ne (Normalize-PathKey $wantTf)) {
    $reasons += '工具链文件发生变化'
  }
  if ($reasons.Count) {
    Write-Host "  [提示] $($reasons -join '；')，自动清理 CMake 缓存后重新配置" -ForegroundColor Yellow
    return $true
  }
  return $false
}

function Invoke-BuildAction {
  Write-Host ''
  Write-Host '==== CMake 构建栏：构建 ====' -ForegroundColor Cyan
  Resolve-GeneratorAndCompiler
  $script:ResolvedQt = Resolve-QtDir
  Show-Params
  Prepare-BuildTools
  $cache = Read-CMakeCache (Join-Path $buildDirAbs 'CMakeCache.txt')
  if (Test-ToolchainChanged $cache) { if (-not $DryRun) { Reset-CMakeState } }
  Invoke-DoConfigure
  Invoke-DoBuild
}

function Invoke-ConfigureFreshAction {
  Write-Host ''
  Write-Host '==== CMake 构建栏：重新配置 ====' -ForegroundColor Cyan
  Resolve-GeneratorAndCompiler
  $script:ResolvedQt = Resolve-QtDir
  Show-Params
  Prepare-BuildTools
  if (-not $DryRun) { Reset-CMakeState }
  Invoke-DoConfigure
}

function Invoke-CleanAction {
  Write-Host ''
  Write-Host '==== CMake 构建栏：清理 ====' -ForegroundColor Cyan
  Write-Detail "构建目录：$buildDirAbs  构建类型：$BuildType"

  $cacheFile = Join-Path $buildDirAbs 'CMakeCache.txt'
  if (-not (Test-Path -LiteralPath $cacheFile)) {
    Write-Host '  [提示] 构建目录尚未配置，无需清理。' -ForegroundColor Yellow
    return
  }
  $cache = Read-CMakeCache $cacheFile
  if ($script:IsWin -and $cache['CMAKE_GENERATOR'] -eq 'NMake Makefiles') { Import-MsvcEnvironment }

  $script:CmakeExe = Find-CMakeExe
  if (-not $script:CmakeExe) { Fail '未找到 cmake，请安装 CMake 并加入 PATH。' }
  Add-ToPath (Split-Path -Parent $script:CmakeExe)

  $cleanArgs = @('--build', $buildDirAbs, '--config', $BuildType, '--target', 'clean')
  Write-Detail ("cmake " + ($cleanArgs -join ' '))
  if ($DryRun) { return }
  & $script:CmakeExe @cleanArgs
  $code = $LASTEXITCODE
  if ($code -ne 0) { Fail "清理失败（退出码 $code）" }
  Write-Host '  [完成] 清理完成' -ForegroundColor Green
}

# ============================================================
# 可执行文件自动定位（run / stop）
# ============================================================
function Get-ExeSearchDirs {
  $dirs = @(
    (Join-Path $buildDirAbs $BuildType),
    (Join-Path $buildDirAbs "bin/$BuildType"),
    (Join-Path $buildDirAbs 'bin'),
    $buildDirAbs
  )
  return $dirs
}

function Get-ExecutableFileName([string]$BaseName) {
  if ($script:IsWin) {
    if ($BaseName.ToLowerInvariant().EndsWith('.exe')) { return $BaseName }
    return "$BaseName.exe"
  }
  return $BaseName
}

function Resolve-TargetExe([switch]$AllowMissing) {
  # 1. 显式 runExe 设置
  if ($RunExe -and $RunExe -notin @('-', 'auto')) {
    $raw = $RunExe.Replace('<BuildType>', $BuildType).Replace('${BuildType}', $BuildType).Replace('${buildType}', $BuildType)
    $cands = @()
    if ([IO.Path]::IsPathRooted($raw)) {
      $cands += $raw
    } else {
      $cands += (Join-Path $buildDirAbs $raw)
      $cands += (Join-Path $root $raw)
    }
    foreach ($c in $cands) {
      if (Test-Path -LiteralPath $c -PathType Leaf) { return (Resolve-Path -LiteralPath $c).Path }
    }
    if ($AllowMissing) { return $null }
    Fail "未找到 runExe 指定的可执行文件：$raw（已按构建目录/项目根目录查找）"
  }

  # 2. 按目标名查找（支持多级子目录）
  if ($TargetName -and $TargetName -notin @('-', 'all')) {
    $exeName = Get-ExecutableFileName $TargetName
    foreach ($d in (Get-ExeSearchDirs)) {
      $p = Join-Path $d $exeName
      if (Test-ExecutableFile $p) { return (Resolve-Path -LiteralPath $p).Path }
    }
    if (Test-Path -LiteralPath $buildDirAbs -PathType Container) {
      $deep = @(Get-ChildItem -LiteralPath $buildDirAbs -Filter $exeName -File -Recurse -ErrorAction SilentlyContinue | Where-Object { Test-ExecutableFile $_.FullName } | Sort-Object LastWriteTime -Descending | Select-Object -First 1)
      if ($deep.Count) { return $deep[0].FullName }
    }
    if ($AllowMissing) { return (Join-Path (Join-Path $buildDirAbs $BuildType) $exeName) }
    Fail "未在构建目录下找到「$exeName」（构建目录：$buildDirAbs，构建类型：$BuildType）。请先构建，或在设置 target / runExe 中指定。"
  }

  # 3. 自动探测构建目录下的可执行文件：优先与项目同名，其次位于当前构建类型目录、最新修改
  $excludePattern = '(?i)^(unins\d*|cmake|ctest|cpack|ninja|fixup_bundle|winkit|make|gmake|sh|bash)$|uninstall'
  $nonExeName = '(?i)\.(so(\.\d+)*|dylib|a|o|obj|lo|la|d|cmake|txt|json|ninja|log|in|sh|py|pdb|ilk|exp|lib|dSYM)$'
  $isCandidate = {
    param($f)
    if ($f.FullName -match '[\\/]CMakeFiles[\\/]') { return $false }
    if ($f.BaseName -match $excludePattern) { return $false }
    if ($script:IsWin) { return ($f.Extension -ieq '.exe') }
    if ($f.Name -match $nonExeName) { return $false }
    return (Test-ExecutableFile $f.FullName)
  }

  $allExes = @()
  foreach ($d in (Get-ExeSearchDirs)) {
    if (Test-Path -LiteralPath $d -PathType Container) {
      $allExes += @(Get-ChildItem -LiteralPath $d -File -ErrorAction SilentlyContinue | Where-Object { & $isCandidate $_ })
    }
  }
  if (-not $allExes.Count -and (Test-Path -LiteralPath $buildDirAbs -PathType Container)) {
    $allExes = @(Get-ChildItem -LiteralPath $buildDirAbs -File -Recurse -ErrorAction SilentlyContinue | Where-Object { & $isCandidate $_ })
  }
  $allExes = @($allExes | Sort-Object FullName -Unique)
  $projName = Split-Path -Leaf $root
  $sameAsProj = @($allExes | Where-Object { $_.BaseName -ieq $projName })
  if ($sameAsProj.Count -eq 1) {
    Write-Detail "自动选择与项目同名可执行文件：$($sameAsProj[0].FullName)"
    return $sameAsProj[0].FullName
  }
  if (-not $allExes.Count) {
    if ($AllowMissing) { return $null }
    Fail "构建目录 $buildDirAbs 下未找到可执行文件。请先构建，或在插件设置中指定 target 或 runExe。"
  }
  $btSeg = '[\\/]' + [regex]::Escape($BuildType) + '[\\/]'
  $chosen = $allExes | Sort-Object @{ Expression = { [int]($_.FullName -match $btSeg) }; Descending = $true }, @{ Expression = 'LastWriteTime'; Descending = $true } | Select-Object -First 1
  if ($allExes.Count -gt 1) {
    Write-Detail "发现 $($allExes.Count) 个候选可执行文件，自动选择最新构建的：$($chosen.Name)（可用设置 target 或 runExe 固定）"
  }
  return $chosen.FullName
}

function Invoke-RunAction {
  Write-Host ''
  Write-Host '==== CMake 构建栏：运行 ====' -ForegroundColor Cyan
  Write-Detail "构建目录：$buildDirAbs  构建类型：$BuildType"
  $exe = Resolve-TargetExe
  Write-Detail "工作目录：$(Split-Path -Parent $exe)"
  if (-not $DryRun) {
    Start-Process -FilePath $exe -WorkingDirectory (Split-Path -Parent $exe)
    Write-Host "  [完成] 已启动 $([IO.Path]::GetFileName($exe))" -ForegroundColor Green
  }
}

function Invoke-StopAction {
  param([switch]$QuietIfNone)
  Write-Host ''
  Write-Host '==== CMake 构建栏：结束进程 ====' -ForegroundColor Cyan
  Write-Detail "构建目录：$buildDirAbs  构建类型：$BuildType"
  $exe = Resolve-TargetExe -AllowMissing
  $killed = 0
  $skipped = 0

  if ($exe) {
    $exeLeaf = [IO.Path]::GetFileName($exe)
    if ($script:IsWin) {
      $baseName = [IO.Path]::GetFileNameWithoutExtension($exe)
      $procs = @(Get-Process -Name $baseName -ErrorAction SilentlyContinue)
    } else {
      # Unix 上先按可执行文件名筛选进程（进程名 comm 可能被截断到 15 个字符）
      $procs = @(Get-Process -ErrorAction SilentlyContinue | Where-Object {
        try {
          $p = $_.Path
          return ($p -and ([IO.Path]::GetFileName($p) -eq $exeLeaf))
        } catch { return $false }
      })
    }
    # 结束可执行文件路径位于当前构建目录内、或恰好等于解析后目标程序的进程（runExe 可指向构建目录外，如 bin/App.exe）；
    # 其余同名进程一律跳过，避免误杀已安装或其它目录下的同名程序
    $exeKey = if ($exe) { Get-CanonicalKey $exe } else { '' }
    $matched = @($procs | Where-Object {
      try {
        $p = $_.Path
        if (-not $p) { return $false }
        if ($exeKey -and ((Get-CanonicalKey $p) -eq $exeKey)) { return $true }
        if (-not (Test-PathWithin $p $buildDirAbs)) { return $false }
        return ($p -notmatch '[\\/]CMakeFiles[\\/]')
      } catch { return $false }
    })
    $skipped = $procs.Count - $matched.Count
    foreach ($p in $matched) {
      Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue
      $killed++
    }
  }

  if ($killed -eq 0) {
    if (-not $QuietIfNone) {
      if ($skipped -gt 0) {
        Write-Host "  [提示] 检测到 $skipped 个同名进程，但既不在构建目录内、也不是 runExe 指定的程序，已跳过（避免误杀已安装版本）。" -ForegroundColor Yellow
      } else {
        Write-Host '  [提示] 未检测到正在运行的目标进程。' -ForegroundColor Yellow
      }
    }
    return
  }
  Write-Host "  [完成] 已结束 $killed 个目标进程。" -ForegroundColor Green
}

# ============================================================
# 入口
# ============================================================
if (-not $Action) { Fail '缺少 Action（build / configure / clean / run / stop）' }
$Action = $Action.ToLowerInvariant()
if ($Action -notin @('build', 'build-run', 'configure', 'clean', 'run', 'stop')) { Fail "未知的 Action：$Action" }
if (-not $ProjectRoot) { Fail '缺少 ProjectRoot（应由 Winc 通过 ${project:root} 传入）' }
if (-not (Test-Path -LiteralPath $ProjectRoot -PathType Container)) { Fail "项目根目录不存在：$ProjectRoot" }

$root = (Resolve-Path -LiteralPath $ProjectRoot).Path
if (-not (Test-Path -LiteralPath (Join-Path $root 'CMakeLists.txt') -PathType Leaf)) {
  Fail "项目根目录下没有 CMakeLists.txt：$root"
}

$buildDirAbs = Resolve-BuildDirectory

$stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
switch ($Action) {
  'build'     { Invoke-BuildAction }
  'build-run' {
    if (-not $DryRun) { Invoke-StopAction -QuietIfNone }
    Invoke-BuildAction
    if (-not $DryRun) { Invoke-RunAction } else { Write-Detail '（DryRun）编译通过后执行运行步骤' }
  }
  'configure' { Invoke-ConfigureFreshAction }
  'clean'     { Invoke-CleanAction }
  'run'       { Invoke-RunAction }
  'stop'      { Invoke-StopAction }
}
Write-Host ('  耗时 {0:N1} 秒' -f $stopwatch.Elapsed.TotalSeconds) -ForegroundColor DarkGray
exit 0
