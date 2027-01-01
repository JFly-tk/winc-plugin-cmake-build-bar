#!/bin/sh
# stub.sh — 可编程桩工具(L1 契约层用,方案 §3.3)
#
# 行为:
#   1. 把收到的完整参数追加记录到 $STUB_LOG(未设置则丢弃)
#   2. 以 $STUB_EXIT 退出(未设置则为 0)
#   3. 若设置了 $STUB_STDOUT,先把它写到 stdout
#
# 用法(由 runner / 用例装到沙箱 PATH 最前面,命名为目标工具):
#   STUB_LOG=out.txt STUB_EXIT=42 PATH="$SANDBOX:$PATH" cmake -S . -B build
#
# 同一目录下按工具名放符号链接或副本即可:cmake / gcc / g++ / clang /
# clang++ / ninja / make / gradlew / adb / xcodebuild。
set -u

if [ -n "${STUB_LOG:-}" ]; then
  printf '%s\n' "$*" >>"$STUB_LOG"
fi

if [ -n "${STUB_STDOUT:-}" ]; then
  printf '%s\n' "$STUB_STDOUT"
fi

exit "${STUB_EXIT:-0}"
