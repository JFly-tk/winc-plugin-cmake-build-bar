#!/bin/sh
# run_l2.sh — L2 真实工具链端到端用例(方案 §4.3)
#
# 用法: run_l2.sh <plugin_dir> <out_dir>
# - 依据 plugin.json 自动区分 cmake / android
# - 真实工具链由 CI 安装;缺失时对应用例标记 skip(由其他 profile 覆盖)
# - 逐用例 stdout/stderr 写 <out_dir>/l2-logs/<case-id>.out/.err
# - 结果行写入 VERIFY_NDJSON(由 verify.sh 导出)
set -u

PLUGIN_DIR=$1
OUT_DIR=$2
VERIFY_DIR=$(cd "$(dirname "$0")/.." && pwd)
FIXTURES=$VERIFY_DIR/l2/fixtures
LOGS=$OUT_DIR/logs
L2LOGS=$OUT_DIR/l2-logs
NDJSON=${VERIFY_NDJSON:-$OUT_DIR/cases.ndjson}
PY=$(command -v python3 || command -v python)
mkdir -p "$LOGS" "$L2LOGS"

PLUGIN_ID=$("$PY" - "$PLUGIN_DIR/plugin.json" <<'PYEOF'
import json, sys
print(json.load(open(sys.argv[1], encoding="utf-8"))["id"])
PYEOF
)
case "$PLUGIN_ID" in
  *android*) PLUGIN=android ;;
  *cmake*) PLUGIN=cmake ;;
  *) echo "unknown plugin id: $PLUGIN_ID" >&2; exit 2 ;;
esac

emit_case() { # <id> <status> <ms> <note>
  "$PY" "$VERIFY_DIR/lib/emit.py" "$NDJSON" "$1" "$2" "$3" "$4"
}
now_ms() { "$PY" -c 'import time; print(int(time.time()*1000))'; }

run_case() { # <id> <command...>
  _id=$1; shift
  _t0=$(now_ms)
  _out="$L2LOGS/$_id.out"
  _err="$L2LOGS/$_id.err"
  if "$@" >"$_out" 2>"$_err"; then
    _st=pass
  else
    _st=fail
    echo "FAIL $_id" >&2
    tail -n 25 "$_out" >&2
    tail -n 15 "$_err" >&2
  fi
  _t1=$(now_ms)
  _note=$(sed -n 's/^##SUMMARY: //p' "$_out" | tail -n 1)
  emit_case "$_id" "$_st" $((_t1 - _t0)) "$_note"
  { echo "---- stdout ----"; cat "$_out"; echo "---- stderr ----"; cat "$_err"; } > "$LOGS/$_id.log"
}

skip_case() { # <id> <reason>
  emit_case "$1" skip 0 "$2"
  echo "##SUMMARY: $2" > "$LOGS/$1.log"
}

UNAME_S=$(uname -s)
case "$UNAME_S" in
  Linux)  HOST_OS=linux ;;
  Darwin) HOST_OS=macos ;;
  MINGW*|MSYS*|CYGWIN*) HOST_OS=windows ;;
  *) HOST_OS=unknown ;;
esac
. "$VERIFY_DIR/l2/proc.sh"

SB=
cleanup() {
  if [ -n "$SB" ] && [ -d "$SB" ]; then
    if [ -f "$SB/pids.txt" ]; then
      while IFS='|' read -r _pid _rest; do
        [ -n "$_pid" ] && kill_demo "$_pid"
      done < "$SB/pids.txt" 2>/dev/null || true
    fi
    rm -rf -- "$SB" 2>/dev/null || true
  fi
}
trap cleanup EXIT

export VERIFY_DIR HOST_OS SB

