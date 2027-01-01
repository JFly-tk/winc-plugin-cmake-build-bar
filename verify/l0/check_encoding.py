#!/usr/bin/env python3
"""check_encoding.py — L0 编码与换行检查(X-L0-07)。

用法: check_encoding.py <plugin-dir>

- scripts/*.ps1 必须 UTF-8 BOM(Windows PowerShell 5.1 按 ANSI 误读中文注释的防线)
- scripts/*.sh 必须 LF、无 CR,且为合法 UTF-8
- 仓库根 .gitattributes 必须含 `*.sh text eol=lf` 规则
- git 索引中 .sh 必须为 i/lf 且带 eol=lf 属性(工作区 CRLF 是 autocrlf 检出产物,不算违规)

结果以 ndjson 追加到 VERIFY_NDJSON;stdout 为人类可读日志。fail 时退出码 1。
"""
import os
import re
import subprocess
import sys
import time
from pathlib import Path

VERIFY_DIR = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(VERIFY_DIR / "lib"))
from cases import CaseTimer, record  # noqa: E402


def main():
    ndjson = os.environ.get("VERIFY_NDJSON")
    if not ndjson:
        print("VERIFY_NDJSON 未设置", file=sys.stderr)
        return 2

    plugin_dir = Path(sys.argv[1]).resolve()
    problems = []

    for ps1 in sorted(plugin_dir.glob("scripts/*.ps1")):
        raw = ps1.read_bytes()
        if not raw.startswith(b"\xef\xbb\xbf"):
            problems.append("%s 缺少 UTF-8 BOM" % ps1.name)
            continue
        try:
            raw.decode("utf-8-sig")
        except UnicodeDecodeError as e:
            problems.append("%s 不是合法 UTF-8: %s" % (ps1.name, e))

    for sh in sorted(plugin_dir.glob("scripts/*.sh")):
        raw = sh.read_bytes()
        if b"\r" in raw:
            problems.append("%s 含 CR 字节(必须纯 LF)" % sh.name)
            continue
        try:
            raw.decode("utf-8")
        except UnicodeDecodeError as e:
            problems.append("%s 不是合法 UTF-8: %s" % (sh.name, e))

    try:
        root = Path(subprocess.run(["git", "-c", "safe.directory=*", "-C", str(plugin_dir), "rev-parse", "--show-toplevel"],
                                   capture_output=True, text=True, check=True).stdout.strip())
        ga = root / ".gitattributes"
        if not ga.exists():
            problems.append("仓库根缺少 .gitattributes(*.sh 需要 text eol=lf 防线)")
        elif not re.search(r"(?m)^\*\.sh\s+.*eol=lf", ga.read_text(encoding="utf-8")):
            problems.append(".gitattributes 缺少 *.sh eol=lf 规则")

        rel = plugin_dir.relative_to(root).as_posix()
        out = subprocess.run(["git", "-c", "safe.directory=*", "-C", str(root), "ls-files", "--eol", rel],
                             capture_output=True, text=True, check=True).stdout
        for line in out.splitlines():
            if line.rstrip().endswith(".sh"):
                idx_part = line.split("\t")[0]
                if "i/lf" not in idx_part or "eol=lf" not in idx_part:
                    problems.append("git 索引形态异常: %s" % line)
    except subprocess.CalledProcessError as e:
        problems.append("git 检查失败: %s" % e.stderr.strip())

    with CaseTimer() as t:
        pass
    ok = not problems
    if ok:
        note = "编码与换行检查通过(ps1=BOM, sh=LF, .gitattributes 生效)"
    else:
        head = "; ".join(problems[:3])
        note = "编码与换行检查失败: %s" % head[:180]
    record(ndjson, "X-L0-07", "pass" if ok else "fail", t.ms, note)
    print("PASS X-L0-07" if ok else "FAIL X-L0-07")
    for p in problems:
        print("  - %s" % p)
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
