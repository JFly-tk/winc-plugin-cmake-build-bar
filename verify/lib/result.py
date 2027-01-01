#!/usr/bin/env python3
"""result.py — 汇编 result.json(方案 §5 产物契约)。

用法: result.py <ndjson> <out_json> <run_id> <commit> <profile> <plugin> <level>
打印逐用例摘要;存在 fail 时退出码 1(供 CI 门禁)。
"""
import json
import sys
from pathlib import Path

try:
    sys.stdout.reconfigure(encoding="utf-8", errors="replace")
except AttributeError:
    pass

MARK = {"pass": "PASS", "fail": "FAIL", "skip": "SKIP"}


def main():
    ndjson, out_json, run_id, commit, profile, plugin, level = sys.argv[1:8]
    cases = []
    text = Path(ndjson).read_text(encoding="utf-8")
    for line in text.splitlines():
        line = line.strip()
        if line:
            cases.append(json.loads(line))

    out = Path(out_json)
    out.parent.mkdir(parents=True, exist_ok=True)
    for c in cases:
        log = out.parent / "logs" / (c["id"] + ".log")
        c["evidence"] = [log.as_posix()] if log.exists() else []

    summary = {s: sum(1 for c in cases if c["status"] == s) for s in ("pass", "fail", "skip")}
    result = {
        "run_id": run_id,
        "commit": commit,
        "profile": profile,
        "plugin": plugin,
        "level": level,
        "cases": cases,
        "summary": summary,
    }
    out.write_text(json.dumps(result, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")

    for c in cases:
        print("  [%s] %s  %s" % (MARK[c["status"]], c["id"], c.get("note", "")))
    print("== summary: pass=%d fail=%d skip=%d" % (summary["pass"], summary["fail"], summary["skip"]))
    sys.exit(1 if summary["fail"] else 0)


if __name__ == "__main__":
    main()
