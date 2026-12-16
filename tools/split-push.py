#!/usr/bin/env python3
"""把一个大提交（例如整棵 Linux 源码）拆成若干提交，逐批推送。

用途：整树一次性 push 的 pack 太大时（例如经 gh-proxy 被 413 拒绝），
按「未压缩字节」把文件分成若干块，每块一个提交、推一次，最终树与原始提交完全一致。

用法:
    split-push.py --repo ~/v168/kernel --ref 413ee46 --remote https://gh-proxy.com/https://github.com/owner/repo.git \
                  --branch v168-7.3.9 --target-mb 250 [--dry-run]

注意：
- 会临时改写仓库 index（先 read-tree，结束后恢复到最终提交），不改工作区文件；
- 每批推送时远端分支必须尚不存在或能快进；
- 推送走 git push，凭据由 credential.helper 提供；--dry-run 只建提交不推送。
"""

import argparse
import subprocess
import sys


def git(repo, args, data=None, check=True):
    return subprocess.run(["git", "-C", repo] + args, input=data,
                          capture_output=True, check=check)


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--repo", required=True, help="本地仓库目录")
    ap.add_argument("--ref", required=True, help="要拆分的提交（完整树）")
    ap.add_argument("--remote", required=True, help="推送目标 URL")
    ap.add_argument("--branch", required=True, help="远端分支名")
    ap.add_argument("--target-mb", type=int, default=250, help="每批未压缩字节上限（默认 250）")
    ap.add_argument("--dry-run", action="store_true")
    args = ap.parse_args()

    target = args.target_mb * 1024 * 1024
    raw = git(args.repo, ["ls-tree", "-r", "-z", args.ref]).stdout
    files = []
    for rec in raw.split(b"\0"):
        if not rec:
            continue
        meta, path = rec.split(b"\t", 1)
        mode, typ, sha = meta.split(b" ")
        files.append((mode, sha, path))
    if not files:
        sys.exit("没有文件")

    shas = sorted({f[1] for f in files})
    out = git(args.repo, ["cat-file", "--batch-check"],
              data=b"".join(s + b"\n" for s in shas)).stdout.decode()
    sizes = {}
    for line in out.splitlines():
        sha, typ, size = line.split()
        sizes[sha.encode()] = int(size)

    files.sort(key=lambda f: f[2])
    chunks, cur, cursz = [], [], 0
    for f in files:
        cur.append(f)
        cursz += sizes[f[1]]
        if cursz >= target:
            chunks.append(cur)
            cur, cursz = [], 0
    if cur:
        chunks.append(cur)
    print("files: %d, chunks: %d, raw MB: %s" % (
        len(files), len(chunks),
        [round(sum(sizes[f[1]] for f in c) / 1048576, 1) for c in chunks]))

    git(args.repo, ["read-tree", args.ref])
    git(args.repo, ["read-tree", "--empty"])
    prev = tip = None
    for idx, chunk in enumerate(chunks, 1):
        info = b"".join(m + b" " + s + b"\t" + p + b"\0" for m, s, p in chunk)
        git(args.repo, ["update-index", "--add", "-z", "--index-info"], data=info)
        tree = git(args.repo, ["write-tree"]).stdout.decode().strip()
        cmd = ["commit-tree", tree, "-m", "上游源码基线（分批上传 %d/%d）" % (idx, len(chunks))]
        if prev:
            cmd += ["-p", prev]
        commit = git(args.repo, cmd).stdout.decode().strip()
        print("commit %d/%d %s" % (idx, len(chunks), commit[:10]))
        if not args.dry_run:
            r = subprocess.run(
                ["git", "-C", args.repo, "-c", "http.version=HTTP/1.1", "push",
                 args.remote, "%s:refs/heads/%s" % (commit, args.branch)],
                capture_output=True, text=True)
            if r.returncode != 0:
                print((r.stderr or "")[-400:])
                sys.exit("push 失败于第 %d 批" % idx)
        prev = tip = commit

    expected = git(args.repo, ["rev-parse", args.ref + "^{tree}"]).stdout.decode().strip()
    got = git(args.repo, ["rev-parse", tip + "^{tree}"]).stdout.decode().strip()
    print("tree match:", expected == got)
    if expected != got:
        sys.exit("最终树不一致")
    if not args.dry_run:
        git(args.repo, ["update-ref", "refs/heads/" + args.branch, tip])
    git(args.repo, ["read-tree", tip])
    print("done, tip:", tip)


if __name__ == "__main__":
    main()
