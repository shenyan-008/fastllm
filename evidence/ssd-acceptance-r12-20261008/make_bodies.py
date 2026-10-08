#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""r12 验收请求体生成器（#5/#6/#7）。

在项目目录内构造派生自 r11 正文风格的请求体：
  - 6 个互不相同、长度接近的短前缀（用于 L2-on SSD 未命中 / 命中 / 读样本）
  - 1 个短控制前缀（同类但更短，必须写满一个检查点）
  - 1 个长前缀（256K 压力，按目标 token 数裁剪，并上报精确 token 数）

只写 r12 证据目录，不碰产品代码、模型目录与 r11 证据。
用法：python3 make_bodies.py
"""
from pathlib import Path
import json
import sys

R12 = Path(__file__).resolve().parent
SHORT_TARGET_TOKENS = 5332
CONTROL_TARGET_TOKENS = 1600
LONG_TARGET_TOKENS = int(sys.argv[1]) if len(sys.argv) > 1 else 250000
N_SHORT = 7  # A–F 已知会被 L2 缓存，G 专门用于"SSD 中无该前缀"的决定性未命中

FILLER = (
    "第{n}条记录：缓存对象状态正常，数据校验完整，验证读取和写入的一致性。"
)
TAIL = (
    "\n记录结束。请连续输出编号的 60 条中文短句，说明数据校验和读取写入注意事项；"
    "每条至少 16 个字，不要省略。"
)


def build_user_text(marker: str, target_tokens: int) -> str:
    """用固定句式拼出约 target_tokens 个中文 token 的正文。

    中文 token ≈ 1.0–1.4 字，这里按 1.2 字/token 估算后循环填充，
    最终精确 token 数由运行时日志（requested_tokens）确认。
    """
    header = f"R12_CACHE_MATRIX_{marker}_20261008。请按用户要求回答。\n"
    # 每条约 40 个中文字符
    per_record_chars = len(FILLER.format(n=1))
    budget_chars = int(target_tokens * 1.2)
    n = max(1, (budget_chars - len(header) - len(TAIL)) // per_record_chars)
    body = "".join(FILLER.format(n=i) for i in range(1, n + 1))
    return header + body + TAIL


def write_body(path: Path, marker: str, target_tokens: int) -> str:
    text = build_user_text(marker, target_tokens)
    body = {
        "model": "Qwen3.8-27B-FP8",
        "messages": [
            {"role": "system", "content": f"R12_CACHE_MATRIX_{marker}。请按用户要求回答。"},
            {"role": "user", "content": text},
        ],
        "temperature": 0,
        "max_tokens": 32,
        "stream": False,
    }
    path.write_text(json.dumps(body, ensure_ascii=False, indent=1) + "\n")
    return text


def main():
    bodies = R12 / "bodies"
    (bodies / "short").mkdir(parents=True, exist_ok=True)
    (bodies / "long").mkdir(parents=True, exist_ok=True)
    manifest = {}
    for i, marker in enumerate("ABCDEFG"[:N_SHORT]):
        text = write_body(bodies / "short" / f"short-{marker}.json", f"SHORT{marker}", SHORT_TARGET_TOKENS)
        manifest[f"short-{marker}"] = {"chars": len(text), "approx_tokens": SHORT_TARGET_TOKENS}
    text = write_body(bodies / "short" / "control-C1.json", "CONTROL", CONTROL_TARGET_TOKENS)
    manifest["control-C1"] = {"chars": len(text), "approx_tokens": CONTROL_TARGET_TOKENS}
    text = write_body(bodies / "long" / "long-L1.json", "LONG", LONG_TARGET_TOKENS)
    manifest["long-L1"] = {"chars": len(text), "approx_tokens": LONG_TARGET_TOKENS}
    (bodies / "manifest.json").write_text(
        json.dumps(
            {
                "short_target_tokens": SHORT_TARGET_TOKENS,
                "control_target_tokens": CONTROL_TARGET_TOKENS,
                "long_target_tokens": LONG_TARGET_TOKENS,
                "note": "approx_tokens 为生成估算；精确 token 数以运行时 requested_tokens 日志为准",
                "bodies": manifest,
            },
            ensure_ascii=False,
            indent=2,
        )
        + "\n"
    )
    for name, info in manifest.items():
        print(f"{name}: {info['chars']} chars (≈{info['approx_tokens']} tokens)")


if __name__ == "__main__":
    main()
