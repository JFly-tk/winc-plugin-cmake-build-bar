#!/bin/sh
# Winc 插件「CMake 构建调试栏」的 Linux / macOS 构建脚本（POSIX sh）。
#
# 由 Winc 插件 jfly-tk.cmake-build-bar 调用：Linux / macOS 使用本脚本（sh），
# Windows 使用同目录的 cmake-build.ps1（由 pwsh 7 运行），两者行为一致。
# 参数通过环境变量 CMAKE_BAR_* 传入，也可通过命令行参数单独调试。
# 传 -DryRun 只打印解析结果，不执行任何修改操作。
#
# 动作（-Action / CMAKE_BAR_ACTION）：
#   build      按需配置并编译目标（生成器/编译器/工具链不一致时自动清理 CMake 缓存）
#   build-run  先执行 build，编译成功后再启动可执行文件
#   configure  清理构建目录的 CMake 缓存状态后重新配置
#   clean      清理编译产物（cmake --build --target clean）
#   run        启动已构建的可执行文件
#   stop       结束正在运行的可执行文件（限路径位于当前构建目录内、或恰好为解析后的目标程序，如构建目录外的 runExe）
#
# 自动检测规则：
#   buildDir 为空或 auto  ：优先在 build、build/*、build-*、out/build/* 及顶层含 CMakeCache.txt 的目录中，
#                           选择已有缓存里与本次生成器/编译器/构建类型最匹配的一个；无缓存则使用 <项目>/build。
#   generator 为 auto     ：优先沿用已选构建目录缓存中的生成器；新目录优先 Ninja，否则 Unix Makefiles
#                           （macOS 也可在设置中显式选择 Xcode）。
#   compiler 为 auto      ：优先沿用缓存编译器（含普通 clang / clang++）；Linux 新目录优先 GCC 其次 Clang，
#                           macOS 优先 Clang 其次 GCC（/usr/bin/gcc 视为 Apple Clang）。
#   toolchainFile 为空    ：若缓存中已有 CMAKE_TOOLCHAIN_FILE 则自动沿用。
#   qtDir 为 auto         ：优先沿用缓存中的 Qt 根目录；若工程引用了 Qt 且未配置过，自动查找本机 Qt 套件；否则不传。
#   target 为空 / - / all ：构建全部目标；运行/结束时自动在构建目录下查找可执行文件（按执行权限位）。

DRY_RUN=0
ACTION=${CMAKE_BAR_ACTION:-}
PROJECT_ROOT=
BUILD_TYPE=${CMAKE_BAR_BUILD_TYPE:-RelWithDebInfo}
GENERATOR=${CMAKE_BAR_GENERATOR-auto}
COMPILER=${CMAKE_BAR_COMPILER-auto}
TOOLCHAIN_FILE=${CMAKE_BAR_TOOLCHAIN_FILE:-}
BUILD_DIR=${CMAKE_BAR_BUILD_DIR:-}
TARGET_NAME=${CMAKE_BAR_TARGET:-}
RUN_EXE=${CMAKE_BAR_RUN_EXE:-}
QT_DIR=${CMAKE_BAR_QT_DIR:-auto}
EXTRA_ARGS=${CMAKE_BAR_EXTRA_ARGS:-}

# 平台判断：优先采用 Winc 按 ${host:os} 传入的 CMAKE_BAR_HOST_OS；
# 脱离 Winc 手动运行时退回官方方式 uname -s，不写死平台类型。
# 本脚本只负责 Linux / macOS；Windows 由清单里的 windows 键指定 pwsh.exe + cmake-build.ps1。
# Darwin* → macOS；Linux 及其它 Unix（BSD、SunOS 等）→ 按 Linux / 通用 Unix 处理；
# HOST_OS 无法识别或 uname 不可用时按 Linux 处理（保证脚本仍可运行）。
IS_MAC=0
case "$(printf '%s' "${CMAKE_BAR_HOST_OS:-}" | tr '[:upper:]' '[:lower:]')" in
  macos) IS_MAC=1; PLATFORM_LABEL='macOS' ;;
  linux) PLATFORM_LABEL='Linux' ;;
  *)
    case "$(uname -s 2>/dev/null)" in
      Darwin*) IS_MAC=1; PLATFORM_LABEL='macOS' ;;
      *) PLATFORM_LABEL='Linux' ;;
    esac
    ;;
esac

# 仅在交互终端启用颜色，重定向到管道/文件时输出纯文本（与 android-build.sh 一致）
if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
  C_TITLE=$(printf '\033[36m')
  C_DETAIL=$(printf '\033[90m')
  C_ERR=$(printf '\033[31m')
  C_OK=$(printf '\033[32m')
  C_HINT=$(printf '\033[33m')
  C_RESET=$(printf '\033[0m')
else
  C_TITLE=""; C_DETAIL=""; C_ERR=""; C_OK=""; C_HINT=""; C_RESET=""
fi

ROOT=
BUILD_DIR_ABS=
CMAKE_EXE=
NINJA_EXE=
C_COMPILER_PATH=
CXX_COMPILER_PATH=
RESOLVED_QT=
RESOLVED_QT_SET=0
RESOLVED_EXE=
REASONS=
TMP_DIR=

# ============================================================
# 输出辅助
# ============================================================
title() { printf '\n%s▶ %s%s\n' "$C_TITLE" "$1" "$C_RESET"; }
banner() { printf '\n%s==== %s ====%s\n' "$C_TITLE" "$1" "$C_RESET"; }
detail() { printf '  %s%s%s\n' "$C_DETAIL" "$1" "$C_RESET"; }
ok() { printf '  %s[完成] %s%s\n' "$C_OK" "$1" "$C_RESET"; }
hint() { printf '  %s[提示] %s%s\n' "$C_HINT" "$1" "$C_RESET"; }
fail() {
  printf '\n%s[错误] %s%s\n' "$C_ERR" "$1" "$C_RESET" >&2
  cleanup_temps
  exit "${2:-1}"
}

cleanup_temps() {
  if [ -n "$TMP_DIR" ]; then
    rm -rf -- "$TMP_DIR" 2>/dev/null
    TMP_DIR=
  fi
}

# 在临时目录下新建临时文件并输出其路径（TMP_DIR 由 main 初始化）
new_temp() {
  [ -n "$TMP_DIR" ] || return 1
  mktemp "$TMP_DIR/t.XXXXXX" 2>/dev/null
}

lower() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }

is_auto() {
  case "${1:-}" in ''|'-') return 0 ;; esac
  [ "$(lower "$1")" = 'auto' ]
}

# 兜底：若调用方把未展开的 ${input:...} / ${setting:...} 字面量原样传入，按留空处理
strip_ref() {
  if printf '%s' "$1" | grep -Eq '^\$\{(input|setting):[A-Za-z0-9_-]+\}$'; then
    printf ''
  else
    printf '%s' "$1"
  fi
}