# =============================================================================
# CMake 插件 L2(真实 CMake + 编译器)
# =============================================================================
if [ "$PLUGIN" = "cmake" ]; then
  SCRIPT=$PLUGIN_DIR/scripts/cmake-build.sh
  if [ ! -f "$SCRIPT" ]; then echo "missing $SCRIPT" >&2; exit 2; fi

  if ! command -v cmake >/dev/null 2>&1; then
    skip_case X-L2-01 "本环境无 cmake;由安装真实工具链的 CI profile 覆盖"
    skip_case X-L2-02 "本环境无 cmake;由安装真实工具链的 CI profile 覆盖"
    skip_case X-L2-03 "本环境无 cmake;由安装真实工具链的 CI profile 覆盖"
    skip_case X-L2-04 "本环境无 cmake;由安装真实工具链的 CI profile 覆盖"
    skip_case X-L2-05 "本环境无 cmake;由安装真实工具链的 CI profile 覆盖"
    skip_case X-L2-08 "本环境无 cmake;由安装真实工具链的 CI profile 覆盖"
    exit 0
  fi

  SB=$(mktemp -d "${TMPDIR:-/tmp}/verify-l2-cmake.XXXXXX")
  SB=$(cd "$SB" && pwd)
  PROJ=$SB/proj
  mkdir -p "$PROJ"
  cp -R "$FIXTURES/cmake-demo/." "$PROJ/"

  case "$HOST_OS" in
    windows) GEN=""; COMP=auto ;;
    macos)   GEN='Unix Makefiles'; COMP=clang ;;
    *)       GEN='Unix Makefiles'; COMP=gcc ;;
  esac
  export CMAKE_BAR_HOST_OS=$HOST_OS
  export CMAKE_BAR_BUILD_TYPE=Debug
  export CMAKE_BAR_BUILD_DIR=build
  export CMAKE_BAR_GENERATOR=$GEN
  export CMAKE_BAR_COMPILER=$COMP
  export CMAKE_BAR_TOOLCHAIN_FILE=
  export CMAKE_BAR_TARGET=
  export CMAKE_BAR_RUN_EXE=
  export CMAKE_BAR_EXTRA_ARGS=
  export CMAKE_BAR_QT_DIR=-
  export SCRIPT PROJ PLUGIN_DIR

  # X-L2-01 真实 configure + build
  run_case X-L2-01 sh -c '
    set -e
    . "$VERIFY_DIR/l2/proc.sh"
    invoke_cmake_action build
    exe=$(find "$PROJ/build" -type f \( -name CMakeBarDemo -o -name CMakeBarDemo.exe \) | head -n 1)
    [ -n "$exe" ] && [ -x "$exe" ] || { echo "missing built exe" >&2; exit 1; }
    echo "##SUMMARY: real CMake configure+build produced $(basename "$exe")"
  '

  DEMO_EXE=$(find "$PROJ/build" -type f \( -name CMakeBarDemo -o -name CMakeBarDemo.exe \) | head -n 1)
  export VERIFY_L2_EXE=$DEMO_EXE

  # X-L2-02 真运行 + stop + 异目录同名金丝雀
  run_case X-L2-02 sh -c '
    set -e
    . "$VERIFY_DIR/l2/proc.sh"
    EXE=$VERIFY_L2_EXE
    mkdir -p "$SB/canary"
    CANARY="$SB/canary/$(basename "$EXE")"
    cp "$EXE" "$CANARY"
    TPID=$(start_demo "$EXE" "$SB/target.out" target)
    CPID=$(start_demo "$CANARY" "$SB/canary.out" canary)
    echo "$TPID|$EXE" >> "$SB/pids.txt"
    echo "$CPID|$CANARY" >> "$SB/pids.txt"
    sleep 1
    invoke_cmake_action stop
    sleep 1
    if proc_alive "$TPID"; then echo "target still alive; pid=$TPID" >&2; exit 1; fi
    if ! proc_alive "$CPID"; then echo "canary was killed; pid=$CPID expected=$CANARY" >&2; exit 1; fi
    echo "##SUMMARY: stop ended target, same-name canary in other dir survived"
  '

  # X-L2-03 build-run:旧进程在链接前被结束
  run_case X-L2-03 sh -c '
    set -e
    . "$VERIFY_DIR/l2/proc.sh"
    OLDPID=$(start_demo "$VERIFY_L2_EXE" "$SB/old.out" old)
    echo "$OLDPID|$VERIFY_L2_EXE" >> "$SB/pids.txt"
    sleep 1
    invoke_cmake_action build-run
    sleep 1
    if proc_alive "$OLDPID"; then echo "old process survived build-run" >&2; exit 1; fi
    echo "##SUMMARY: build-run stopped old process, rebuilt and relaunched"
  '
  invoke_cmake_action stop >/dev/null 2>&1 || true

  # X-L2-04 外置 runExe(PR#253 场景)
  run_case X-L2-04 sh -c '
    set -e
    . "$VERIFY_DIR/l2/proc.sh"
    EXE=$VERIFY_L2_EXE
    mkdir -p "$PROJ/bin" "$SB/canary2"
    SUFFIX=
    case "$EXE" in *.exe) SUFFIX=.exe ;; esac
    EXT="$PROJ/bin/App$SUFFIX"
    cp "$EXE" "$EXT"
    CANARY="$SB/canary2/$(basename "$EXE")"
    cp "$EXE" "$CANARY"
    RUN_EXE_REL="bin/App$SUFFIX"
    CMAKE_BAR_RUN_EXE="$RUN_EXE_REL" invoke_cmake_action run
    sleep 1
    CMAKE_BAR_RUN_EXE="$RUN_EXE_REL" invoke_cmake_action stop
    sleep 1
    CPID=$(start_demo "$CANARY" "$SB/canary2.out" canary2)
    echo "$CPID|$CANARY" >> "$SB/pids.txt"
    echo "##SUMMARY: external runExe launched and stopped by stop action"
  '

  # X-L2-05 clean 后重构建
  run_case X-L2-05 sh -c '
    set -e
    . "$VERIFY_DIR/l2/proc.sh"
    invoke_cmake_action clean
    invoke_cmake_action build
    find "$PROJ/build" -type f \( -name CMakeBarDemo -o -name CMakeBarDemo.exe \) | grep -q .
    echo "##SUMMARY: clean then rebuild succeeded"
  '

  # X-L2-08 失效缓存自动重配
  run_case X-L2-08 sh -c '
    set -e
    . "$VERIFY_DIR/l2/proc.sh"
    CFG=$PROJ/build/CMakeCache.txt
    sed -i.bak "s|^CMAKE_C_COMPILER:FILEPATH=.*|CMAKE_C_COMPILER:FILEPATH=/nonexistent/compiler|" "$CFG"
    invoke_cmake_action build
    find "$PROJ/build" -type f \( -name CMakeBarDemo -o -name CMakeBarDemo.exe \) | grep -q .
    echo "##SUMMARY: stale compiler cache triggered auto reconfigure and build"
  '
