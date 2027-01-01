#!/bin/sh
# verify.sh — 统一验证 runner(方案 §3.1 执行器契约)
#
# 用法:
#   verify.sh [--level L0|L1|L2|L3] [--plugin android|cmake] [--plugin-dir <插件目录>]
#             [--profile local|linux-gnu|linux-busybox|linux-clang|macos-15|windows-pwsh|l2-android]
#             [--sibling <另一插件目录>] [--gate] [--out <目录>]
#
# - 本脚本位于独立验证仓库 winc-plugins-verify,插件仓库本身不包含验证体系
# - 插件目录默认 $REPO_ROOT/target/plugins/cmake-build-bar,可用 --plugin-dir 指定
# - L0/L1/L2 已实现;L3 真机兼容待设备到位(P4)
# - 输出:verify/results/<run_id>/result.json + logs/<case-id>.log
# - 退出码:0 = 本层无 fail;1 = 存在 fail;2 = 参数/环境错误
set -u

VERIFY_DIR=$(cd "$(dirname "$0")" && pwd)
REPO_ROOT=$(cd "$VERIFY_DIR/.." && pwd)
PLUGIN_DIR="$REPO_ROOT/target/plugins/cmake-build-bar"

LEVEL=L0
PROFILE=local
PLUGIN_ARG=""
SIBLING=${VERIFY_SIBLING_DIR:-}
GATE=0
OUT=""

while [ $# -gt 0 ]; do
  case "$1" in
    --level) LEVEL="$2"; shift 2 ;;
    --plugin) PLUGIN_ARG="$2"; shift 2 ;;
    --plugin-dir) PLUGIN_DIR="$2"; shift 2 ;;
    --profile) PROFILE="$2"; shift 2 ;;
    --sibling) SIBLING="$2"; shift 2 ;;
    --gate) GATE=1; shift ;;
    --out) OUT="$2"; shift 2 ;;
    *) echo "unknown arg: $1" >&2; exit 2 ;;
  esac
done

[ -d "$PLUGIN_DIR" ] || { echo "plugin dir not found: $PLUGIN_DIR" >&2; exit 2; }
PLUGIN_DIR=$(cd "$PLUGIN_DIR" && pwd)

PY=$(command -v python3 || command -v python) || { echo "python3 required" >&2; exit 2; }
command -v git >/dev/null 2>&1 || { echo "git required" >&2; exit 2; }
[ -f "$PLUGIN_DIR/plugin.json" ] || { echo "plugin.json not found: $PLUGIN_DIR" >&2; exit 2; }

PLUGIN_ID=$("$PY" - "$PLUGIN_DIR/plugin.json" <<'PYEOF'
import json, sys
print(json.load(open(sys.argv[1], encoding="utf-8"))["id"])
PYEOF
) || exit 2
case "$PLUGIN_ID" in
  *android*) PLUGIN=android ;;
  *cmake*) PLUGIN=cmake ;;
  *) PLUGIN="$PLUGIN_ARG" ;;
esac
if [ -n "$PLUGIN_ARG" ] && [ "$PLUGIN_ARG" != "$PLUGIN" ]; then
  echo "--plugin '$PLUGIN_ARG' 与清单 id '$PLUGIN_ID' 不符" >&2
  exit 2
fi

COMMIT=$(git -C "$PLUGIN_DIR" rev-parse --short HEAD 2>/dev/null || echo nocommit)
RUN_ID=$(date +%Y%m%d-%H%M%S)-$COMMIT
[ -n "$OUT" ] || OUT="$VERIFY_DIR/results/$RUN_ID"
LOGS="$OUT/logs"
NDJSON="$OUT/cases.ndjson"
mkdir -p "$LOGS"
export VERIFY_NDJSON="$NDJSON"
# Windows runner 的 python 默认 cp1252,打印中文会崩;强制 UTF-8
export PYTHONIOENCODING=utf-8

echo "== verify: plugin=$PLUGIN level=$LEVEL profile=$PROFILE run_id=$RUN_ID"
echo "== output: $OUT"

# ---- 用例辅助 ---------------------------------------------------------------
emit_case() { # <id> <status> <duration_ms> [note]
  "$PY" "$VERIFY_DIR/lib/emit.py" "$NDJSON" "$1" "$2" "$3" "${4:-}"
}

run_case() { # <id> <command...> —— 运行命令,日志进 logs/<id>.log,解析 ##SUMMARY
  _id="$1"; shift
  _log="$LOGS/$_id.log"
  _t0=$("$PY" -c 'import time; print(time.time())')
  if "$@" >"$_log" 2>&1; then
    _st=pass
  else
    _st=fail
    cat "$_log" >&2
  fi
  _t1=$("$PY" -c 'import time; print(time.time())')
  _dur=$("$PY" -c 'import sys; print(int((float(sys.argv[2]) - float(sys.argv[1])) * 1000))' "$_t0" "$_t1")
  _note=$(sed -n 's/^##SUMMARY: //p' "$_log" | tail -n 1)
  emit_case "$_id" "$_st" "$_dur" "$_note"
}