# ============================================================
# 路径与文件辅助
# ============================================================
# 规范化路径为绝对路径：折叠多余斜杠、./、..（第二个参数为相对路径的基准目录）
abspath() {
  local p=$1 base=${2:-}
  case "$p" in
    /*) ;;
    *)
      if [ -n "$base" ]; then p="${base%/}/$p"; else p="$PWD/$p"; fi
      ;;
  esac
  printf '%s\n' "$p" | awk '{
    n = split($0, parts, "/");
    depth = 0;
    for (i = 1; i <= n; i++) {
      seg = parts[i];
      if (seg == "" || seg == ".") continue;
      if (seg == "..") { if (depth > 0) depth--; continue; }
      stack[++depth] = seg;
    }
    if (depth == 0) { print "/"; exit }
    out = "";
    for (i = 1; i <= depth; i++) out = out "/" stack[i];
    print out;
  }'
}

# 用于比较的路径键：绝对、去尾斜杠
norm_key() {
  local p
  [ -n "$1" ] || { printf '\n'; return 0; }
  p=$(abspath "$1")
  p=${p%/}
  [ -n "$p" ] || p=/
  printf '%s\n' "$p"
}

# 规范路径：解析已存在目录（及文件父目录）的符号链接，如 macOS 的 /tmp -> /private/tmp
canonical_key() {
  local p=$1 dir leaf real
  [ -n "$p" ] || { printf '\n'; return 0; }
  p=${p%/}
  [ -n "$p" ] || p=/
  if [ -f "$p" ]; then
    dir=$(dirname "$p")
    leaf=$(basename "$p")
    real=$(cd "$dir" 2>/dev/null && pwd -P) || real=
    if [ -n "$real" ]; then
      printf '%s\n' "${real%/}/$leaf"
      return 0
    fi
  elif [ -d "$p" ]; then
    real=$(cd "$p" 2>/dev/null && pwd -P) || real=
    if [ -n "$real" ]; then
      printf '%s\n' "$real"
      return 0
    fi
  fi
  abspath "$p"
}

# 路径是否位于目录内（含子目录，按目录边界比较；Unix 区分大小写）
path_within() {
  local p d
  p=$(canonical_key "$1")
  d=$(canonical_key "$2")
  [ -n "$p" ] && [ -n "$d" ] || return 1
  [ "$p" = "$d" ] && return 0
  case "$d" in
    /) case "$p" in /*) return 0 ;; esac ;;
  esac
  d=${d%/}
  case "$p" in
    "$d"/*) return 0 ;;
  esac
  return 1
}

file_mtime() {
  stat -c %Y "$1" 2>/dev/null || stat -f %m "$1" 2>/dev/null || printf '0\n'
}

# 在 PATH 中查找可执行的普通文件
find_in_path() {
  local name=$1 IFS=: dir
  for dir in $PATH; do
    [ -n "$dir" ] || dir=.
    if [ -f "$dir/$name" ] && [ -x "$dir/$name" ]; then
      printf '%s\n' "$dir/$name"
      return 0
    fi
  done
  return 1
}

add_to_path() {
  local dir=$1 trimmed
  [ -n "$dir" ] || return 0
  trimmed=${dir%/}
  [ -n "$trimmed" ] || trimmed=/
  case ":$PATH:" in
    *":$trimmed:"*) return 0 ;;
  esac
  PATH="$trimmed:$PATH"
}

# ============================================================
# CMake 缓存读写与构建目录自动检测
# ============================================================
cache_read() { # $1=缓存文件 $2=键
  local f=$1 key=$2
  [ -f "$f" ] || { printf '\n'; return 0; }
  sed -n "s/^$key:[A-Za-z][A-Za-z]*=//p" "$f" | tail -n 1 | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//'
}

cache_get() { cache_read "$BUILD_DIR_ABS/CMakeCache.txt" "$1"; }

cache_has_entries() {
  [ -f "$1" ] && grep -Eq '^[A-Za-z0-9_]+:[A-Z]+=' "$1"
}

compiler_family() {
  local exe=${1:-} name
  [ -n "$exe" ] || { printf '\n'; return 0; }
  name=$(lower "$(basename "$exe")")
  name=${name%.exe}
  case "$name" in
    *clang-cl*) printf 'clang-cl\n'; return 0 ;;
  esac
  if printf '%s\n' "$name" | grep -Eq '^clang(\+\+)?(-[0-9]+(\.[0-9]+)*)?$'; then
    printf 'clang\n'
    return 0
  fi
  if [ "$name" = 'cl' ]; then
    printf 'msvc\n'
    return 0
  fi
  # macOS 的 /usr/bin/gcc、/usr/bin/g++、/usr/bin/cc、/usr/bin/c++ 实际是 Apple Clang 的别名
  if [ "$IS_MAC" = 1 ]; then
    case "$exe" in
      /usr/bin/*)
        case "$name" in
          gcc|g++|cc|c++) printf 'clang\n'; return 0 ;;
        esac
        ;;
    esac
  fi
  case "$name" in
    gcc|g++|cc|c++|gcc*|g++*|*-gcc*|*-g++*) printf 'gcc\n'; return 0 ;;
  esac
  printf '%s\n' "$name"
}

# ============================================================
# 构建工具发现
# ============================================================
find_cmake_exe() {
  local c
  if c=$(find_in_path cmake); then printf '%s\n' "$c"; return 0; fi
  if [ "$IS_MAC" = 1 ]; then
    for c in /opt/homebrew/bin/cmake /usr/local/bin/cmake /Applications/CMake.app/Contents/bin/cmake; do
      if [ -f "$c" ]; then printf '%s\n' "$c"; return 0; fi
    done
  else
    for c in /usr/local/bin/cmake /usr/bin/cmake /snap/bin/cmake; do
      if [ -f "$c" ]; then printf '%s\n' "$c"; return 0; fi
    done
  fi
  return 1
}

find_ninja_exe() {
  local c
  if c=$(find_in_path ninja); then printf '%s\n' "$c"; return 0; fi
  if [ "$IS_MAC" = 1 ]; then
    for c in /opt/homebrew/bin/ninja /usr/local/bin/ninja; do
      if [ -f "$c" ]; then printf '%s\n' "$c"; return 0; fi
    done
  else
    for c in /usr/local/bin/ninja /usr/bin/ninja; do
      if [ -f "$c" ]; then printf '%s\n' "$c"; return 0; fi
    done
  fi
  return 1
}

# 查找 GCC 工具链（gcc + g++），输出两行：C 编译器、C++ 编译器
find_gcc_pair() {
  local c cxx cname cxxname dir g suffix
  if [ "$IS_MAC" = 1 ]; then
    # macOS 的 /usr/bin/gcc、/usr/bin/g++ 是 Apple Clang 的别名；真正的 GCC 由 Homebrew 以 gcc-<版本> 安装
    for dir in /opt/homebrew/bin /usr/local/bin; do
      [ -d "$dir" ] || continue
      for g in $(ls -1 "$dir" 2>/dev/null | grep -E '^gcc-[0-9]+$' | sort -r); do
        suffix=${g#gcc-}
        cxx="$dir/g++-$suffix"
        if [ -f "$cxx" ]; then
          printf '%s\n%s\n' "$dir/$g" "$cxx"
          return 0
        fi
      done
    done
    return 1
  fi
  for cname in gcc cc; do
    c=$(find_in_path "$cname") || continue
    if [ "$cname" = 'gcc' ]; then cxxname=g++; else cxxname=c++; fi
    dir=$(dirname "$c")
    cxx="$dir/$cxxname"
    if [ -f "$cxx" ]; then
      printf '%s\n%s\n' "$c" "$cxx"
      return 0
    fi
    cxx=$(find_in_path "$cxxname") || continue
    printf '%s\n%s\n' "$c" "$cxx"
    return 0
  done
  return 1
}

# 查找 Clang 工具链（clang + clang++），输出两行：C 编译器、C++ 编译器（可能为空）
find_clang_pair() {
  local c dir leaf cxxleaf cxx
  if c=$(find_in_path clang); then :; else
    c=
    for c in /usr/bin/clang /usr/local/bin/clang /Library/Developer/CommandLineTools/usr/bin/clang; do
      if [ -f "$c" ]; then break; fi
      c=
    done
  fi
  [ -n "$c" ] || return 1
  dir=$(dirname "$c")
  leaf=$(basename "$c")
  cxxleaf=$(printf '%s\n' "$leaf" | sed 's/^clang/clang++/')
  cxx="$dir/$cxxleaf"
  if [ ! -f "$cxx" ]; then
    if cxx=$(find_in_path clang++); then :; else
      printf '%s\n\n' "$c"
      return 0
    fi
  fi
  printf '%s\n%s\n' "$c" "$cxx"
}

# ============================================================
# 构建目录与参数解析
# ============================================================
resolve_build_dir() {
  local abs key cand=''
  if ! is_auto "$BUILD_DIR"; then
    case "$BUILD_DIR" in
      /*) abs=$(abspath "$BUILD_DIR") ;;
      *) abs=$(abspath "$BUILD_DIR" "$ROOT") ;;
    esac
    key=$(norm_key "$abs")
    if [ "$key" = "$(norm_key "$ROOT")" ] || [ "$key" = '/' ]; then
      fail "构建目录不能设为项目根目录或磁盘根目录（避免误清理源码）：$abs"
    fi
    BUILD_DIR_ABS=$abs
    return 0
  fi

  # 自动模式：收集常见位置的 CMakeCache.txt，按与本次选择的匹配程度排序
  local list tmp d sub1 sub2 leaf
  tmp=$(new_temp) || fail '无法创建临时文件'
  : > "$tmp"
  for d in "$ROOT"/*/; do
    [ -d "$d" ] || continue
    d=${d%/}
    leaf=$(lower "$(basename "$d")")
    case "$leaf" in
      build*|out)
        printf '%s\n' "$d" >> "$tmp"
        # 支持 build/vs_build、build/debug、out/build/<preset> 等二级目录
        for sub1 in "$d"/*/; do
          [ -d "$sub1" ] || continue
          sub1=${sub1%/}
          printf '%s\n' "$sub1" >> "$tmp"
          case "$leaf" in
            build|out)
              for sub2 in "$sub1"/*/; do
                [ -d "$sub2" ] || continue
                printf '%s\n' "${sub2%/}" >> "$tmp"
              done
              ;;
          esac
        done
        ;;
    esac
  done

  local req_gen='' req_comp='' score fam gen_val cxxv cv t
  local best_score='' best_time='' best_dir=''
  if ! is_auto "$GENERATOR"; then req_gen=$GENERATOR; fi
  if ! is_auto "$COMPILER"; then req_comp=$COMPILER; fi
  best_score=-2147483647
  best_time=-1
  while IFS= read -r cand; do
    [ -d "$cand" ] || continue
    [ -f "$cand/CMakeCache.txt" ] || continue
    score=0
    gen_val=$(cache_read "$cand/CMakeCache.txt" CMAKE_GENERATOR)
    if [ -n "$req_gen" ]; then
      if [ "$(lower "$gen_val")" = "$(lower "$req_gen")" ]; then score=$((score + 100)); else score=$((score - 100)); fi
    fi
    cxxv=$(cache_read "$cand/CMakeCache.txt" CMAKE_CXX_COMPILER)
    cv=$(cache_read "$cand/CMakeCache.txt" CMAKE_C_COMPILER)
    fam=$(compiler_family "${cxxv:-$cv}")
    if [ -n "$req_comp" ]; then
      if [ "$(lower "$fam")" = "$(lower "$req_comp")" ]; then score=$((score + 50)); else score=$((score - 50)); fi
    fi
    case "$(lower "$gen_val")" in
      'visual studio'*|*multi-config*) score=$((score + 20)) ;;
      *)
        if [ "$(cache_read "$cand/CMakeCache.txt" CMAKE_BUILD_TYPE)" = "$BUILD_TYPE" ]; then score=$((score + 20)); fi
        ;;
    esac
    t=$(file_mtime "$cand/CMakeCache.txt")
    if [ "$score" -gt "$best_score" ] || { [ "$score" -eq "$best_score" ] && [ "$t" -gt "$best_time" ]; }; then
      best_score=$score
      best_time=$t
      best_dir=$cand
    fi
  done < "$tmp"

  if [ -n "$best_dir" ]; then
    BUILD_DIR_ABS=$(abspath "$best_dir")
  else
    BUILD_DIR_ABS="$ROOT/build"
  fi
}