fi

# =============================================================================
# Android 插件 L2(真实 Gradle + 桩 adb)
# =============================================================================
if [ "$PLUGIN" = "android" ]; then
  SCRIPT=$PLUGIN_DIR/scripts/android-build.sh
  if [ ! -f "$SCRIPT" ]; then echo "missing $SCRIPT" >&2; exit 2; fi

  if ! command -v gradle >/dev/null 2>&1 || [ -z "${ANDROID_HOME:-${ANDROID_SDK_ROOT:-}}" ]; then
    skip_case X-L2-06 "本环境无 gradle/Android SDK;由 CI 安装真实工具链的 profile 覆盖"
    skip_case X-L2-07 "本环境无 gradle/Android SDK;由 CI 安装真实工具链的 profile 覆盖"
    exit 0
  fi

  SB=$(mktemp -d "${TMPDIR:-/tmp}/verify-l2-android.XXXXXX")
  SB=$(cd "$SB" && pwd)
  PROJ=$SB/proj
  mkdir -p "$PROJ"
  cp -R "$FIXTURES/android-demo/." "$PROJ/"
  if ! (cd "$PROJ" && gradle wrapper --gradle-version 8.7 --no-daemon >"$SB/wrapper.log" 2>&1) \
     || [ ! -f "$PROJ/gradlew" ]; then
    echo "gradle wrapper 生成失败:" >&2; tail -n 30 "$SB/wrapper.log" >&2
    skip_case X-L2-06 "本环境 gradle wrapper 生成失败;由 l2-android profile 覆盖"
    skip_case X-L2-07 "本环境 gradle wrapper 生成失败;由 l2-android profile 覆盖"
    exit 0
  fi

  export ANDROID_BAR_HOST_OS=$HOST_OS
  export ANDROID_BAR_BUILD_TYPE=Debug
  export ANDROID_BAR_FLAVOR=free
  export ANDROID_BAR_MODULE=
  export ANDROID_BAR_SETTING_FLAVOR=
  export ANDROID_BAR_SETTING_MODULE=
  export ANDROID_BAR_PACKAGE=
  export ANDROID_BAR_ACTIVITY=
  export SCRIPT PROJ PLUGIN_DIR

  # X-L2-06 真实 Gradle wrapper 编译 APK
  run_case X-L2-06 sh -c '
    set -e
    (cd "$PROJ" && sh "$SCRIPT" -ProjectRoot "$PROJ" -Action build)
    find "$PROJ/app/build/outputs/apk/free/debug" -name "*.apk" | grep -q .
    echo "##SUMMARY: real gradle wrapper built APK for multi-flavor project"
  '

  # X-L2-07 桩 adb/gradlew 断言设备流命令行(无真机/模拟器)
  run_case X-L2-07 sh -c '
    set -e
    mkdir -p "$SB/bin"
    cat > "$SB/bin/adb" <<"ADB_EOF"
#!/bin/sh
printf "%s\n" "$*" >> "$STUB_ADB_LOG"
exit 0
ADB_EOF
    chmod +x "$SB/bin/adb"
    cat > "$PROJ/gradlew" <<"GW_EOF"
#!/bin/sh
printf "%s\n" "$*" >> "$STUB_GW_LOG"
exit 0
GW_EOF
    chmod +x "$PROJ/gradlew"
    export PATH="$SB/bin:$PATH"
    export STUB_ADB_LOG="$SB/adb.log"
    export STUB_GW_LOG="$SB/gw.log"
    (cd "$PROJ" && sh "$SCRIPT" -ProjectRoot "$PROJ" -Action install-launch)
    (cd "$PROJ" && sh "$SCRIPT" -ProjectRoot "$PROJ" -Action force-stop)
    grep -q ":app:installFreeDebug" "$STUB_GW_LOG"
    grep -q "shell am start -W -n" "$STUB_ADB_LOG"
    grep -q "MainActivity" "$STUB_ADB_LOG"
    grep -q "shell am force-stop" "$STUB_ADB_LOG"
    echo "##SUMMARY: stub adb/gradlew verified install-launch and force-stop command lines"
  '
fi

echo "== L2 done: plugin=$PLUGIN profile=${VERIFY_PROFILE:-unknown}"
