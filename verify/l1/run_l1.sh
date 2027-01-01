#!/bin/sh
# run_l1.sh — L1 契约层用例集(桩工具,完全确定性;方案 §4.2)
#
# 用法: run_l1.sh <plugin-dir> <out-dir>
# 依赖: sh / git / python3;所有工具调用走 verify/stubs 的桩,不需要真实工具链,
#       因此同一套用例可在 linux-gnu / linux-busybox / linux-clang / macos-14 /
#       windows(bash) 上逐字运行。
# 产出: ndjson 追加到 VERIFY_NDJSON;沙箱在 <out-dir>/l1-sandbox/(运行后清理)。
# 本层执行 sh 脚本(ps1 脚本的 L1 用例由 windows profile 的 PowerShell harness 承担)。
set -u

PLUGIN_DIR=$(cd "$1" && pwd)
OUT_DIR="$2"
VERIFY_DIR=$(cd "$(dirname "$0")/.." && pwd)
NDJSON=${VERIFY_NDJSON:?VERIFY_NDJSON required}
mkdir -p "$OUT_DIR"

PY=$(command -v python3 || command -v python)
STUB="$VERIFY_DIR/stubs/stub.sh"
SB="$OUT_DIR/l1-sandbox"

PLUGIN_ID=$("$PY" - "$PLUGIN_DIR/plugin.json" <<'PYEOF'
import json, sys
print(json.load(open(sys.argv[1], encoding="utf-8"))["id"])
PYEOF
) || exit 2

if printf '%s' "$PLUGIN_ID" | grep -q android; then
  PLUGIN=android; SCRIPT="$PLUGIN_DIR/scripts/android-build.sh"
else
  PLUGIN=cmake; SCRIPT="$PLUGIN_DIR/scripts/cmake-build.sh"
fi

# NATIVE 按各自脚本的真实映射镜像:
# android-build.sh:Darwin→macos / Linux→linux / 其它(MSYS 等)→unknown
# cmake-build.sh:Darwin*→macOS / 其它→Linux(保证脚本仍可运行)
case "$(uname -s)" in
  Darwin) ANATIVE=macos; CNATIVE=macos ;;
  Linux)  ANATIVE=linux;  CNATIVE=linux ;;
  *)      ANATIVE=unknown; CNATIVE=linux ;;
esac

# ---- 沙箱 -------------------------------------------------------------------
rm -rf "$SB"
BINDIR="$SB/bin"; mkdir -p "$BINDIR"
export SB BINDIR
for _t in cmake gcc g++ clang clang++ ninja make xcodebuild; do
  cp "$STUB" "$BINDIR/$_t"
