#!/usr/bin/env python3
"""粗略检查 shell 脚本里「用了但没有赋值」的变量（找出像官方 initramfs 里 OSNAME 那样的疏漏）。

做法：对每个脚本，收集它用到的变量（$VAR、${VAR…}），减去
  * 脚本自己赋值的变量（VAR=…、local VAR=…、for VAR in、read VAR、export VAR=…）；
  * 一组「公共来源」脚本里赋值的变量（比如 /etc/profile.d/*.sh、设备 quirk 脚本 —— 这些脚本会互相 source，
    单看一个脚本会误报）；
  * shell 的特殊变量、位置参数、函数名。
剩下的逐个脚本打印出来，由人判断是真的漏了，还是来自 cmdline / 设置系统 / 运行时环境。

这是粗略的文本分析，不求精确，只求不漏掉明显的问题。

用法：
  check-variables.py cpio <cpio.gz>                 # 检查 cpio 归档里的 init、functions、device.init
  check-variables.py dir <目录> [目录…]             # 第一个目录里的脚本是「公共来源」，其余目录（或文件）里的脚本逐个检查
"""
import gzip
import re
import sys

SPECIAL = set("""IFS PATH HOME PWD OLDPWD OPTIND PS1 PS2 PS4 LINENO FUNCNAME RANDOM SECONDS PPID UID EUID SHLVL
REPLY BASH_SOURCE BASH_LINENO PIPESTATUS COLUMNS LINES TERM LANG LC_ALL""".split())
ASSIGN_RES = [
    re.compile(r"^\s*(?:export\s+|local\s+|readonly\s+|declare\s+(?:-[a-zA-Z]+\s+)?)([A-Za-z_][A-Za-z0-9_]*)=", re.M),
    re.compile(r"^\s*([A-Za-z_][A-Za-z0-9_]*)=", re.M),
    re.compile(r"\blocal\s+([^\n|;&]*)", re.M),  # local a=1 b=2 c：一行的多个
    re.compile(r"\bfor\s+([A-Za-z_][A-Za-z0-9_]*)\s+in\b"),
    re.compile(r"\bread\s+(?:-[a-zA-Z]+\s+)*([A-Za-z_][A-Za-z0-9_]*)"),
    re.compile(r"\bread\s+(?:-[a-zA-Z]+\s+)*(.+)"),
]


def strip_comments(text):
    out = []
    for line in text.splitlines():
        q = None
        res = []
        i = 0
        while i < len(line):
            c = line[i]
            if q:
                res.append(c)
                if c == q:
                    q = None
            elif c in "\"'":
                q = c
                res.append(c)
            elif c == "\\" and i + 1 < len(line):
                res.append(line[i:i + 2])
                i += 1
            elif c == "#":
                break
            else:
                res.append(c)
            i += 1
        out.append("".join(res))
    return "\n".join(out)


def used_vars(code):
    names = set(re.findall(r"\$\{([A-Za-z_][A-Za-z0-9_]*)", code))
    names |= set(re.findall(r"\$([A-Za-z_][A-Za-z0-9_]*)", code))
    return names


def assigned_vars(code):
    names = set()
    for rx in ASSIGN_RES[:2]:
        names |= set(rx.findall(code))
    for m in ASSIGN_RES[2].finditer(code):
        names |= set(re.findall(r"(?:^|\s)([A-Za-z_][A-Za-z0-9_]*)=", " " + m.group(1)))
        names |= set(x for x in re.findall(r"(?:^|\s)([A-Za-z_][A-Za-z0-9_]*)\s*$", " " + m.group(1)))
    names |= set(ASSIGN_RES[3].findall(code))
    for m in ASSIGN_RES[4].finditer(code):
        names |= set(re.findall(r"[A-Za-z_][A-Za-z0-9_]*", m.group(1)))
    funcs = set(re.findall(r"^\s*([A-Za-z_][A-Za-z0-9_]*)\s*\(\)\s*\{", code, re.M))
    funcs |= set(re.findall(r"^\s*function\s+([A-Za-z_][A-Za-z0-9_]*)", code, re.M))
    return names, funcs


def analyse(name, text, pool_assigned, pool_funcs):
    code = strip_comments(text)
    used = used_vars(code)
    own, funcs = assigned_vars(code)
    missing = sorted(v for v in used if v not in own and v not in pool_assigned and v not in funcs
                     and v not in pool_funcs and v not in SPECIAL and not v.isdigit())
    return missing


def read_newc(data):
    entries = []
    pos = 0
    while pos + 110 <= len(data):
        if data[pos:pos + 6] != b"070701":
            break
        f = [int(data[pos + 6 + i * 8:pos + 14 + i * 8], 16) for i in range(13)]
        namesize, filesize = f[11], f[6]
        name = data[pos + 110:pos + 110 + namesize - 1].decode("utf-8", "replace")
        pos = (pos + 110 + namesize + 3) & ~3
        content = data[pos:pos + filesize]
        pos = (pos + filesize + 3) & ~3
        if name == "TRAILER!!!":
            break
        entries.append((name, content))
    return entries


def main():
    mode = sys.argv[1]
    if mode == "cpio":
        entries = read_newc(gzip.decompress(open(sys.argv[2], "rb").read()))
        texts = {n: c.decode("utf-8", "replace") for n, c in entries if n in ("init", "functions", "device.init")}
        pool = set()
        pool_funcs = set()
        for t in texts.values():
            a, f = assigned_vars(strip_comments(t))
            pool |= a
            pool_funcs |= f
        for n in ("init", "functions"):
            if n in texts:
                m = analyse(n, texts[n], pool, pool_funcs)
                print("%s: 用到但没有赋值的变量: %s" % (n, ", ".join(m) if m else "（无）"))
        return
    pool_dir = sys.argv[2]
    targets = sys.argv[3:]
    import os
    pool = set()
    pool_funcs = set()

    def scripts_in(path):
        if os.path.isfile(path):
            yield path
            return
        for root, _, files in os.walk(path):
            for f in files:
                yield os.path.join(root, f)

    for p in scripts_in(pool_dir):
        try:
            t = open(p, encoding="utf-8", errors="replace").read()
        except OSError:
            continue
        if "\0" in t[:2000]:
            continue
        a, f = assigned_vars(strip_comments(t))
        pool |= a
        pool_funcs |= f
    for target in targets:
        for p in scripts_in(target):
            try:
                t = open(p, encoding="utf-8", errors="replace").read()
            except OSError:
                continue
            if "\0" in t[:2000]:
                continue
            m = analyse(p, t, pool, pool_funcs)
            if m:
                print("%s: %s" % (os.path.relpath(p, target) if os.path.isdir(target) else p, ", ".join(m)))


if __name__ == "__main__":
    main()
