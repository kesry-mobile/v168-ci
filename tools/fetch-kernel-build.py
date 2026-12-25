#!/usr/bin/env python3
# SPDX-License-Identifier: BSD-2-Clause-Patent
#
# 找到「指定内核分支最近一次成功的构建」的 run，下载它的 v168-build 产物并解压到指定目录。
# 只用标准库。
#
# 为什么不直接取最新一次成功的构建：内核的 build 工作流可以构建不同分支，列表接口不带分支信息。
# 这里逐个查看最近成功的 run，读它产物里的 build-info.txt（里面有 kernel_commit），再用内核仓库的
# 分支引用确认这个提交属于目标分支。
#
# 用法：tools/fetch-kernel-build.py --repo kesry-mobile/v168-ci --kernel-repo kesry-mobile/kernel
#            --branch v168-7.3.9 --dest kbin [--token-file PATH]
# token 也可以用环境变量 GH_TOKEN 传入。

import argparse
import io
import json
import os
import sys
import urllib.error
import urllib.request
import zipfile

API = "https://api.github.com"


def api(url: str, token: str) -> dict | list:
    req = urllib.request.Request(url, headers={
        "Authorization": "Bearer " + token,
        "Accept": "application/vnd.github+json",
        "User-Agent": "v168-ci",
    })
    with urllib.request.urlopen(req, timeout=120) as resp:
        return json.load(resp)


def download(url: str, token: str) -> bytes:
    """下载产物。产物地址会 302 到 Azure 的签名存储，那里不能再带 GitHub 的 token（会 401），
    所以先不带认证请求、只取跳转目标，再不带认证地下载。"""
    class NoRedirect(urllib.request.HTTPRedirectHandler):
        def redirect_request(self, req, fp, code, msg, headers, newurl):  # noqa: D401
            return None

    opener = urllib.request.build_opener(NoRedirect)
    req = urllib.request.Request(url, headers={
        "Authorization": "Bearer " + token,
        "Accept": "application/vnd.github+json",
        "User-Agent": "v168-ci",
    })
    try:
        with opener.open(req, timeout=120) as resp:
            location = resp.headers.get("Location")
    except urllib.error.HTTPError as e:
        if e.code not in (301, 302, 303, 307, 308):
            raise
        location = e.headers.get("Location")
    if not location:
        raise RuntimeError("产物地址没有跳转到下载位置")
    plain = urllib.request.Request(location, headers={"User-Agent": "v168-ci"})
    with urllib.request.urlopen(plain, timeout=900) as resp:
        return resp.read()


def branch_head(kernel_repo: str, branch: str, token: str) -> str:
    ref = api(f"{API}/repos/{kernel_repo}/git/ref/heads/{branch}", token)
    return ref["object"]["sha"]


def commit_is_on_branch(kernel_repo: str, branch: str, commit: str, token: str) -> bool:
    """提交是否在分支的历史里：比较到分支头（最多 200 个提交）。"""
    head = branch_head(kernel_repo, branch, token)
    if commit == head:
        return True
    page = 1
    while page <= 4:
        commits = api(f"{API}/repos/{kernel_repo}/commits?sha={head}&per_page=100&page={page}", token)
        if not commits:
            return False
        for c in commits:
            if c["sha"].startswith(commit) or commit.startswith(c["sha"][:len(commit)]):
                return True
        page += 1
    return False


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--repo", required=True, help="v168-ci 仓库，如 owner/v168-ci")
    ap.add_argument("--kernel-repo", required=True, help="内核仓库，如 owner/kernel")
    ap.add_argument("--branch", required=True, help="内核分支，如 v168-7.3.9")
    ap.add_argument("--dest", required=True)
    ap.add_argument("--lookback", type=int, default=8, help="最多查看多少次成功的构建")
    args = ap.parse_args()

    token = os.environ.get("GH_TOKEN")
    if not token:
        print("::error::需要 GH_TOKEN", file=sys.stderr)
        return 1

    runs = api(f"{API}/repos/{args.repo}/actions/workflows/build.yml/runs?status=success&per_page={args.lookback}", token)
    for run in runs.get("workflow_runs", []):
        run_id = run["id"]
        try:
            arts = api(f"{API}/repos/{args.repo}/actions/runs/{run_id}/artifacts", token)
            art = next((a for a in arts.get("artifacts", []) if a["name"] == "v168-build" and not a["expired"]), None)
            if art is None:
                print(f"run {run_id}: 没有可用的 v168-build 产物，跳过", flush=True)
                continue
            blob = download(art["url"] + "/zip", token)
            zf = zipfile.ZipFile(io.BytesIO(blob))
            info_name = next((n for n in zf.namelist() if n.endswith("build-info.txt")), None)
            if info_name is None:
                print(f"run {run_id}: 产物里没有 build-info.txt，跳过", flush=True)
                continue
            info = zf.read(info_name).decode("utf-8", "replace")
            commit = ""
            for line in info.splitlines():
                if line.startswith("kernel_commit="):
                    commit = line.split("=", 1)[1].strip()
            if not commit:
                print(f"run {run_id}: build-info.txt 里没有 kernel_commit，跳过", flush=True)
                continue
            if not commit_is_on_branch(args.kernel_repo, args.branch, commit, token):
                print(f"run {run_id}: 内核提交 {commit[:10]} 不在 {args.branch} 上，跳过", flush=True)
                continue
            zf.extractall(args.dest)
            print(f"kernel build run: {run_id}  kernel_commit: {commit}  branch: {args.branch}", flush=True)
            return 0
        except Exception as e:  # noqa: BLE001 - any failure on one run just moves on to the next
            print(f"run {run_id}: 处理失败（{e}），跳过", flush=True)

    print(f"::error::最近 {args.lookback} 次成功的内核构建里没有分支 {args.branch} 的产物", file=sys.stderr)
    return 1


if __name__ == "__main__":
    sys.exit(main())