# 生成器与编译器组合是否兼容
gen_comp_match() {
  local g c
  if [ -z "$2" ] || [ "$(lower "$2")" = 'auto' ]; then return 0; fi
  c=$(lower "$2")
  g=$(lower "$1")
  case "$c" in
    gcc|clang) ;;
    *) return 1 ;;
  esac
  case "$g" in
    'visual studio'*|'nmake makefiles'|'mingw makefiles') return 1 ;;
    xcode)
      if [ "$IS_MAC" = 1 ] && { [ "$c" = 'gcc' ] || [ "$c" = 'clang' ]; }; then return 0; fi
      return 1
      ;;
  esac
  case "$c" in
    gcc)
      case "$g" in
        ninja|'ninja multi-config'|'mingw makefiles'|'unix makefiles') return 0 ;;
      esac
      ;;
    clang)
      case "$g" in
        ninja|'ninja multi-config'|'mingw makefiles'|'unix makefiles'|xcode) return 0 ;;
      esac
      ;;
  esac
  return 1
}

resolve_generator_and_compiler() {
  local cached_gen cached_fam cached_tf ccxx ccomp explicit_comp=''

  # 显式指定的编译器须适用于当前系统（msvc / clang-cl 仅 Windows）
  if ! is_auto "$COMPILER"; then
    case "$(lower "$COMPILER")" in
      msvc|clang-cl)
        fail "编译器 ${COMPILER} 仅支持 Windows; ${PLATFORM_LABEL} 可选: gcc / clang (或 auto)"
        ;;
    esac
    explicit_comp=$COMPILER
  fi

  cached_gen=$(cache_get CMAKE_GENERATOR)
  ccxx=$(cache_get CMAKE_CXX_COMPILER)
  ccomp=$(cache_get CMAKE_C_COMPILER)
  cached_fam=$(compiler_family "${ccxx:-$ccomp}")
  # 缓存指向的编译器文件已不存在（如工具链被卸载）时视为缓存失效，按无缓存处理重新检测编译器
  cached_raw=${ccxx:-$ccomp}
  if [ -n "$cached_fam" ] && [ -n "$cached_raw" ] && [ ! -f "$cached_raw" ]; then
    detail "缓存编译器 $cached_raw 已不存在，忽略缓存编译器并重新检测"
    cached_fam=
  fi

  # 缓存生成器若与显式指定的编译器不兼容（例如显式选 gcc 但缓存是 VS 生成器），不沿用该生成器
  if is_auto "$GENERATOR"; then
    if [ -n "$cached_gen" ] && gen_comp_match "$cached_gen" "$explicit_comp"; then
      GENERATOR=$cached_gen
      detail "自动沿用缓存生成器：$GENERATOR"
    else
      if [ -n "$cached_gen" ]; then
        detail "缓存生成器 $cached_gen 与指定编译器 $explicit_comp 不匹配，改用兼容的生成器"
      fi
      if find_ninja_exe >/dev/null 2>&1; then GENERATOR='Ninja'; else GENERATOR='Unix Makefiles'; fi
      detail "自动选择生成器：$GENERATOR"
    fi
  fi

  if is_auto "$COMPILER"; then
    case "$(lower "$cached_fam")" in
      msvc|clang-cl|gcc|clang)
        if gen_comp_match "$GENERATOR" "$cached_fam"; then
          COMPILER=$cached_fam
          detail "自动沿用缓存编译器：$COMPILER"
        fi
        ;;
    esac
    if is_auto "$COMPILER"; then
      # macOS 默认 Apple Clang，Linux 优先 GCC，其次 Clang
      if [ "$IS_MAC" = 1 ]; then
        if find_clang_pair >/dev/null 2>&1; then COMPILER='clang'
        elif find_gcc_pair >/dev/null 2>&1; then COMPILER='gcc'
        else COMPILER='clang'; fi
      else
        if find_gcc_pair >/dev/null 2>&1; then COMPILER='gcc'
        elif find_clang_pair >/dev/null 2>&1; then COMPILER='clang'
        else COMPILER='gcc'; fi
      fi
      detail "根据当前系统自动选择编译器：$COMPILER"
    fi
  fi

  # 沿用缓存中的工具链文件
  if [ -z "$TOOLCHAIN_FILE" ]; then
    cached_tf=$(cache_get CMAKE_TOOLCHAIN_FILE)
    if [ -n "$cached_tf" ]; then
      TOOLCHAIN_FILE=$cached_tf
      detail "自动沿用缓存工具链文件：$TOOLCHAIN_FILE"
    fi
  fi
}

is_qt_prefix() { [ -d "$1/lib/cmake/Qt5" ] || [ -d "$1/lib/cmake/Qt6" ]; }

