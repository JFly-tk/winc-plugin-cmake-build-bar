#!/usr/bin/env python3
"""check_manifest.py — L0 清单检查(X-L0-01/02/03/04/08)。

用法:
  check_manifest.py <plugin-dir> [--sibling <另一插件目录>] [--gate]

- X-L0-01  plugin.json 结构校验(必需键、类型、platforms、settings/commands/buttons 形态)
- X-L0-02  双清单结构一致性(需 --sibling;缺省时记 skip,发版门槛要求必须提供)
- X-L0-03  引用一致性(${setting:} / ${plugin:dir} / buttons / problemPattern 闭环)
- X-L0-04  权限最小化(process 权限必须带 args 限定且指向 ${plugin:dir})
- X-L0-08  版本一致性(plugin.json version == CHANGELOG 最新条目;--gate 时加单提交检查)

结果以 ndjson 追加到环境变量 VERIFY_NDJSON 指定文件;stdout 为人类可读日志。
任一用例 fail 时退出码 1。
"""
import argparse
import json
import re
import subprocess
import sys
import time
from pathlib import Path

VERIFY_DIR = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(VERIFY_DIR / "lib"))
from cases import CaseTimer, record  # noqa: E402

FAILURES = []


def check(ndjson, case_id, ok, note_ok, note_fail, problems=None):
    """记录一个用例;fail 时把问题清单打印到 stdout 并记入 FAILURES。"""
    if ok:
        record(ndjson, case_id, "pass", note=note_ok)
        print("PASS %s: %s" % (case_id, note_ok))
    else:
        note = note_fail
        if problems:
            note = "%s: %s" % (note_fail, "; ".join(problems[:2])[:170])
        record(ndjson, case_id, "fail", note=note)
        FAILURES.append(case_id)
        print("FAIL %s: %s" % (case_id, note_fail))
        for p in (problems or []):
            print("  - %s" % p)


def walk_strings(obj, prefix="$"):
    """深度遍历,产出 (json-path, 字符串值)。"""
    if isinstance(obj, dict):
        for k, v in obj.items():
            yield from walk_strings(v, "%s.%s" % (prefix, k))
    elif isinstance(obj, list):
        for i, v in enumerate(obj):
            yield from walk_strings(v, "%s[%d]" % (prefix, i))
    elif isinstance(obj, str):
        yield prefix, obj


def check_l0_01(m):
    """结构校验。返回问题清单(空 = 通过)。"""
    problems = []

    def req(cond, msg):
        if not cond:
            problems.append(msg)

    req(m.get("manifestVersion") == 1, "manifestVersion 必须为 1")
    req(m.get("type") == "declarative", "type 必须为 declarative")
    pid = m.get("id", "")
    req(isinstance(pid, str) and re.fullmatch(r"[a-z0-9-]+\.[a-z0-9-]+", pid),
        "id 形态非法: %r(应为 <vendor>.<name> 小写)" % pid)
    req(re.fullmatch(r"\d+\.\d+\.\d+", m.get("version", "")),
        "version 形态非法: %r" % m.get("version"))
    for key in ("name", "winc", "license", "description"):
        req(isinstance(m.get(key), str) and m.get(key), "缺少或为空: %s" % key)
    req(m.get("platforms") == ["windows", "macos", "linux"],
        "platforms 必须为 [windows, macos, linux]: %r" % m.get("platforms"))
    req(isinstance(m.get("categories"), list) and m["categories"], "categories 必须为非空数组")
    req(isinstance(m.get("permissions"), list) and m["permissions"], "permissions 必须为非空数组")
    req(isinstance(m.get("requires"), list), "requires 必须为数组")

    con = m.get("contributes")
    req(isinstance(con, dict), "contributes 必须为对象")
    if isinstance(con, dict):
        settings = con.get("settings", [])
        req(isinstance(settings, list), "contributes.settings 必须为数组")
        seen_keys = set()
        for s in settings:
            k = s.get("key")
            req(isinstance(k, str) and k, "setting 缺少 key: %r" % (s,))
            req(k not in seen_keys, "setting key 重复: %s" % k)
            seen_keys.add(k)
            for f in ("title", "description", "type", "default"):
                req(f in s, "setting %s 缺少字段 %s" % (k, f))
            if s.get("type") == "choice":
                req(isinstance(s.get("options"), list) and s["options"],
                    "setting %s type=choice 但 options 为空" % k)
                req(s.get("default") in (s.get("options") or []),
                    "setting %s default 不在 options 中" % k)
        cmds = con.get("commands", [])
        req(isinstance(cmds, list) and cmds, "contributes.commands 必须为非空数组")
        for c in cmds:
            for f in ("id", "title", "command", "args", "in"):
                req(f in c, "command %r 缺少字段 %s" % (c.get("id"), f))
            req(c.get("in") == "terminal", "command %s in 必须为 terminal" % c.get("id"))
        btns = con.get("buttons", [])
        req(isinstance(btns, list) and btns, "contributes.buttons 必须为非空数组")
    return problems


