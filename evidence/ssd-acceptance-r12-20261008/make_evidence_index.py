#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""r12 证据索引：对 r12 内非缓存证据文件 + 被引用的 r11 结论文件算 SHA256。

排除：缓存目录（*-cache/）、控制日志（control.log）、二进制（.so/.sqlite3/.o），
以及本索引自身，避免自引用。
"""
from pathlib import Path
import hashlib

R12 = Path(__file__).resolve().parent
REPO = R12.parents[1]
SELF = {"EVIDENCE_INDEX.sha256"}
EXCLUDE_BASENAMES = {
    "control.log", ".lease", ".append", ".lifecycle", ".metadata", ".writers",
    "catalog.sqlite3", "catalog.sqlite3-shm", "catalog.sqlite3-wal", "FORMAT",
}
EXCLUDE_SUFFIXES = (".so", ".o", ".a", ".pyc")


def sha256(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def excluded(path: Path) -> bool:
    rel = "/" + str(path.relative_to(R12)).replace("\\", "/")
    if "/cache-" in rel or "/cache/" in rel or "/v4/" in rel:
        return True
    if path.name in EXCLUDE_BASENAMES or path.name in SELF:
        return True
    return path.name.endswith(EXCLUDE_SUFFIXES)


def main():
    entries = []
    for path in sorted(R12.rglob("*")):
        if not path.is_file() or excluded(path):
            continue
        entries.append((str(path.relative_to(REPO)), sha256(path)))
    # 被引用的 r11 结论文件（只登记判定与报告，不登记缓存/二进制）
    r11 = REPO / "evidence" / "ssd-overall-acceptance-20261008-r11"
    for name in ("ACCEPTANCE_RESULT.md", "verdict.json", "tier-summary.json", "timeout-comparison.json"):
        p = r11 / name
        if p.exists():
            entries.append((str(p.relative_to(REPO)), sha256(p)))
    entries.sort()
    out = R12 / "EVIDENCE_INDEX.sha256"
    with out.open("w", encoding="utf-8") as f:
        for rel, digest in entries:
            f.write(f"{digest}  {rel}\n")
    total = sum((REPO / rel).stat().st_size for rel, _ in entries)
    print(f"wrote {out.name}: {len(entries)} files, {total / 1048576:.2f} MiB")


if __name__ == "__main__":
    main()
