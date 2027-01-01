#!/bin/sh
# proc.sh — L2 进程辅助(由 run_l2.sh 与外部 sh -c 子 shell source)
# 依赖调用方导出 HOST_OS(linux|macos|windows)

proc_alive() { # <pid> — 僵尸进程(Z)视为已结束
  if [ "$HOST_OS" = "windows" ]; then
    MSYS_NO_PATHCONV=1 L2_PID="$1" pwsh -NoProfile -Command '& { if (Get-Process -Id ([int]$env:L2_PID) -ErrorAction SilentlyContinue) { exit 0 } else { exit 1 } }'
  else
    if [ -r "/proc/$1/stat" ]; then
      _st=$(sed -n 's/^.*) \([A-Za-z]\) .*/\1/p' "/proc/$1/stat" 2>/dev/null)
      [ -n "$_st" ] && [ "$_st" != "Z" ] && [ "$_st" != "X" ] && return 0
      return 1
    fi
    _st=$(ps -p "$1" -o stat= 2>/dev/null | tr -d ' ')
    case "$_st" in
      ''|Z*|X*) return 1 ;;
      *) return 0 ;;
    esac
  fi
}

start_demo() { # <exe> <log> <tag> ; stdout = PID
  if [ "$HOST_OS" = "windows" ]; then
    _exe=$(cygpath -w "$1" 2>/dev/null || printf '%s' "$1")
    _dir=$(dirname "$_exe")
    MSYS_NO_PATHCONV=1 L2_EXE="$_exe" L2_DIR="$_dir" pwsh -NoProfile -Command '& { $p = Start-Process -FilePath $env:L2_EXE -WorkingDirectory $env:L2_DIR -PassThru -WindowStyle Hidden; Write-Output $p.Id }' | tr -d '\r'
  else
    # 只后台化演示命令本身，并把 stdin/stdout/stderr 全部脱离命令替换管道；
    # 否则 macOS bash 3.2 下 $(start_demo ...) 会等到后台进程退出才返回。
    (cd "$(dirname "$1")" || exit 1
     DEMO_TAG="$3" "$1" </dev/null >"$2" 2>&1 &
     echo $!)
  fi
}

invoke_cmake_action() { # <action> — Windows 走清单指定的 pwsh + cmake-build.ps1
  if [ "$HOST_OS" = "windows" ]; then
    _ps1=$(cygpath -w "$PLUGIN_DIR/scripts/cmake-build.ps1" 2>/dev/null || printf '%s' "$PLUGIN_DIR/scripts/cmake-build.ps1")
    _root=$(cygpath -w "$PROJ" 2>/dev/null || printf '%s' "$PROJ")
    MSYS_NO_PATHCONV=1 pwsh -NoProfile -ExecutionPolicy Bypass -File "$_ps1" -ProjectRoot "$_root" -Action "$1"
  else
    sh "$SCRIPT" -ProjectRoot "$PROJ" -Action "$1"
  fi
}

kill_demo() { # <pid>
  if [ "$HOST_OS" = "windows" ]; then
    MSYS_NO_PATHCONV=1 L2_PID="$1" pwsh -NoProfile -Command '& { Stop-Process -Id ([int]$env:L2_PID) -Force -ErrorAction SilentlyContinue }' >/dev/null 2>&1
  else
    kill -KILL "$1" 2>/dev/null || true
  fi
}