done
chmod +x "$BINDIR"/*

FAIL_COUNT=0
emit() { # <id> <status> <duration_ms> [note]
  "$PY" "$VERIFY_DIR/lib/emit.py" "$NDJSON" "$1" "$2" "$3" "${4:-}"
  if [ "$2" = "fail" ]; then FAIL_COUNT=$((FAIL_COUNT + 1)); fi
}

# run_script <action> <0|1 dryrun> [VAR=VAL ...]
# 基线 env 之外的可变项通过附加赋值传入(env 后者覆盖前者);
# 输出固定写 $SB/last.out / $SB/last.err,退出码存 RC。
run_script() {
  _action=$1; _dry=$2; shift 2
  if [ "$_dry" = "1" ]; then
    env PATH="$BINDIR:$PATH" "$@" sh "$SCRIPT" \
      -ProjectRoot "$PROJ" -Action "$_action" -DryRun \
      >"$SB/last.out" 2>"$SB/last.err"
  else
    env PATH="$BINDIR:$PATH" "$@" sh "$SCRIPT" \
      -ProjectRoot "$PROJ" -Action "$_action" \
      >"$SB/last.out" 2>"$SB/last.err"
  fi
  RC=$?
}

# ---- 夹具 -------------------------------------------------------------------
fix_android() { # $1=proj-dir [flavors: none|single|multi]
  _d=$1; _flavors=${2:-none}
  mkdir -p "$_d/app"
  cp "$STUB" "$_d/gradlew"; chmod +x "$_d/gradlew"
  printf "include ':app'\n" > "$_d/settings.gradle"
  {
    printf "android {\n  namespace 'com.example.app'\n"
    if [ "$_flavors" = "multi" ]; then
      printf "  productFlavors { free {}; paid {} }\n"
    elif [ "$_flavors" = "single" ]; then
      printf "  productFlavors { free {} }\n"
    fi
    printf "}\n"
  } > "$_d/app/build.gradle"
}

fix_cmake() { # $1=proj-dir [cache: none|<build-dir-name>]
  _d=$1; _cache=${2:-none}
  mkdir -p "$_d"
  printf "cmake_minimum_required(VERSION 3.20)\nproject(demo C)\nadd_executable(demo main.c)\n" > "$_d/CMakeLists.txt"
  printf "int main(void){return 0;}\n" > "$_d/main.c"
  if [ "$_cache" != "none" ]; then
    mkdir -p "$_d/$_cache"
    printf "CMAKE_GENERATOR:INTERNAL=Ninja\n" > "$_d/$_cache/CMakeCache.txt"
  fi
}

# android 基线 env(HOST_OS 不在基线里,由用例显式传或省略)
ANDROID_BASE_ENV="ANDROID_BAR_BUILD_TYPE=Debug ANDROID_BAR_MODULE= ANDROID_BAR_PACKAGE= ANDROID_BAR_ACTIVITY= ANDROID_BAR_FLAVOR="
# cmake 基线 env
CMAKE_BASE_ENV="CMAKE_BAR_BUILD_TYPE=Debug CMAKE_BAR_GENERATOR=Ninja CMAKE_BAR_COMPILER=gcc CMAKE_BAR_TOOLCHAIN_FILE= CMAKE_BAR_BUILD_DIR=auto CMAKE_BAR_TARGET=all CMAKE_BAR_RUN_EXE=auto CMAKE_BAR_QT_DIR=auto CMAKE_BAR_EXTRA_ARGS="

now_ms() { "$PY" -c 'import time; print(int(time.time() * 1000))'; }

# 断言收集:当前用例的问题列表(以空行分隔多条)
PROBLEMS=""
expect_rc() { [ "$RC" = "$1" ] || PROBLEMS="$PROBLEMS
  - 退出码 $RC != $1"; }
expect_grep_out() { grep -q -- "$1" "$SB/last.out" || PROBLEMS="$PROBLEMS
  - 输出缺少: $1"; }
expect_grep_err() { grep -q -- "$1" "$SB/last.err" || PROBLEMS="$PROBLEMS
  - stderr 缺少: $1"; }
expect_no_ansi_out() { grep -q "$(printf '\033')" "$SB/last.out" && PROBLEMS="$PROBLEMS
  - stdout 含 ANSI 转义"; }
expect() { # <desc> <命令...>
  _desc=$1; shift
  if "$@" >/dev/null 2>&1; then :; else
    PROBLEMS="$PROBLEMS
  - $_desc"
  fi
}

finish_case() { # <id> <t0> <ok-note>
  _t1=$(now_ms)
  mkdir -p "$OUT_DIR/l1-logs"
  cp "$SB/last.out" "$OUT_DIR/l1-logs/$1.out" 2>/dev/null
  cp "$SB/last.err" "$OUT_DIR/l1-logs/$1.err" 2>/dev/null
  if [ -z "$PROBLEMS" ]; then
    emit "$1" pass "$((_t1 - $2))" "$3"
    echo "PASS $1: $3"
  else
    emit "$1" fail "$((_t1 - $2))" "断言失败(详见日志)"
    echo "FAIL $1:$PROBLEMS"
  fi
  PROBLEMS=""
}

# ============================================================
# X-L1-01 HOST_OS 显式传入 → 按传入平台分支执行
# ============================================================
_t0=$(now_ms)
if [ "$PLUGIN" = "android" ]; then
  PROJ="$SB/x01"; fix_android "$PROJ"
  run_script build 1 $ANDROID_BASE_ENV ANDROID_BAR_HOST_OS=linux
  expect_rc 0
  expect_grep_out "平台：linux"
else
  PROJ="$SB/x01"; fix_cmake "$PROJ"
  run_script configure 1 $CMAKE_BASE_ENV CMAKE_BAR_HOST_OS=linux CMAKE_BAR_COMPILER=auto CMAKE_BAR_GENERATOR=auto
  expect_rc 0
  expect_grep_out "编译器=gcc"
fi
finish_case X-L1-01 "$_t0" "显式 HOST_OS=linux 按 linux 分支执行"

# ============================================================
# X-L1-02 HOST_OS 缺失 → 回退自动检测
# ============================================================
_t0=$(now_ms)
if [ "$PLUGIN" = "android" ]; then
  PROJ="$SB/x02"; fix_android "$PROJ"
  run_script build 1 $ANDROID_BASE_ENV
  expect_rc 0
  expect_grep_out "平台：$ANATIVE"
else
  PROJ="$SB/x02"; fix_cmake "$PROJ"
  run_script configure 1 $CMAKE_BASE_ENV CMAKE_BAR_COMPILER=auto CMAKE_BAR_GENERATOR=auto
  expect_rc 0
  if [ "$CNATIVE" = "macos" ]; then expect_grep_out "编译器=clang"; else expect_grep_out "编译器=gcc"; fi
fi
finish_case X-L1-02 "$_t0" "HOST_OS 缺失回退自动检测($ANATIVE / $CNATIVE)"

# ============================================================
# X-L1-03 HOST_OS 未知值 → 不崩溃(android 降级 / cmake 回落)
# ============================================================
_t0=$(now_ms)
if [ "$PLUGIN" = "android" ]; then
  PROJ="$SB/x03"; fix_android "$PROJ"
  run_script build 1 $ANDROID_BASE_ENV ANDROID_BAR_HOST_OS=weirdos
  expect_rc 0
  # 未知 HOST_OS 的既定策略:回落 uname 检测(Linux→linux、Darwin→macos、
  # 不可识别(如 Git Bash/MSYS)→unknown 且不猜 OS 专属 SDK 目录),全程不崩溃
  expect_grep_out "平台：$ANATIVE"
  if [ "$ANATIVE" = "unknown" ]; then
    expect "未知平台误猜 OS 专属 SDK 目录" sh -c '! grep -qE "Library/Android|Android/Sdk" "$SB/last.out"'
  fi
else
  PROJ="$SB/x03"; fix_cmake "$PROJ"
  run_script configure 1 $CMAKE_BASE_ENV CMAKE_BAR_HOST_OS=weirdos CMAKE_BAR_COMPILER=auto CMAKE_BAR_GENERATOR=auto
  expect_rc 0
  if [ "$CNATIVE" = "macos" ]; then expect_grep_out "编译器=clang"; else expect_grep_out "编译器=gcc"; fi
fi
finish_case X-L1-03 "$_t0" "unknown 平台:降级/回落,不崩溃"

# ============================================================
# X-L1-04 未展开 ${setting:...} 字面量 → 按空值兜底
# ============================================================
_t0=$(now_ms)
if [ "$PLUGIN" = "android" ]; then
  PROJ="$SB/x04"; fix_android "$PROJ"
  run_script build 1 $ANDROID_BASE_ENV ANDROID_BAR_HOST_OS=linux "ANDROID_BAR_MODULE=\${setting:moduleName}"
  expect_rc 0
  expect_grep_out "模块=app"
else
  PROJ="$SB/x04"; fix_cmake "$PROJ"
  run_script configure 1 $CMAKE_BASE_ENV CMAKE_BAR_HOST_OS=linux "CMAKE_BAR_BUILD_DIR=\${setting:buildDir}"
  expect_rc 0
  expect "字面量未兜底为默认构建目录" sh -c 'tail -n +2 "$SB/last.out" | grep -q "构建目录：.*build$"'
fi
finish_case X-L1-04 "$_t0" "未展开字面量按空值兜底"

# ============================================================
# X-L1-05 含空格工程根路径
# ============================================================
_t0=$(now_ms)
if [ "$PLUGIN" = "android" ]; then
  PROJ="$SB/x05 space"; fix_android "$PROJ"
  run_script build 1 $ANDROID_BASE_ENV ANDROID_BAR_HOST_OS=linux
  expect_rc 0
else
  PROJ="$SB/x05 space"; fix_cmake "$PROJ"
  run_script configure 1 $CMAKE_BASE_ENV CMAKE_BAR_HOST_OS=linux
  expect_rc 0
fi
expect "输出丢失空格路径" sh -c "grep -qF \"$PROJ\" \"$SB/last.out\""
finish_case X-L1-05 "$_t0" "含空格路径全程正确引用"

# ============================================================
# X-L1-06 重定向输出无 ANSI;NO_COLOR=1 同样纯文本
# ============================================================
_t0=$(now_ms)
if [ "$PLUGIN" = "android" ]; then
  PROJ="$SB/x06"; fix_android "$PROJ"
  run_script build 1 $ANDROID_BASE_ENV ANDROID_BAR_HOST_OS=linux
  expect_no_ansi_out
  run_script build 1 $ANDROID_BASE_ENV ANDROID_BAR_HOST_OS=linux NO_COLOR=1
  expect_no_ansi_out
else
  PROJ="$SB/x06"; fix_cmake "$PROJ"
  run_script configure 1 $CMAKE_BASE_ENV CMAKE_BAR_HOST_OS=linux
  expect_no_ansi_out
  run_script configure 1 $CMAKE_BASE_ENV CMAKE_BAR_HOST_OS=linux NO_COLOR=1
  expect_no_ansi_out
fi
finish_case X-L1-06 "$_t0" "重定向与 NO_COLOR 输出均为纯文本"

# ============================================================
# X-L1-07 错误通道:校验失败 → stderr + exit 1;DryRun → stdout
# ============================================================
_t0=$(now_ms)
if [ "$PLUGIN" = "android" ]; then
  PROJ="$SB/x07"; fix_android "$PROJ"
  run_script build 1 $ANDROID_BASE_ENV ANDROID_BAR_HOST_OS=linux ANDROID_BAR_BUILD_TYPE=beta
  expect_rc 1
  expect_grep_err "\[错误\]"
  run_script build 1 $ANDROID_BASE_ENV ANDROID_BAR_HOST_OS=linux
  expect_rc 0
  [ -s "$SB/last.out" ] || PROBLEMS="$PROBLEMS
  - DryRun 输出(stdout)为空"
else
  PROJ="$SB/x07"; fix_cmake "$PROJ"
  run_script configure 1 $CMAKE_BASE_ENV CMAKE_BAR_HOST_OS=linux CMAKE_BAR_COMPILER=msvc
  expect_rc 1
  expect_grep_err "\[错误\]"
  run_script configure 1 $CMAKE_BASE_ENV CMAKE_BAR_HOST_OS=linux
  expect_rc 0
  [ -s "$SB/last.out" ] || PROBLEMS="$PROBLEMS
  - DryRun 输出(stdout)为空"
fi
finish_case X-L1-07 "$_t0" "校验失败→stderr+exit1;DryRun→stdout"

# ============================================================
# X-L1-08 退出码透传(桩退出 42 → 脚本 exit 42)
# ============================================================
_t0=$(now_ms)
if [ "$PLUGIN" = "android" ]; then
  PROJ="$SB/x08"; fix_android "$PROJ"
  run_script build 0 $ANDROID_BASE_ENV ANDROID_BAR_HOST_OS=linux STUB_EXIT=42
else
  PROJ="$SB/x08"; fix_cmake "$PROJ"
  run_script build 0 $CMAKE_BASE_ENV CMAKE_BAR_HOST_OS=linux STUB_EXIT=42
fi
expect_rc 42
finish_case X-L1-08 "$_t0" "工具退出码 42 原样透传"

# ============================================================
# X-L1-09 DryRun 幂等(cmake 剔除耗时行后逐字节一致)
# ============================================================
_t0=$(now_ms)
if [ "$PLUGIN" = "android" ]; then
  PROJ="$SB/x09"; fix_android "$PROJ"
  run_script build 1 $ANDROID_BASE_ENV ANDROID_BAR_HOST_OS=linux
  cp "$SB/last.out" "$SB/id1"
  run_script build 1 $ANDROID_BASE_ENV ANDROID_BAR_HOST_OS=linux
  cp "$SB/last.out" "$SB/id2"
else
  PROJ="$SB/x09"; fix_cmake "$PROJ"
  run_script configure 1 $CMAKE_BASE_ENV CMAKE_BAR_HOST_OS=linux
  grep -v "耗时" "$SB/last.out" > "$SB/id1"
  run_script configure 1 $CMAKE_BASE_ENV CMAKE_BAR_HOST_OS=linux
  grep -v "耗时" "$SB/last.out" > "$SB/id2"
fi
mkdir -p "$OUT_DIR/l1-logs"
cp "$SB/id1" "$OUT_DIR/l1-logs/X-L1-09-id1.txt" 2>/dev/null
cp "$SB/id2" "$OUT_DIR/l1-logs/X-L1-09-id2.txt" 2>/dev/null
expect "两次 DryRun 输出不一致" cmp -s "$SB/id1" "$SB/id2"
finish_case X-L1-09 "$_t0" "DryRun 幂等"

# ============================================================
# 插件专项用例
# ============================================================
if [ "$PLUGIN" = "android" ]; then
  # A-L1-02 buildType 大小写归一化(A1 回归)
  PROJ="$SB/a02"; fix_android "$PROJ"
  _t0=$(now_ms)
  run_script build 1 $ANDROID_BASE_ENV ANDROID_BAR_HOST_OS=linux ANDROID_BAR_BUILD_TYPE=debug
  expect_rc 0
  expect_grep_out ":app:assembleDebug"
  finish_case A-L1-02 "$_t0" "buildType 小写归一化为 Debug"

  # A-L1-03 非法 buildType 明确报错
  PROJ="$SB/a03"; fix_android "$PROJ"
  _t0=$(now_ms)
  run_script build 1 $ANDROID_BASE_ENV ANDROID_BAR_HOST_OS=linux ANDROID_BAR_BUILD_TYPE=beta
  expect_rc 1
  expect_grep_err "Debug"
  finish_case A-L1-03 "$_t0" "非法 buildType 明确报错并列出合法值"

  # A-L1-04 多 flavor fail-fast 并列出 flavor 清单(A2 回归)
  PROJ="$SB/a04"; fix_android "$PROJ" multi
  _t0=$(now_ms)
  run_script build 1 $ANDROID_BASE_ENV ANDROID_BAR_HOST_OS=linux
  expect_rc 1
  expect_grep_err "free"
  expect_grep_err "paid"
  finish_case A-L1-04 "$_t0" "多 flavor 未选 → fail-fast + flavor 清单"

  # A-L1-05 单 flavor 自动选择
  PROJ="$SB/a05"; fix_android "$PROJ" single
  _t0=$(now_ms)
  run_script build 1 $ANDROID_BASE_ENV ANDROID_BAR_HOST_OS=linux
  expect_rc 0
  expect_grep_out ":app:assembleFreeDebug"
  finish_case A-L1-05 "$_t0" "单 flavor 自动拼接 assembleFreeDebug"
else
  # C-L1-01 构建目录评分(缓存命中优先)
  PROJ="$SB/c01"; fix_cmake "$PROJ" build-a
  _t0=$(now_ms)
  run_script configure 1 $CMAKE_BASE_ENV CMAKE_BAR_HOST_OS=linux CMAKE_BAR_GENERATOR=auto
  expect_rc 0
  expect "未选用含 CMakeCache 的 build-a" sh -c 'grep -q "构建目录：.*build-a" "$SB/last.out"'
  finish_case C-L1-01 "$_t0" "CMakeCache 候选评分命中 build-a"

  # C-L1-03 生成器×编译器兼容矩阵(非法组合拒绝)
  PROJ="$SB/c03"; fix_cmake "$PROJ"
  _t0=$(now_ms)
  run_script configure 1 $CMAKE_BASE_ENV CMAKE_BAR_HOST_OS=linux CMAKE_BAR_COMPILER=msvc
  expect_rc 1
  _r1=$RC
  run_script configure 1 $CMAKE_BASE_ENV CMAKE_BAR_HOST_OS=linux CMAKE_BAR_GENERATOR="Visual Studio 17 2022"
  expect_rc 1
  _r2=$RC
  run_script configure 1 $CMAKE_BASE_ENV CMAKE_BAR_HOST_OS=linux CMAKE_BAR_COMPILER=gcc CMAKE_BAR_GENERATOR=Ninja
  expect_rc 0
  [ "$_r1" = "1" ] || PROBLEMS="$PROBLEMS
  - msvc on linux 退出码 $_r1 != 1"
  [ "$_r2" = "1" ] || PROBLEMS="$PROBLEMS
  - VS 生成器 on linux 退出码 $_r2 != 1"
  finish_case C-L1-03 "$_t0" "非法组合拒绝(msvc/VS on Linux);合法组合通过"

  # C-L1-04 编译器优先序(linux gcc→clang;macos clang→gcc)
  PROJ="$SB/c04"; fix_cmake "$PROJ"
  _t0=$(now_ms)
  run_script configure 1 $CMAKE_BASE_ENV CMAKE_BAR_HOST_OS=linux CMAKE_BAR_COMPILER=auto CMAKE_BAR_GENERATOR=auto
  expect_grep_out "编译器=gcc"
  run_script configure 1 $CMAKE_BASE_ENV CMAKE_BAR_HOST_OS=macos CMAKE_BAR_COMPILER=auto CMAKE_BAR_GENERATOR=auto
  expect_grep_out "编译器=clang"
  finish_case C-L1-04 "$_t0" "优先序:linux gcc→clang;macos clang→gcc"

  # C-L1-14 extraArgs 空格分词
  PROJ="$SB/c14"; fix_cmake "$PROJ"
  _t0=$(now_ms)
  run_script configure 1 $CMAKE_BASE_ENV CMAKE_BAR_HOST_OS=linux CMAKE_BAR_COMPILER=gcc CMAKE_BAR_GENERATOR=Ninja "CMAKE_BAR_EXTRA_ARGS=-DA=1 -DB=2"
  expect_rc 0
  expect "extraArgs 参数 1 丢失" sh -c 'grep -qF -- "-DA=1" "$SB/last.out"'
  expect "extraArgs 参数 2 丢失" sh -c 'grep -qF -- "-DB=2" "$SB/last.out"'
  finish_case C-L1-14 "$_t0" "extraArgs 空格分词正确"
fi

# 沙箱清理
rm -rf "$SB"
[ "$FAIL_COUNT" -eq 0 ] || exit 1
exit 0
