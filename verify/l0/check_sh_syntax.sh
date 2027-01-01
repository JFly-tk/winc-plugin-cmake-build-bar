#!/bin/sh
# check_sh_syntax.sh — L0 sh 语法多实现检查(X-L0-05)
#
# 用法: check_sh_syntax.sh <script.sh> [more.sh ...]
#
# 对每个可用的 sh 实现跑 `sh -n` 语法检查:
#   - bash --posix(本机/CI linux-gnu/windows Git Bash 通常可用;alpine 等无 bash 时跳过)
#   - dash(Ubuntu/Debian 系可用;alpine/Git Bash 无 dash 时跳过)
#   - busybox sh(alpine 可用;其它环境缺 busybox 时跳过)
# 三个实现全部缺失时视为失败(无法做任何语法检查)。
# 最后一行输出 "##SUMMARY: <pass|fail> <note>" 供 runner 解析。
set -u
fail=0
have_runner=0
runners=""

if command -v bash >/dev/null 2>&1; then
  have_runner=1
  runners="$runners bash--posix"
  for f in "$@"; do
    printf '[bash --posix -n] %s: ' "$f"
    if bash --posix -n "$f" 2>&1; then
      echo OK
    else
      echo FAIL
      fail=1
    fi
  done
else
  echo "[bash] 本环境无 bash,跳过(CI linux-gnu job 覆盖)"
fi

if command -v dash >/dev/null 2>&1; then
  have_runner=1
  runners="$runners dash"
  for f in "$@"; do
    printf '[dash -n] %s: ' "$f"
    if dash -n "$f" 2>&1; then
      echo OK
    else
      echo FAIL
      fail=1
    fi
  done
else
  echo "[dash] 本环境无 dash,跳过(CI linux-gnu job 覆盖)"
fi

if command -v busybox >/dev/null 2>&1; then
  have_runner=1
  runners="$runners busybox"
  for f in "$@"; do
    printf '[busybox sh -n] %s: ' "$f"
    if busybox sh -n "$f" 2>&1; then
      echo OK
    else
      echo FAIL
      fail=1
    fi
  done
else
  echo "[busybox] 本环境无 busybox,跳过(CI linux-busybox job 覆盖)"
fi

if [ "$have_runner" -eq 0 ]; then
  echo "##SUMMARY: fail 无任何 sh 实现可用(bash/dash/busybox 均缺失)"
  exit 1
fi

if [ "$fail" -eq 0 ]; then
  echo "##SUMMARY: pass sh 语法检查通过(runners:$runners)"
else
  echo "##SUMMARY: fail sh 语法检查失败"
fi
exit "$fail"