def check_l0_03(m, plugin_dir):
    """引用一致性。返回问题清单与备注。"""
    problems = []
    con = m.get("contributes", {})
    setting_keys = {s.get("key") for s in con.get("settings", [])}
    cmd_ids = [c.get("id") for c in con.get("commands", [])]
    if len(cmd_ids) != len(set(cmd_ids)):
        problems.append("command id 存在重复")

    pp_keys = set((m.get("problemPatterns") or {}).keys())

    for path, s in walk_strings(m):
        for ref in re.findall(r"\$\{setting:([^}]+)\}", s):
            if ref not in setting_keys:
                problems.append("%s 引用了未声明的 setting: %s" % (path, ref))
        for ref in re.findall(r"\$\{plugin:dir\}[/\\]([^\"'\s}]+)", s):
            target = plugin_dir / ref.replace("\\", "/")
            if not target.exists():
                problems.append("%s 引用了不存在的插件文件: %s" % (path, ref))

    for i, b in enumerate(con.get("buttons", [])):
        cmd = b.get("command")
        # "settings" 是 Winc 内置保留 command(打开插件设置面板),无需在 commands 中声明
        if cmd not in cmd_ids and cmd != "settings":
            problems.append("button[%d] 引用了未声明的 command: %r" % (i, cmd))

    for c in con.get("commands", []):
        pp = c.get("problemPattern")
        if pp is not None and pp not in pp_keys:
            problems.append("command %s problemPattern %r 未在 problemPatterns 中声明" % (c.get("id"), pp))

    unused = sorted(setting_keys - set())
    referenced = set()
    for _, s in walk_strings(m):
        referenced.update(re.findall(r"\$\{setting:([^}]+)\}", s))
    unused = sorted(setting_keys - referenced)
    note = "引用闭环;未引用的设置: %s" % (",".join(unused) if unused else "无")
    return problems, note


def check_l0_04(m):
    """权限最小化。返回问题清单。"""
    problems = []
    perms = m.get("permissions", [])
    if not perms:
        problems.append("permissions 为空")
    for i, p in enumerate(perms):
        if p.get("kind") != "process":
            problems.append("permission[%d] kind=%r 非 process(当前设计只授权进程)" % (i, p.get("kind")))
            continue
        args = p.get("args")
        if not args:
            problems.append("permission[%d] (%s) 未带 args 限定,属于宽泛授权" % (i, p.get("command")))
            continue
        if not any("${plugin:dir}" in a for a in args if isinstance(a, str)):
            problems.append("permission[%d] (%s) args 未指向 ${plugin:dir} 内的脚本" % (i, p.get("command")))
    return problems


# commands/settings/env 的数量与具体键是两插件的功能性差异,不参与一致性比对;
# 一致性比对的是:结构形态、键序、命名约定(方案 §4.1 X-L0-02)。
CANONICAL_COMMAND_KEYS = ["id", "title", "shell", "command", "args", "env",
                          "cwd", "in", "problemPattern", "save", "when"]


def detect_env_prefix(m):
    """从清单 env 的 *_HOST_OS 键反推命名前缀(如 CMAKE_BAR_HOST_OS -> CMAKE_BAR)。"""
    for c in m.get("contributes", {}).get("commands", []):
        for k in (c.get("env") or {}):
            if k.endswith("_HOST_OS"):
                return k[: -len("_HOST_OS")]
    return None


