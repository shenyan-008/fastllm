#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""生成/校验"候选冻结"基线 manifest（供 runner 的 --baseline-manifest 使用）。

为什么需要：验收硬合同要求"开跑前冻结候选（源码+库指纹）"，且 runner 会拿
--baseline-manifest 与现场比对，不一致就拒跑（方案 §16.2：改动产品后旧矩阵不得继承）。

产物键名与 `测试/ssd_write_acceptance.py::bind_baseline` 兼容（含多种别名）：
  library_sha256 / sha256 / library.sha256
  git_head / head / commit
  git_diff_stat
  prerequisites_all_pass（CPU 全绿才允许置 true；--final-250k 会检查它）

用法（只读仓库 + 只读库文件；**不写仓库、不编译、不启服务**）：
  python3 evidence/tools/make_baseline_manifest.py \
      --library fastllm-ssd-rewrite/build-rewrite/tools/ftllm/libfastllm_tools.so \
      --repo    fastllm-ssd-rewrite \
      --out     evidence/machine-accept-20261001/BASELINE-FROZEN.json \
      [--cpu-green]        # 明确声明"CPU 验收已全绿"，才会把 prerequisites_all_pass 置 true
      [--check  <已有 manifest>]   # 只校验现场与已冻结的 manifest 是否一致（不写文件）
"""
import argparse
import hashlib
import json
import os
import subprocess
import sys
from datetime import datetime


def sha256_file(path: str) -> str:
    digest = hashlib.sha256()
    with open(path, "rb") as handle:
        for block in iter(lambda: handle.read(1 << 20), b""):
            digest.update(block)
    return digest.hexdigest()


def git(repo: str, *args: str) -> str:
    result = subprocess.run(["git", "-C", repo, *args], capture_output=True, text=True)
    if result.returncode != 0:
        raise RuntimeError(f"git {' '.join(args)} 失败: {result.stderr.strip()}")
    return result.stdout.strip()


def exclude_spec(manifest_path: str, repo: str):
    """把 manifest 自身路径从 diff/status 里排除。

    为什么必须排除：manifest 记录了 `git diff --stat`，而 manifest 本身是被跟踪文件；
    重新生成它会让 diff 非空 ⇒ 自己把自己判成"不一致"（本次实测踩到）。
    排除自身后，manifest 可反复生成而不改变判定；**其他任何改动仍会被检出**。
    """
    if not manifest_path:
        return []
    absolute = os.path.abspath(manifest_path)
    relative = os.path.relpath(absolute, os.path.abspath(repo))
    if relative.startswith(".."):
        return []                      # 在仓库外，不参与 diff
    return [f":(exclude){relative}"]


def probe(library: str, repo: str, exclude: list) -> dict:
    if not os.path.isfile(library):
        raise SystemExit(f"库不存在: {library}")
    pathspec = ["--", ".", *exclude]
    return {
        "library": os.path.realpath(library),
        "library_sha256": sha256_file(library),
        "sha256": sha256_file(library),              # 别名
        "library_size": os.path.getsize(library),
        "git_head": git(repo, "rev-parse", "HEAD"),
        "head": git(repo, "rev-parse", "HEAD"),      # 别名
        "git_branch": git(repo, "branch", "--show-current"),
        "git_diff_stat": git(repo, "diff", "--stat", *pathspec),
        "git_status_porcelain": git(repo, "status", "--porcelain", *pathspec),
        "probed_at": datetime.now().isoformat(timespec="seconds"),
    }


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--library", required=True)
    ap.add_argument("--repo", required=True)
    ap.add_argument("--out")
    ap.add_argument("--cpu-green", action="store_true",
                    help="声明 CPU 验收已全绿（才会把 prerequisites_all_pass 置 true）")
    ap.add_argument("--check", help="只校验：现场指纹与这份已冻结 manifest 是否一致")
    args = ap.parse_args()

    current = probe(args.library, args.repo, exclude_spec(args.check or args.out, args.repo))

    if args.check:
        with open(args.check, "r", encoding="utf-8") as handle:
            frozen = json.load(handle)
        problems = []
        for key in ("library_sha256", "git_head", "git_diff_stat"):
            want, got = frozen.get(key), current.get(key)
            if want != got:
                problems.append(f"{key}:\n  frozen={want!r}\n  now   ={got!r}")
        if problems:
            print("BASELINE MISMATCH（拒绝开跑，方案 §16.2）:")
            print("\n".join(problems))
            return 1
        print("BASELINE OK：库 sha256 / git HEAD / git diff --stat 与冻结 manifest 一致")
        print(f"  library_sha256 = {current['library_sha256']}")
        print(f"  git_head       = {current['git_head']}")
        return 0

    payload = dict(current)
    payload["prerequisites_all_pass"] = bool(args.cpu_green)
    payload["schema"] = "ssd-prefix-baseline-v1"
    text = json.dumps(payload, ensure_ascii=False, indent=2)
    if args.out:
        os.makedirs(os.path.dirname(os.path.abspath(args.out)), exist_ok=True)
        with open(args.out, "w", encoding="utf-8") as handle:
            handle.write(text + "\n")
        print(f"已写出冻结 manifest: {args.out}")
    else:
        print(text)
    print(f"library_sha256 = {payload['library_sha256']}")
    print(f"git_head       = {payload['git_head']}")
    print(f"git_diff_stat  = {payload['git_diff_stat'] or '(空:工作区干净)'}")
    if not args.cpu_green:
        print("注意：prerequisites_all_pass=false（未声明 --cpu-green；--final-250k 会因此拒绝）")
    return 0


if __name__ == "__main__":
    sys.exit(main())
