#!/usr/bin/env python3
"""cases.py — 验证用例结果记录的小工具库(被各 check 脚本共享)。

每个用例以 ndjson 追加行形式写入:
  {"id": "...", "status": "pass|fail|skip", "duration_ms": N, "note": "..."}
最终由 lib/result.py 汇编为 result.json(§5 契约)。
"""
import json
import pathlib
import time


def record(ndjson_path, case_id, status, duration_ms=None, note=""):
    """追加一条用例记录。duration_ms 为 None 时用 0 占位(由调用方计时)。"""
    assert status in ("pass", "fail", "skip"), status
    p = pathlib.Path(ndjson_path)
    p.parent.mkdir(parents=True, exist_ok=True)
    rec = {
        "id": case_id,
        "status": status,
        "duration_ms": int(duration_ms or 0),
        "note": note,
    }
    with p.open("a", encoding="utf-8") as f:
        f.write(json.dumps(rec, ensure_ascii=False) + "\n")
    return rec


class CaseTimer:
    """简易计时上下文:with CaseTimer() as t: ... t.ms"""

    def __enter__(self):
        self._t0 = time.time()
        self.ms = 0
        return self

    def __exit__(self, *exc):
        self.ms = int((time.time() - self._t0) * 1000)
        return False