def check_l0_02(m_self, m_other):
    """双清单结构一致性。返回 (问题清单, 备注)。"""
    problems = []
    notes = []
    if m_other.get("id") == m_self.get("id"):
        problems.append("sibling 清单 id 与本清单相同(传错目录?)")
        return problems, ""

    if m_self.get("platforms") != m_other.get("platforms"):
        problems.append("platforms 不一致: %r vs %r" % (m_self.get("platforms"), m_other.get("platforms")))

    p_self, p_other = m_self.get("permissions", []), m_other.get("permissions", [])
    if len(p_self) != len(p_other):
        problems.append("permissions 数量不一致: %d vs %d" % (len(p_self), len(p_other)))
    else:
        for i, (a, b) in enumerate(zip(p_self, p_other)):
            if a.get("kind") != b.get("kind") or a.get("command") != b.get("command"):
                problems.append("permission[%d] kind/command 不一致: %r vs %r" % (i, (a.get("kind"), a.get("command")), (b.get("kind"), b.get("command"))))
            aa, bb = a.get("args") or [], b.get("args") or []
            if len(aa) != len(bb):
                problems.append("permission[%d] args 数量不一致" % i)
            elif aa and bb:
                # 逐位比较,但放行最后一个脚本路径参数(文件名按插件不同)
                if aa[:-1] != bb[:-1]:
                    problems.append("permission[%d] args 前缀不一致: %r vs %r" % (i, aa[:-1], bb[:-1]))

    r_self, r_other = m_self.get("requires", []), m_other.get("requires", [])
    if len(r_self) != len(r_other):
        problems.append("requires 数量不一致: %d vs %d" % (len(r_self), len(r_other)))
    else:
        for i, (a, b) in enumerate(zip(r_self, r_other)):
            if set(a.keys()) != set(b.keys()):
                problems.append("requires[%d] 字段集不一致: %r vs %r" % (i, sorted(a), sorted(b)))
            for f in ("program", "fallback", "message", "url"):
                if f in a and f in b and a[f] != b[f]:
                    problems.append("requires[%d].%s 不一致" % (i, f))

    # commands:逐命令校验键序符合统一规范;env 命名遵循清单自身前缀约定且必含 *_HOST_OS
    for tag, m in (("self", m_self), ("sibling", m_other)):
        prefix = detect_env_prefix(m)
        for c in m.get("contributes", {}).get("commands", []):
            keys = list(c.keys())
            expected = [k for k in CANONICAL_COMMAND_KEYS if k in keys]
            if keys != expected:
                problems.append("%s: command %s 键序不符合统一规范: %r" % (tag, c.get("id"), keys))
            env = c.get("env") or {}
            if prefix is None:
                problems.append("%s: 无法从清单识别 env 前缀(缺 *_HOST_OS)" % tag)
            elif not env:
                problems.append("%s: command %s env 为空" % (tag, c.get("id")))
            else:
                for k in env:
                    if not re.fullmatch(r"%s_[A-Z0-9_]+" % re.escape(prefix), k):
                        problems.append("%s: command %s env 键 %r 不符合前缀约定 %s_*" % (tag, c.get("id"), k, prefix))
            for plat in ("command", "args"):
                obj = c.get(plat)
                if isinstance(obj, dict):
                    if set(obj.keys()) - {"default", "windows"}:
                        problems.append("%s: command %s %s 出现未知平台键: %r" % (tag, c.get("id"), plat, sorted(obj.keys())))
                    if list(obj.keys()) != [k for k in ("default", "windows") if k in obj.keys()]:
                        problems.append("%s: command %s %s 平台键序不符合 default→windows 规范: %r" % (tag, c.get("id"), plat, list(obj.keys())))

    # settings:仅对两插件同名设置做结构比对(数量差异是功能差异)
    s_self = {s.get("key"): s for s in m_self.get("contributes", {}).get("settings", [])}
    s_other = {s.get("key"): s for s in m_other.get("contributes", {}).get("settings", [])}
    for k in sorted(set(s_self) & set(s_other)):
        structural = [f for f in ("title", "description", "type", "default", "options", "placeholder") if f in s_self[k]]
        structural_b = [f for f in ("title", "description", "type", "default", "options", "placeholder") if f in s_other[k]]
        if structural != structural_b:
            problems.append("同名 setting %s 结构字段不一致: %r vs %r" % (k, structural, structural_b))
        elif s_self[k].get("type") != s_other[k].get("type"):
            problems.append("同名 setting %s type 不一致" % k)
    notes.append("settings 数量 %d vs %d(功能性差异,不在比对范围;同名设置的取值差异属域语义,不比对)" % (len(s_self), len(s_other)))

    # buttons:形态比对(数量差异允许),settings 保留按钮必须存在
    for tag, m in (("self", m_self), ("sibling", m_other)):
        btns = m.get("contributes", {}).get("buttons", [])
        if not any(b.get("command") == "settings" and b.get("where") == "toolbar" for b in btns):
            problems.append("%s: 缺少 toolbar settings 按钮" % tag)
        for b in btns:
            if b.get("where") != "toolbar":
                problems.append("%s: button %r where 非 toolbar" % (tag, b.get("title")))
            if list(b.keys()) != [k for k in ("command", "where", "title", "icon", "when") if k in b.keys()]:
                problems.append("%s: button %r 键序不符合统一规范: %r" % (tag, b.get("title"), list(b.keys())))

    if ("problemPatterns" in m_self) != ("problemPatterns" in m_other):
        notes.append("problemPatterns 存在性不一致(cmake 有 / android 无,已知差异)")
    return problems, "; ".join(notes)