# ---- L0 静态层 --------------------------------------------------------------
if [ "$LEVEL" = "L0" ]; then
  L0DIR="$VERIFY_DIR/l0"
  SH_FILES=$(ls "$PLUGIN_DIR"/scripts/*.sh 2>/dev/null || true)
  PS1_FILES=$(ls "$PLUGIN_DIR"/scripts/*.ps1 2>/dev/null || true)

  # X-L0-01/02/03/04/08 由 check_manifest.py 一次性产出(自身写 ndjson)
  sib_args=""
  [ -n "$SIBLING" ] && sib_args="--sibling $SIBLING"
  gate_args=""
  [ "$GATE" -eq 1 ] && gate_args="--gate"
  # shellcheck disable=SC2086
  "$PY" "$L0DIR/check_manifest.py" "$PLUGIN_DIR" $sib_args $gate_args \
    >"$LOGS/X-L0-manifest.log" 2>&1
  manifest_rc=$?
  if [ "$manifest_rc" -ne 0 ]; then cat "$LOGS/X-L0-manifest.log" >&2; fi
  for _c in X-L0-01 X-L0-02 X-L0-03 X-L0-04 X-L0-08; do
    cp "$LOGS/X-L0-manifest.log" "$LOGS/$_c.log" 2>/dev/null || true
  done

  # X-L0-05 sh 语法三重检查
  if [ -n "$SH_FILES" ]; then
    # shellcheck disable=SC2086
    run_case X-L0-05 sh "$L0DIR/check_sh_syntax.sh" $SH_FILES
  else
    emit_case X-L0-05 fail 0 "无 .sh 脚本可检查"
  fi

  # X-L0-06 ps1 双版本解析 + BOM
  if [ -n "$PS1_FILES" ]; then
    if command -v pwsh >/dev/null 2>&1; then
      # shellcheck disable=SC2086
      run_case X-L0-06 pwsh -NoProfile -ExecutionPolicy Bypass -File "$L0DIR/check_ps1.ps1" $PS1_FILES
    else
      emit_case X-L0-06 skip 0 "本环境无 pwsh;由 windows-* profile / CI 覆盖"
    fi
  else
    emit_case X-L0-06 fail 0 "无 .ps1 脚本可检查"
  fi

  # X-L0-07 编码与换行(自身写 ndjson)
  "$PY" "$L0DIR/check_encoding.py" "$PLUGIN_DIR" >"$LOGS/X-L0-07.log" 2>&1
  enc_rc=$?
  if [ "$enc_rc" -ne 0 ]; then cat "$LOGS/X-L0-07.log" >&2; fi

  overall_rc=$(( manifest_rc + enc_rc ))
  [ "$overall_rc" -gt 0 ] && overall_rc=1
fi

# ---- L1(桩契约用例,sh 脚本;P2 起接入)--------------------------------------
if [ "$LEVEL" = "L1" ]; then
  sh "$VERIFY_DIR/l1/run_l1.sh" "$PLUGIN_DIR" "$OUT" >"$LOGS/X-L1-runner.log" 2>&1
  l1_rc=$?
  cat "$LOGS/X-L1-runner.log"
  # 把逐用例留痕(stdout/err)挂到 logs/<case-id>.log,供 result.json evidence 引用
  "$PY" - "$NDJSON" "$LOGS" "$OUT" <<'PYEOF'
import json, os, shutil, sys
ndjson, logs, out = sys.argv[1:4]
for line in open(ndjson, encoding="utf-8"):
    line = line.strip()
    if not line:
        continue
    cid = json.loads(line)["id"]
    out_f = os.path.join(out, "l1-logs", cid + ".out")
    err_f = os.path.join(out, "l1-logs", cid + ".err")
    dst = os.path.join(logs, cid + ".log")
    with open(dst, "w", encoding="utf-8", errors="replace") as w:
        if os.path.exists(out_f):
            w.write("---- stdout ----\n")
            w.write(open(out_f, encoding="utf-8", errors="replace").read())
        if os.path.exists(err_f):
            w.write("\n---- stderr ----\n")
            w.write(open(err_f, encoding="utf-8", errors="replace").read())
PYEOF
  overall_rc=$l1_rc
fi

# ---- L2 真实工具链端到端(方案 §4.3)-----------------------------------------
if [ "$LEVEL" = "L2" ]; then
  export VERIFY_PROFILE="$PROFILE"
  sh "$VERIFY_DIR/l2/run_l2.sh" "$PLUGIN_DIR" "$OUT" >"$LOGS/X-L2-runner.log" 2>&1
  l2_rc=$?
  cat "$LOGS/X-L2-runner.log"
  overall_rc=$l2_rc
fi

# ---- L3(真机兼容;待设备到位,P4 接入)----------------------------------------
if [ "$LEVEL" = "L3" ]; then
  emit_case "X-L3-00" skip 0 "待 macOS/Linux 真机到位后接入(见方案 §4.4)"
  overall_rc=0
fi

# ---- 汇编 result.json -------------------------------------------------------
echo "== result:"
# shellcheck disable=SC2086
"$PY" "$VERIFY_DIR/lib/result.py" "$NDJSON" "$OUT/result.json" \
  "$RUN_ID" "$COMMIT" "$PROFILE" "$PLUGIN" "$LEVEL"
result_rc=$?

if [ "$result_rc" -eq 0 ]; then
  echo "== GO(本层无 fail)"
else
  echo "== NO-GO(存在 fail;skip 仅限明确标注的环境/平台不适用项)"
fi
exit "$result_rc"
