#!/usr/bin/env python3
"""emit.py — runner 用的单用例记录器。

用法: emit.py <ndjson> <case-id> <pass|fail|skip> <duration_ms> [note]
"""
import json
import pathlib
import sys


def main():
    ndjson, case_id, status, duration = sys.argv[1], sys.argv[2], sys.argv[3], int(sys.argv[4])
    note = sys.argv[5] if len(sys.argv) > 5 else ""
    p = pathlib.Path(ndjson)
    p.parent.mkdir(parents=True, exist_ok=True)
    rec = {"id": case_id, "status": status, "duration_ms": duration, "note": note}
    with p.open("a", encoding="utf-8") as f:
        f.write(json.dumps(rec, ensure_ascii=False) + "\n")


if __name__ == "__main__":
    main()