# bash 3.2(macOS /bin/sh)解析 $(...) 内的 case...esac 会误报 `;;`,
# 因此把匹配逻辑放在函数内的子 shell,命令替换中只保留函数调用。
pick_qt_kit_from() {
  (
    set -f
    while IFS= read -r kit; do
      [ -n "$kit" ] || continue
      leaf=$(lower "$(basename "$kit")")
      for pat in $2; do
        case "$leaf" in
          $pat) printf '%s\n' "$kit"; break ;;
        esac
      done
    done < "$1"
  ) | sort -r | head -n 1
}

resolve_qt_dir() {
  local val key kit_root p f uses_qt qr base child cbase sub kit
  RESOLVED_QT_SET=1
  RESOLVED_QT=
  case "$QT_DIR" in
    ''|-) return 0 ;;
  esac
  if [ "$(lower "$QT_DIR")" != 'auto' ]; then
    RESOLVED_QT=$QT_DIR
    return 0
  fi

  for key in QT_DIR Qt5_DIR Qt6_DIR; do
    val=$(cache_get "$key")
    if [ -n "$val" ] && [ -d "$val" ]; then
      # .../<kit>/lib/cmake/Qt5 -> <kit>
      kit_root=$(dirname "$(dirname "$(dirname "$val")")")
      if [ -d "$kit_root/lib/cmake" ]; then
        detail "自动沿用缓存 Qt 路径：$kit_root"
        RESOLVED_QT=$kit_root
        return 0
      fi
    fi
  done

  val=$(cache_get CMAKE_PREFIX_PATH)
  local rest_p=$val item
  while [ -n "$rest_p" ]; do
    case "$rest_p" in
      *';'*) item=${rest_p%%;*}; rest_p=${rest_p#*;} ;;
      *) item=$rest_p; rest_p= ;;
    esac
    item=$(printf '%s' "$item" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')
    case "$item" in
      *[Qq][Tt]*)
        if [ -d "$item/lib/cmake" ]; then
          detail "自动沿用缓存前缀路径中的 Qt：$item"
          RESOLVED_QT=$item
          return 0
        fi
        ;;
    esac
  done

  # 检查工程是否引用 Qt（CMakeLists.txt 与 cmake/*.cmake）
  uses_qt=0
  for f in "$ROOT/CMakeLists.txt" "$ROOT"/cmake/*.cmake; do
    [ -f "$f" ] || continue
    if grep -Eiq 'find_package[[:space:]]*\([[:space:]]*Qt[56]|Qt[56]_DIR' "$f" 2>/dev/null; then
      uses_qt=1
      break
    fi
  done
  [ "$uses_qt" = 1 ] || return 0

  local roots_tmp kits_tmp patterns leaf matched cand_roots
  roots_tmp=$(new_temp) || fail '无法创建临时文件'
  kits_tmp=$(new_temp) || fail '无法创建临时文件'
  : > "$roots_tmp"
  : > "$kits_tmp"
  if [ "$IS_MAC" = 1 ]; then
    printf '%s\n' "${QTDIR:-}" "$HOME/Qt" "/opt/Qt" "/Applications/Qt" \
      "/opt/homebrew/opt/qt" "/opt/homebrew/opt/qt@5" "/opt/homebrew/opt/qt@6" \
      "/usr/local/opt/qt" "/usr/local/opt/qt@5" "/usr/local/opt/qt@6" > "$roots_tmp"
  else
    printf '%s\n' "${QTDIR:-}" "$HOME/Qt" "/opt/Qt" "/usr/local/Qt" > "$roots_tmp"
  fi

  # 按系统与编译器选择套件目录命名规则
  if [ "$IS_MAC" = 1 ]; then
    patterns='macos*'
  elif [ "$(lower "$COMPILER")" = 'clang' ]; then
    patterns='clang_64
clang*
linux-clang*
gcc_64
gcc*'
  else
    patterns='gcc_64
gcc*
linux-g++*
clang_64
clang*'
  fi

  while IFS= read -r qr; do
    [ -n "$qr" ] && [ -d "$qr" ] || continue
    base=$(lower "$(basename "$qr")")
    case "$base" in
      qt*)
        # Homebrew / 系统包：根目录本身即为 Qt 前缀
        if is_qt_prefix "$qr"; then
          printf '%s\n' "$qr" >> "$kits_tmp"
          continue
        fi
        ;;
    esac
    for child in "$qr"/*/; do
      [ -d "$child" ] || continue
      child=${child%/}
      if is_qt_prefix "$child"; then
        printf '%s\n' "$child" >> "$kits_tmp"
        continue
      fi
      cbase=$(basename "$child")
      case "$cbase" in
        [0-9]*)
          for sub in "$child"/*/; do
            [ -d "$sub" ] || continue
            sub=${sub%/}
            if is_qt_prefix "$sub"; then printf '%s\n' "$sub" >> "$kits_tmp"; fi
          done
          ;;
      esac
    done
  done < "$roots_tmp"

  # bash 3.2(macOS /bin/sh)在 $(...) 内解析 case...esac 会误报 `;;`,
  # 因此把匹配逻辑移到函数内的子 shell,命令替换中只保留函数调用。
  matched=$(pick_qt_kit_from "$kits_tmp" "$patterns")

  if [ -n "$matched" ]; then
    detail "自动检测到本机 Qt 套件：$matched"
    RESOLVED_QT=$matched
    return 0
  fi
  detail '工程引用了 Qt 但未自动找到 Qt 套件（可在插件设置 qtDir 中指定，或通过 extraArgs 传 CMAKE_PREFIX_PATH）'
  return 0
}

# ============================================================
# 构建工具准备与校验
# ============================================================
prepare_build_tools() {
  local lc gen_lc pair c_path cxx_path valid_gens
  lc=$(lower "$COMPILER")
  case "$lc" in
    gcc|clang) ;;
    *)
      fail "当前系统 (${PLATFORM_LABEL}) 不支持编译器 ${COMPILER}, 可选: gcc / clang (或 auto); msvc / clang-cl 仅适用于 Windows."
      ;;
  esac
  case "$(lower "$BUILD_TYPE")" in
    debug|relwithdebinfo|release|minsizerel) ;;
    *)
      fail "不支持的构建类型 ${BUILD_TYPE}, 可选: Debug / RelWithDebInfo / Release / MinSizeRel"
      ;;
  esac
  if [ "$IS_MAC" = 1 ]; then
    valid_gens='Ninja / Ninja Multi-Config / Unix Makefiles / Xcode'
  else
    valid_gens='Ninja / Ninja Multi-Config / Unix Makefiles'
  fi
  gen_lc=$(lower "$GENERATOR")
  case "$gen_lc" in
    ninja|'ninja multi-config'|'unix makefiles') ;;
    xcode)
      if [ "$IS_MAC" != 1 ]; then
        fail "当前系统 (${PLATFORM_LABEL}) 不支持生成器 ${GENERATOR}, 可选: ${valid_gens}; Visual Studio / NMake / MinGW 生成器仅适用于 Windows."
      fi
      ;;
    *)
      fail "当前系统 (${PLATFORM_LABEL}) 不支持生成器 ${GENERATOR}, 可选: ${valid_gens}; Visual Studio / NMake / MinGW 生成器仅适用于 Windows."
      ;;
  esac
  if ! gen_comp_match "$GENERATOR" "$COMPILER"; then
    case "$lc" in
      gcc) fail "GCC 请配合 Ninja、Ninja Multi-Config 或 Unix Makefiles 生成器 (当前为 ${GENERATOR})." ;;
      clang) fail "Clang 请配合 Ninja、Ninja Multi-Config、Unix Makefiles 或 Xcode 生成器 (当前为 ${GENERATOR})." ;;
    esac
  fi
  if [ "$gen_lc" = 'xcode' ] && ! find_in_path xcodebuild >/dev/null 2>&1; then
    fail 'Xcode 生成器需要完整安装 Xcode（未找到 xcodebuild）。'
  fi

  C_COMPILER_PATH=
  CXX_COMPILER_PATH=
  case "$lc" in
    clang)
      if ! pair=$(find_clang_pair); then
        fail '未找到 clang，请安装 Clang / LLVM 并加入 PATH（macOS：xcode-select --install；Linux：安装 clang）。'
      fi
      c_path=$(printf '%s\n' "$pair" | sed -n 1p)
      cxx_path=$(printf '%s\n' "$pair" | sed -n 2p)
      if [ -z "$cxx_path" ]; then fail "找到 clang 但未找到配套 clang++：$c_path"; fi
      add_to_path "$(dirname "$c_path")"
      add_to_path "$(dirname "$cxx_path")"
      detail "Clang：$c_path"
      C_COMPILER_PATH=$c_path
      CXX_COMPILER_PATH=$cxx_path
      ;;
    gcc)
      if ! pair=$(find_gcc_pair); then
        if [ "$IS_MAC" = 1 ]; then
          fail '未找到 gcc / g++，请安装 GCC（如 brew install gcc）并加入 PATH；macOS 默认可用 clang。'
        fi
        fail '未找到 gcc，请安装 GCC（Linux 可安装 gcc / build-essential）并加入 PATH。'
      fi
      c_path=$(printf '%s\n' "$pair" | sed -n 1p)
      cxx_path=$(printf '%s\n' "$pair" | sed -n 2p)
      add_to_path "$(dirname "$c_path")"
      add_to_path "$(dirname "$cxx_path")"
      detail "GCC：$c_path"
      C_COMPILER_PATH=$c_path
      CXX_COMPILER_PATH=$cxx_path
      ;;
  esac

  if ! CMAKE_EXE=$(find_cmake_exe); then
    fail '未找到 cmake，请安装 CMake 并加入 PATH。'
  fi
  add_to_path "$(dirname "$CMAKE_EXE")"
  detail "CMake：$CMAKE_EXE"

  NINJA_EXE=
  case "$gen_lc" in
    ninja*)
      if ! NINJA_EXE=$(find_ninja_exe); then
        fail '未找到 ninja，请安装 Ninja 并加入 PATH。'
      fi
      add_to_path "$(dirname "$NINJA_EXE")"
      detail "Ninja：$NINJA_EXE"
      ;;
  esac
  if [ "$gen_lc" = 'unix makefiles' ] && ! find_in_path make >/dev/null 2>&1; then
    fail '未找到 make，请安装构建工具（Linux：安装 make / build-essential；macOS：运行 xcode-select --install）。'
  fi
}

# ============================================================
# 清理与配置
# ============================================================
reset_cmake_state() {
  local key count=0 name p pat f dn
  key=$(norm_key "$BUILD_DIR_ABS")
  if [ "$key" = "$(norm_key "$ROOT")" ] || [ "$key" = '/' ]; then
    fail "拒绝清理非独立构建目录：$BUILD_DIR_ABS"
  fi
  title '清理 CMake 缓存状态'
  if [ ! -d "$BUILD_DIR_ABS" ]; then
    detail '构建目录不存在，跳过'
    return 0
  fi

  local target_specific=0
  if [ -n "$TARGET_NAME" ] && [ "$TARGET_NAME" != '-' ] && [ "$(lower "$TARGET_NAME")" != 'all' ]; then
    target_specific=1
  fi

  for name in CMakeCache.txt Makefile cmake_install.cmake compile_commands.json CTestTestfile.cmake .ninja_deps .ninja_log; do
    p="$BUILD_DIR_ABS/$name"
    if [ -f "$p" ]; then
      rm -f -- "$p" 2>/dev/null
      count=$((count + 1))
    fi
  done
  if [ "$target_specific" = 1 ]; then
    for name in "$TARGET_NAME.exp" "$TARGET_NAME.ilk" "$TARGET_NAME.lib" "$TARGET_NAME.pdb"; do
      p="$BUILD_DIR_ABS/$name"
      if [ -f "$p" ]; then
        rm -f -- "$p" 2>/dev/null
        count=$((count + 1))
      fi
    done
  fi

  for pat in '*.ninja' '*.sln' '*.vcxproj' '*.vcxproj.filters' '*.vcxproj.user'; do
    for f in "$BUILD_DIR_ABS"/$pat; do
      if [ -f "$f" ]; then
        rm -f -- "$f" 2>/dev/null
        count=$((count + 1))
      fi
    done
  done
  # Xcode 生成器的工程文件（macOS）
  for pat in '*.xcodeproj' '*.xcworkspace'; do
    for f in "$BUILD_DIR_ABS"/$pat; do
      if [ -d "$f" ]; then
        rm -rf -- "$f" 2>/dev/null
        count=$((count + 1))
      fi
    done
  done

  for dn in CMakeFiles .cmake CMakeScripts Debug Release RelWithDebInfo MinSizeRel; do
    p="$BUILD_DIR_ABS/$dn"
    if [ -d "$p" ]; then
      rm -rf -- "$p" 2>/dev/null
      count=$((count + 1))
    fi
  done
  if [ "$target_specific" = 1 ]; then
    for dn in "$TARGET_NAME.dir" "${TARGET_NAME}_autogen"; do
      p="$BUILD_DIR_ABS/$dn"
      if [ -d "$p" ]; then
        rm -rf -- "$p" 2>/dev/null
        count=$((count + 1))
      fi
    done
  else
    # 目标名为空时，清理 CMake 自动生成的目标子目录（*.dir / *_autogen）
    for pat in '*.dir' '*_autogen'; do
      for f in "$BUILD_DIR_ABS"/$pat; do
        if [ -d "$f" ]; then
          rm -rf -- "$f" 2>/dev/null
          count=$((count + 1))
        fi
      done
    done
  fi
  detail "已删除 $count 项 CMake 生成文件/目录（库文件、assets、config 等其它文件保留）"
}

invoke_do_configure() {
  local is_fresh=0 resqt tf a display='' code=0
  if [ ! -f "$BUILD_DIR_ABS/CMakeCache.txt" ]; then is_fresh=1; fi

  set -- -S "$ROOT" -B "$BUILD_DIR_ABS" -G "$GENERATOR" -DCMAKE_EXPORT_COMPILE_COMMANDS=ON
  case "$(lower "$GENERATOR")" in
    *multi-config*|xcode)
      # 多配置生成器不需要 -DCMAKE_BUILD_TYPE，构建时通过 --config 指定
      ;;
    *)
      set -- "$@" "-DCMAKE_BUILD_TYPE=$BUILD_TYPE"
      ;;
  esac

  # 全新配置（或刚清理完缓存）时显式指定编译器与 ninja 程序，避免 CMake 猜错工具链
  if [ "$is_fresh" = 1 ]; then
    if [ -n "$C_COMPILER_PATH" ] && [ -n "$CXX_COMPILER_PATH" ]; then
      set -- "$@" "-DCMAKE_C_COMPILER=$C_COMPILER_PATH" "-DCMAKE_CXX_COMPILER=$CXX_COMPILER_PATH"
    fi
    case "$(lower "$GENERATOR")" in
      ninja*)
        if [ -n "$NINJA_EXE" ]; then set -- "$@" "-DCMAKE_MAKE_PROGRAM=$NINJA_EXE"; fi
        ;;
    esac
  fi

  if [ "$RESOLVED_QT_SET" != 1 ]; then resolve_qt_dir; fi
  resqt=$RESOLVED_QT
  if [ -n "$resqt" ]; then
    resqt=${resqt%/}
    set -- "$@" "-DCMAKE_PREFIX_PATH=$resqt"
    if [ -d "$resqt/lib/cmake/Qt5" ]; then
      set -- "$@" "-DQT_DIR=$resqt/lib/cmake/Qt5"
    fi
  fi

  if [ -n "$TOOLCHAIN_FILE" ]; then
    tf=$TOOLCHAIN_FILE
    case "$tf" in
      /*) ;;
      *) tf="$ROOT/$tf" ;;
    esac
    if [ ! -f "$tf" ]; then fail "工具链文件不存在：$tf"; fi
    tf=$(abspath "$tf")
    set -- "$@" "-DCMAKE_TOOLCHAIN_FILE=$tf"
  fi

  if [ -n "$EXTRA_ARGS" ]; then
    set -f
    for a in $(printf '%s' "$EXTRA_ARGS"); do
      set -- "$@" "$a"
    done
    set +f
  fi

  for a in "$@"; do
    if [ -z "$display" ]; then display=$a; else display="$display $a"; fi
  done
  title "CMake 配置 (生成器=${GENERATOR}, 编译器=${COMPILER}, 构建类型=${BUILD_TYPE})"
  detail "cmake $display"
  if [ "$DRY_RUN" = 1 ]; then return 0; fi
  "$CMAKE_EXE" "$@"
  code=$?
  if [ "$code" -ne 0 ]; then fail "CMake 配置失败 (退出码 ${code})" "$code"; fi
  ok 'CMake 配置成功'
}

invoke_do_build() {
  local a display='' code=0
  set -- --build "$BUILD_DIR_ABS" --config "$BUILD_TYPE" --parallel
  if [ -n "$TARGET_NAME" ] && [ "$TARGET_NAME" != '-' ] && [ "$(lower "$TARGET_NAME")" != 'all' ]; then
    set -- "$@" --target "$TARGET_NAME"
  fi
  for a in "$@"; do
    if [ -z "$display" ]; then display=$a; else display="$display $a"; fi
  done
  title "开始编译 (${BUILD_TYPE})"
  detail "cmake $display"
  if [ "$DRY_RUN" = 1 ]; then return 0; fi
  "$CMAKE_EXE" "$@"
  code=$?
  if [ "$code" -ne 0 ]; then fail "编译失败 (退出码 ${code})" "$code"; fi
  ok '编译成功'
}

show_params() {
  local target_label qt_label tf_label
  detail "项目目录：$ROOT"
  detail "构建目录：$BUILD_DIR_ABS"
  if [ -n "$TARGET_NAME" ] && [ "$TARGET_NAME" != '-' ] && [ "$(lower "$TARGET_NAME")" != 'all' ]; then
    target_label=$TARGET_NAME
  else
    target_label='全部（自动）'
  fi
  if [ "$QT_DIR" = '-' ]; then
    qt_label='（不传）'
  elif [ -n "$RESOLVED_QT" ]; then
    qt_label=$RESOLVED_QT
  else
    qt_label='（不传）'
  fi
  detail "构建类型=$BUILD_TYPE  生成器=$GENERATOR  编译器=$COMPILER  目标=$target_label"
  if [ -n "$TOOLCHAIN_FILE" ]; then tf_label=$TOOLCHAIN_FILE; else tf_label='（无）'; fi
  detail "工具链文件=$tf_label  Qt=$qt_label"
}

add_reason() {
  if [ -n "$REASONS" ]; then REASONS="${REASONS}; $1"; else REASONS=$1; fi
}

# 工具链（生成器/编译器/工具链文件）与缓存不一致时返回 0，并提示将清理缓存
test_toolchain_changed() {
  local cf="$BUILD_DIR_ABS/CMakeCache.txt" cached_gen cached_fam cached_tf want_tf ck wk ccxx ccomp
  REASONS=
  cache_has_entries "$cf" || return 1
  cached_gen=$(cache_get CMAKE_GENERATOR)
  if [ -n "$cached_gen" ] && [ "$(lower "$cached_gen")" != "$(lower "$GENERATOR")" ]; then
    add_reason "生成器由 ${cached_gen} 变为 ${GENERATOR}"
  fi
  ccxx=$(cache_get CMAKE_CXX_COMPILER)
  ccomp=$(cache_get CMAKE_C_COMPILER)
  cached_fam=$(compiler_family "${ccxx:-$ccomp}")
  if [ -n "$cached_fam" ] && [ "$(lower "$cached_fam")" != "$(lower "$COMPILER")" ]; then
    add_reason "编译器由 ${cached_fam} 变为 ${COMPILER}"
  fi
  # 缓存指向的编译器文件已不存在（如工具链被卸载）：即使编译器类别未变也要重配
  cached_raw=${ccxx:-$ccomp}
  if [ -n "$cached_raw" ] && [ ! -f "$cached_raw" ]; then
    add_reason "缓存编译器 $cached_raw 已不存在"
  fi
  cached_tf=$(cache_get CMAKE_TOOLCHAIN_FILE)
  want_tf=
  if [ -n "$TOOLCHAIN_FILE" ]; then
    want_tf=$TOOLCHAIN_FILE
    case "$want_tf" in
      /*) ;;
      *) want_tf="$ROOT/$want_tf" ;;
    esac
  fi
  ck=
  wk=
  if [ -n "$cached_tf" ]; then ck=$(norm_key "$cached_tf"); fi
  if [ -n "$want_tf" ]; then wk=$(norm_key "$want_tf"); fi
  if [ "$ck" != "$wk" ]; then
    add_reason '工具链文件发生变化'
  fi
  if [ -n "$REASONS" ]; then
    hint "${REASONS}, 自动清理 CMake 缓存后重新配置"
    return 0
  fi
  return 1
}

invoke_build_action() {
  banner 'CMake 构建栏：构建'
  resolve_generator_and_compiler
  resolve_qt_dir
  show_params
  prepare_build_tools
  if test_toolchain_changed; then
    if [ "$DRY_RUN" != 1 ]; then reset_cmake_state; fi
  fi
  invoke_do_configure
  invoke_do_build
}

invoke_configure_fresh_action() {
  banner 'CMake 构建栏：重新配置'
  resolve_generator_and_compiler
  resolve_qt_dir
  show_params
  prepare_build_tools
  if [ "$DRY_RUN" != 1 ]; then reset_cmake_state; fi
  invoke_do_configure
}

invoke_clean_action() {
  local cache_file="$BUILD_DIR_ABS/CMakeCache.txt" a display='' code=0
  banner 'CMake 构建栏：清理'
  detail "构建目录：$BUILD_DIR_ABS  构建类型：$BUILD_TYPE"
  if [ ! -f "$cache_file" ]; then
    hint '构建目录尚未配置，无需清理。'
    return 0
  fi
  if ! CMAKE_EXE=$(find_cmake_exe); then
    fail '未找到 cmake，请安装 CMake 并加入 PATH。'
  fi
  add_to_path "$(dirname "$CMAKE_EXE")"

  set -- --build "$BUILD_DIR_ABS" --config "$BUILD_TYPE" --target clean
  for a in "$@"; do
    if [ -z "$display" ]; then display=$a; else display="$display $a"; fi
  done
  detail "cmake $display"
  if [ "$DRY_RUN" = 1 ]; then return 0; fi
  "$CMAKE_EXE" "$@"
  code=$?
  if [ "$code" -ne 0 ]; then fail "清理失败 (退出码 ${code})" "$code"; fi
  ok '清理完成'
}

# ============================================================
# 可执行文件自动定位（run / stop）
# ============================================================
get_exe_search_dirs() {
  printf '%s\n' "$BUILD_DIR_ABS/$BUILD_TYPE" "$BUILD_DIR_ABS/bin/$BUILD_TYPE" "$BUILD_DIR_ABS/bin" "$BUILD_DIR_ABS"
}

# 文件名去掉最后一个扩展名（无扩展名时原样返回）
file_stem() {
  local n=$1
  case "$n" in
    *.*) printf '%s\n' "${n%.*}" ;;
    *) printf '%s\n' "$n" ;;
  esac
}

is_exe_candidate() {
  local f=$1 base name_lc
  case "$f" in
    */CMakeFiles/*) return 1 ;;
  esac
  base=$(lower "$(file_stem "$(basename "$f")")")
  if printf '%s\n' "$base" | grep -Eq '^(unins[0-9]*|cmake|ctest|cpack|ninja|fixup_bundle|winkit|make|gmake|sh|bash)$|uninstall'; then
    return 1
  fi
  name_lc=$(lower "$(basename "$f")")
  if printf '%s\n' "$name_lc" | grep -Eq '\.(so(\.[0-9]+)*|dylib|a|o|obj|lo|la|d|cmake|txt|json|ninja|log|in|sh|py|pdb|ilk|exp|lib|dsym)$'; then
    return 1
  fi
  [ -f "$f" ] && [ -x "$f" ]
}

# 解析目标可执行文件：结果放在 RESOLVED_EXE。
# 参数 allow_missing 为 1 时，找不到也不报错（可能为空或为预期路径）。
resolve_target_exe() {
  local allow_missing=${1:-0} raw cand dirs_tmp tmp f d n proj_name same_tmp same_n
  local best_f='' best_t=-1 best_bt=0 bt t ecode
  RESOLVED_EXE=

  # 1. 显式 runExe 设置
  if [ -n "$RUN_EXE" ] && [ "$RUN_EXE" != '-' ] && [ "$(lower "$RUN_EXE")" != 'auto' ]; then
    raw=$(printf '%s' "$RUN_EXE" | sed -e "s/<BuildType>/$BUILD_TYPE/g" -e "s/\${BuildType}/$BUILD_TYPE/g" -e "s/\${buildType}/$BUILD_TYPE/g")
    case "$raw" in
      /*)
        if [ -f "$raw" ]; then RESOLVED_EXE=$(abspath "$raw"); return 0; fi
        ;;
      *)
        for cand in "$BUILD_DIR_ABS/$raw" "$ROOT/$raw"; do
          if [ -f "$cand" ]; then RESOLVED_EXE=$(abspath "$cand"); return 0; fi
        done
        ;;
    esac
    if [ "$allow_missing" = 1 ]; then return 1; fi
    fail "未找到 runExe 指定的可执行文件: ${raw} (已按构建目录/项目根目录查找)"
  fi

  # 2. 按目标名查找（支持多级子目录）
  if [ -n "$TARGET_NAME" ] && [ "$TARGET_NAME" != '-' ] && [ "$(lower "$TARGET_NAME")" != 'all' ]; then
    local exe_name=$TARGET_NAME
    dirs_tmp=$(new_temp) || fail '无法创建临时文件'
    get_exe_search_dirs > "$dirs_tmp"
    while IFS= read -r d; do
      if [ -f "$d/$exe_name" ] && [ -x "$d/$exe_name" ]; then
        RESOLVED_EXE=$(abspath "$d/$exe_name")
        return 0
      fi
    done < "$dirs_tmp"
    if [ -d "$BUILD_DIR_ABS" ]; then
      best_f=
      best_t=-1
      while IFS= read -r f; do
        [ -n "$f" ] || continue
        [ -f "$f" ] && [ -x "$f" ] || continue
        t=$(file_mtime "$f")
        if [ -z "$best_f" ] || [ "$t" -gt "$best_t" ]; then
          best_f=$f
          best_t=$t
        fi
      done <<EOF
$(find "$BUILD_DIR_ABS" -type f -name "$exe_name" 2>/dev/null)
EOF
      if [ -n "$best_f" ]; then
        RESOLVED_EXE=$(abspath "$best_f")
        return 0
      fi
    fi
    if [ "$allow_missing" = 1 ]; then
      RESOLVED_EXE="$BUILD_DIR_ABS/$BUILD_TYPE/$exe_name"
      return 0
    fi
    fail "未在构建目录下找到 ${exe_name} (构建目录: ${BUILD_DIR_ABS}, 构建类型: ${BUILD_TYPE}). 请先构建, 或在设置 target / runExe 中指定."
  fi

  # 3. 自动探测构建目录下的可执行文件：优先与项目同名，其次位于当前构建类型目录、最新修改
  dirs_tmp=$(new_temp) || fail '无法创建临时文件'
  tmp=$(new_temp) || fail '无法创建临时文件'
  get_exe_search_dirs > "$dirs_tmp"
  : > "$tmp"
  while IFS= read -r d; do
    [ -d "$d" ] || continue
    for f in "$d"/*; do
      [ -f "$f" ] || continue
      if is_exe_candidate "$f"; then printf '%s\n' "$f" >> "$tmp"; fi
    done
  done < "$dirs_tmp"
  if [ ! -s "$tmp" ] && [ -d "$BUILD_DIR_ABS" ]; then
    find "$BUILD_DIR_ABS" -type f 2>/dev/null | while IFS= read -r f; do
      if is_exe_candidate "$f"; then printf '%s\n' "$f" >> "$tmp"; fi
    done
  fi
  sort -u "$tmp" -o "$tmp" 2>/dev/null
  n=$(wc -l < "$tmp" | tr -d ' ')

  proj_name=$(lower "$(basename "$ROOT")")
  same_tmp=$(new_temp) || fail '无法创建临时文件'
  : > "$same_tmp"
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    if [ "$(lower "$(file_stem "$(basename "$f")")")" = "$proj_name" ]; then
      printf '%s\n' "$f" >> "$same_tmp"
    fi
  done < "$tmp"
  same_n=$(wc -l < "$same_tmp" | tr -d ' ')
  if [ "$same_n" = 1 ]; then
    f=$(cat "$same_tmp")
    detail "自动选择与项目同名可执行文件：$f"
    RESOLVED_EXE=$f
    return 0
  fi

  if [ "$n" = 0 ]; then
    if [ "$allow_missing" = 1 ]; then return 1; fi
    fail "构建目录 $BUILD_DIR_ABS 下未找到可执行文件。请先构建，或在插件设置中指定 target 或 runExe。"
  fi

  best_f=
  best_t=-1
  best_bt=0
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    bt=0
    if printf '%s' "$f" | grep -qF "/$BUILD_TYPE/"; then bt=1; fi
    t=$(file_mtime "$f")
    if [ -z "$best_f" ] || [ "$bt" -gt "$best_bt" ] || { [ "$bt" -eq "$best_bt" ] && [ "$t" -gt "$best_t" ]; }; then
      best_f=$f
      best_t=$t
      best_bt=$bt
    fi
  done < "$tmp"
  if [ "$n" -gt 1 ]; then
    detail "发现 $n 个候选可执行文件，自动选择最新构建的：$(basename "$best_f")（可用设置 target 或 runExe 固定）"
  fi
  RESOLVED_EXE=$best_f
  return 0
}

launch_detached() {
  local exe=$1 dir=$2 app
  if [ "$IS_MAC" = 1 ]; then
    case "$exe" in
      */Contents/MacOS/*)
        app=${exe%/Contents/MacOS/*}
        if [ -d "$app" ]; then
          open -n "$app" </dev/null >/dev/null 2>&1 &
          return 0
        fi
        ;;
    esac
  fi
  (
    cd "$dir" 2>/dev/null || exit 1
    nohup "$exe" </dev/null >/dev/null 2>&1 &
  )
  return 0
}

invoke_run_action() {
  local exe dir
  banner 'CMake 构建栏：运行'
  detail "构建目录：$BUILD_DIR_ABS  构建类型：$BUILD_TYPE"
  resolve_target_exe 0
  exe=$RESOLVED_EXE
  dir=$(dirname "$exe")
  detail "工作目录：$dir"
  if [ "$DRY_RUN" != 1 ]; then
    launch_detached "$exe" "$dir"
    ok "已启动 $(basename "$exe")"
  fi
}

# 批量列出 <pid>|<可执行文件绝对路径>；避免逐进程调用外部 ps（macOS 上 O(N) 次 ps 会耗时数分钟）
list_pid_exe_pairs() {
  if [ -d /proc ]; then
    local pe pid p
    for pe in /proc/[0-9]*; do
      [ -r "$pe/exe" ] || continue
      pid=${pe#/proc/}
      p=$(readlink "$pe/exe" 2>/dev/null) || continue
      p=${p% (deleted)}
      [ -n "$p" ] && printf '%s|%s\n' "$pid" "$p"
    done
  else
    # BSD/macOS: 两次单列 ps 按行号配对（多列 ps 会把 command 截断到 16 字符）
    local pids_f cmds_f pid cmd exe
    pids_f=$(new_temp) || return 1
    cmds_f=$(new_temp) || return 1
    ps -axo pid= 2>/dev/null | tr -d ' ' | grep -E '^[0-9]+$' > "$pids_f" || :
    ps -axo command= 2>/dev/null > "$cmds_f" || :
    paste -d '|' "$pids_f" "$cmds_f" 2>/dev/null | while IFS='|' read -r pid cmd; do
      exe=${cmd%% *}
      case "$exe" in
        /*) printf '%s|%s\n' "$pid" "$exe" ;;
      esac
    done
  fi
}

terminate_process() {
  local pid=$1 i=0
  kill -TERM "$pid" 2>/dev/null || return 1
  while [ "$i" -lt 20 ] && kill -0 "$pid" 2>/dev/null; do
    sleep 0.1 2>/dev/null || sleep 1
    i=$((i + 1))
  done
  if kill -0 "$pid" 2>/dev/null; then
    kill -KILL "$pid" 2>/dev/null
  fi
  return 0
}

invoke_stop_action() {
  local quiet=${1:-0} exe leaf pid p killed=0 skipped=0 pairs_tmp
  banner 'CMake 构建栏：结束进程'
  detail "构建目录：$BUILD_DIR_ABS  构建类型：$BUILD_TYPE"
  resolve_target_exe 1
  exe=$RESOLVED_EXE
  if [ -n "$exe" ]; then
    leaf=$(basename "$exe")
    pairs_tmp=$(new_temp) || fail '无法创建临时文件'
    list_pid_exe_pairs > "$pairs_tmp"
    while IFS='|' read -r pid p; do
      [ "$pid" = "$$" ] && continue
      [ -n "$p" ] || continue
      [ "$(basename "$p")" = "$leaf" ] || continue
      # 结束可执行文件路径位于当前构建目录内、或恰好等于解析后目标程序的进程（runExe 可指向构建目录外，如 bin/App.exe）；
      # 其余同名进程一律跳过，避免误杀已安装或其它目录下的同名程序
      exe_key=$(canonical_key "$exe")
      p_key=$(canonical_key "$p")
      if [ "$p_key" = "$exe_key" ]; then
        if terminate_process "$pid"; then killed=$((killed + 1)); else skipped=$((skipped + 1)); fi
      elif path_within "$p" "$BUILD_DIR_ABS"; then
        case "$p" in
          */CMakeFiles/*)
            skipped=$((skipped + 1))
            ;;
          *)
            if terminate_process "$pid"; then killed=$((killed + 1)); else skipped=$((skipped + 1)); fi
            ;;
        esac
      else
        skipped=$((skipped + 1))
      fi
    done < "$pairs_tmp"
  fi

  if [ "$killed" -eq 0 ]; then
    if [ "$quiet" != 1 ]; then
      if [ "$skipped" -gt 0 ]; then
        hint "检测到 $skipped 个同名进程，但既不在构建目录内、也不是 runExe 指定的程序，已跳过（避免误杀已安装版本）。"
      else
        hint '未检测到正在运行的目标进程。'
      fi
    fi
    return 0
  fi
  ok "已结束 $killed 个目标进程。"
}

# ============================================================
# 参数解析与入口
# ============================================================
parse_args() {
  local key
  while [ $# -gt 0 ]; do
    key=$1
    case "$key" in
      -DryRun) DRY_RUN=1; shift ;;
      -Action|-ProjectRoot|-BuildType|-Generator|-Compiler|-ToolchainFile|-BuildDir|-TargetName|-RunExe|-QtDir|-ExtraArgs)
        [ $# -ge 2 ] || fail "参数 $key 缺少取值"
        case "$key" in
          -Action) ACTION=$2 ;;
          -ProjectRoot) PROJECT_ROOT=$2 ;;
          -BuildType) BUILD_TYPE=$2 ;;
          -Generator) GENERATOR=$2 ;;
          -Compiler) COMPILER=$2 ;;
          -ToolchainFile) TOOLCHAIN_FILE=$2 ;;
          -BuildDir) BUILD_DIR=$2 ;;
          -TargetName) TARGET_NAME=$2 ;;
          -RunExe) RUN_EXE=$2 ;;
          -QtDir) QT_DIR=$2 ;;
          -ExtraArgs) EXTRA_ARGS=$2 ;;
        esac
        shift 2
        ;;
      -Action=*|-ProjectRoot=*|-BuildType=*|-Generator=*|-Compiler=*|-ToolchainFile=*|-BuildDir=*|-TargetName=*|-RunExe=*|-QtDir=*|-ExtraArgs=*)
        key=${key%%=*}
        case "$key" in
          -Action) ACTION=${1#*=} ;;
          -ProjectRoot) PROJECT_ROOT=${1#*=} ;;
          -BuildType) BUILD_TYPE=${1#*=} ;;
          -Generator) GENERATOR=${1#*=} ;;
          -Compiler) COMPILER=${1#*=} ;;
          -ToolchainFile) TOOLCHAIN_FILE=${1#*=} ;;
          -BuildDir) BUILD_DIR=${1#*=} ;;
          -TargetName) TARGET_NAME=${1#*=} ;;
          -RunExe) RUN_EXE=${1#*=} ;;
          -QtDir) QT_DIR=${1#*=} ;;
          -ExtraArgs) EXTRA_ARGS=${1#*=} ;;
        esac
        shift
        ;;
      *)
        fail "未知参数：$1"
        ;;
    esac
  done
  # 兜底：若调用方把未展开的 ${input:...} / ${setting:...} 字面量原样传入，按留空处理
  ACTION=$(strip_ref "$ACTION")
  PROJECT_ROOT=$(strip_ref "$PROJECT_ROOT")
  BUILD_TYPE=$(strip_ref "$BUILD_TYPE")
  GENERATOR=$(strip_ref "$GENERATOR")
  COMPILER=$(strip_ref "$COMPILER")
  TOOLCHAIN_FILE=$(strip_ref "$TOOLCHAIN_FILE")
  BUILD_DIR=$(strip_ref "$BUILD_DIR")
  TARGET_NAME=$(strip_ref "$TARGET_NAME")
  RUN_EXE=$(strip_ref "$RUN_EXE")
  QT_DIR=$(strip_ref "$QT_DIR")
  EXTRA_ARGS=$(strip_ref "$EXTRA_ARGS")
}

main() {
  local start end

  if [ -z "$ACTION" ]; then
    fail '缺少 Action（build / configure / clean / run / stop）'
  fi
  ACTION=$(lower "$ACTION")
  case "$ACTION" in
    build|build-run|configure|clean|run|stop) ;;
    *) fail "未知的 Action：$ACTION" ;;
  esac
  if [ -z "$PROJECT_ROOT" ]; then
    fail '缺少 ProjectRoot（应由 Winc 通过 ${project:root} 传入）'
  fi
  if [ ! -d "$PROJECT_ROOT" ]; then
    fail "项目根目录不存在：$PROJECT_ROOT"
  fi
  ROOT=$(cd "$PROJECT_ROOT" 2>/dev/null && pwd) || fail "无法访问项目根目录：$PROJECT_ROOT"
  if [ ! -f "$ROOT/CMakeLists.txt" ]; then
    fail "项目根目录下没有 CMakeLists.txt：$ROOT"
  fi

  TMP_DIR=$(mktemp -d "${TMPDIR:-/tmp}/cmake-build-bar.XXXXXX" 2>/dev/null) || TMP_DIR=

  resolve_build_dir

  start=$(date +%s)
  case "$ACTION" in
    build)
      invoke_build_action
      ;;
    build-run)
      if [ "$DRY_RUN" != 1 ]; then invoke_stop_action 1; fi
      invoke_build_action
      if [ "$DRY_RUN" != 1 ]; then
        invoke_run_action
      else
        detail '（DryRun）编译通过后执行运行步骤'
      fi
      ;;
    configure)
      invoke_configure_fresh_action
      ;;
    clean)
      invoke_clean_action
      ;;
    run)
      invoke_run_action
      ;;
    stop)
      invoke_stop_action 0
      ;;
  esac
  end=$(date +%s)
  printf '  %s耗时 %d 秒%s\n' "$C_DETAIL" "$((end - start))" "$C_RESET"
  cleanup_temps
  exit 0
}

parse_args "$@"
main