def check_l0_08(m, plugin_dir, gate):
    """版本一致性 + 可选单提交检查。返回 (问题清单, 备注)。"""
    problems = []
    version = m.get("version")
    changelog = plugin_dir / "CHANGELOG.md"
    top = None
    if changelog.exists():
        for line in changelog.read_text(encoding="utf-8").splitlines():
            mm = re.match(r"^## (\d+\.\d+\.\d+)\s*$", line)
            if mm:
                top = mm.group(1)
                break
    if top is None:
        problems.append("CHANGELOG.md 未找到 '## <版本>' 条目")
    elif top != version:
        problems.append("version(%s) != CHANGELOG 最新条目(%s)" % (version, top))

    note = "version=%s CHANGELOG=%s" % (version, top)
    if gate:
        try:
            head = subprocess.run(["git", "-c", "safe.directory=*", "-C", str(plugin_dir), "rev-parse", "--abbrev-ref", "HEAD"],
                                  capture_output=True, text=True, check=True).stdout.strip()
            base = "main"
            base_ok = subprocess.run(["git", "-c", "safe.directory=*", "-C", str(plugin_dir), "rev-parse", "--verify", "--quiet", base],
                                     capture_output=True, text=True).returncode == 0
            if not base_ok:
                base = "origin/main"
            n = subprocess.run(["git", "-c", "safe.directory=*", "-C", str(plugin_dir), "rev-list", "--count", "%s..HEAD" % base],
                               capture_output=True, text=True, check=True).stdout.strip()
            n = int(n)
            note += "; branch=%s ahead=%d" % (head, n)
            if n != 1:
                problems.append("分支 %s 相对 %s 有 %d 个提交,发版要求单提交" % (head, base, n))
        except subprocess.CalledProcessError as e:
            problems.append("git 检查失败: %s" % e.stderr.strip())
    return problems, note


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("plugin_dir")
    ap.add_argument("--sibling", default="")
    ap.add_argument("--gate", action="store_true")
    args = ap.parse_args()

    import os
    ndjson = os.environ.get("VERIFY_NDJSON")
    if not ndjson:
        print("VERIFY_NDJSON 未设置", file=sys.stderr)
        return 2

    plugin_dir = Path(args.plugin_dir).resolve()
    m = json.loads((plugin_dir / "plugin.json").read_text(encoding="utf-8"))

    with CaseTimer() as t:
        problems = check_l0_01(m)
    check(ndjson, "X-L0-01", not problems,
          "结构校验通过(id=%s version=%s)" % (m.get("id"), m.get("version")),
          "结构校验失败", problems)

    with CaseTimer() as t:
        if args.sibling:
            other_dir = Path(args.sibling).resolve()
            try:
                m_other = json.loads((other_dir / "plugin.json").read_text(encoding="utf-8"))
                problems, notes = check_l0_02(m, m_other)
            except (OSError, json.JSONDecodeError) as e:
                problems, notes = ["sibling 清单读取失败(%s): %s" % (other_dir, e)], ""
            check(ndjson, "X-L0-02", not problems,
                  "双清单结构一致(sibling=%s)%s" % (other_dir.name, ("; " + notes) if notes else ""),
                  "双清单结构不一致", problems)
        else:
            record(ndjson, "X-L0-02", "skip", note="未提供 --sibling;发版门槛(G0)要求提供")
            print("SKIP X-L0-02: 未提供 --sibling")

    with CaseTimer() as t:
        problems, note = check_l0_03(m, plugin_dir)
    check(ndjson, "X-L0-03", not problems, note, "引用一致性失败", problems)

    with CaseTimer() as t:
        problems = check_l0_04(m)
    check(ndjson, "X-L0-04", not problems,
          "权限最小化(%d 项,均带 args 限定)" % len(m.get("permissions", [])),
          "权限最小化失败", problems)

    with CaseTimer() as t:
        problems, note = check_l0_08(m, plugin_dir, args.gate)
    check(ndjson, "X-L0-08", not problems, note, "版本一致性失败", problems)

    return 1 if FAILURES else 0


if __name__ == "__main__":
    sys.exit(main())
