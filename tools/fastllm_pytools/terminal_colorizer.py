"""Color FastLLM event lines for a terminal while keeping the log plain text.

The service is commonly started as ``server 2>&1 | tee server.log``.  In that
layout the service stdout is a pipe, so an ``isatty(stdout)`` check cannot
decide whether a human terminal is present.  This small process owns the
plain-text log file and writes a separately colorized copy to ``/dev/tty``.
"""

from __future__ import annotations

import argparse
import os
import re
import sys
from typing import Iterable, TextIO


ANSI_RESET = "\033[0m"
def _ansi256(code: int) -> str:
    return f"\033[38;5;{code}m"


COLORS = {
    "cache": _ansi256(51),       # L1; L2/L3/MISS are selected below
    "vision": _ansi256(45),
    "prefill": _ansi256(117),
    "decode": "\033[32m" + _ansi256(46),
    "output": _ansi256(40),
    "tool": _ansi256(201),
    "pstate": _ansi256(129),
    "warning": _ansi256(220),
    "error": "\033[31m" + _ansi256(196),
    "startup": _ansi256(250),
    "progress": _ansi256(82),
}

CACHE_COLORS = {
    "L1": _ansi256(51),
    "L2": _ansi256(45),
    "L3": _ansi256(39),
    "MISS": _ansi256(33),
}

_ANSI_RE = re.compile(r"\x1b\[[0-?]*[ -/]*[@-~]")
_EVENT_RE = re.compile(r"\[fastllm-event\].*?\bcategory=(?P<category>[^\s]+)")
_EVENT_NAME_RE = re.compile(r"\bevent=(?P<event>[^\s]+)")
_SOURCE_TIER_RE = re.compile(r"\bsource_tier=(?P<tier>L1|L2|L3|MISS)\b")

# Presentation only. Producers emit the same complete stream in user/debug.
# Each displayed value is copied from one original event; no aggregation or
# replacement measurements belong in this module.
_USER_EVENT_FIELDS = {
    ("startup", "request_received"): {"path"},
    ("cache", "cache_candidates"): {
        "l1_resident_tokens", "l2_host_tokens", "combined_local_tokens", "l2_query_status",
    },
    ("cache", "cache_result"): {
        "source_tier", "promoted_to", "source_tokens", "effective_reused_tokens",
        "missed_input_tokens", "lookup_ms", "read_ms", "restore_ms", "promote_ms",
        "read_mib_s", "restore_tokens_s", "reason", "l2_query_status",
    },
    ("prefill", "prefill"): {"tokens", "elapsed_ms", "speed_tokens_s"},
    ("output", "first_token"): {"ttft_ms"},
    ("output", "request_finished"): {
        "status", "reason", "output_tokens", "cached_input_tokens",
        "effective_reused_tokens", "missed_input_tokens", "elapsed_ms",
    },
    ("tool", "tool_call"): {"count", "name"},
    ("vision", "vision_cache_lookup_result"): {"hit", "lookup_ms", "bytes"},
    # The existing mixed GPU/RAM tier label is not evidence of GPU residency.
    ("vision", "vision_cache_restore"): {"bytes", "vision_ssd_load_mib_s"},
    ("vision", "vision_encode_end"): {
        "elapsed_ms", "features", "cache_hits", "cache_misses",
    },
}
_USER_ID_FIELDS = {"source", "category", "request", "request_id", "public_request",
                   "public_request_id", "event"}
_FIELD_RE = re.compile(
    r"(?<!\S)([A-Za-z_][A-Za-z0-9_]*)=(.*?)(?=\s+[A-Za-z_][A-Za-z0-9_]*=|$)")
_READY_RE = re.compile(r"^INFO:\s+Uvicorn running on ")
_TRACEBACK_CONTINUATION_RE = re.compile(
    r"^(?:[ \t]+\S|(?:[A-Za-z_][\w.]*)(?:Error|Exception|Interrupt):)")


def observability_mode(value: str | None = None) -> str:
    """Resolve the presentation mode without changing the server itself."""

    value = os.environ.get("FASTLLM_OBSERVABILITY_MODE", "off") if value is None else value
    value = str(value).strip().lower()
    return value if value in {"off", "user", "debug"} else "off"


def strip_ansi(text: str) -> str:
    """Return *text* without terminal control sequences."""

    return _ANSI_RE.sub("", text)


def _legacy_category(line: str) -> str | None:
    """Map older human-readable FastLLM prefixes to the same palette."""

    if "[Prefix" in line or "[PrefixCache]" in line:
        return "cache"
    if "[Vision]" in line:
        return "vision"
    if "[Prompt]" in line or "Prefill" in line:
        return "prefill"
    if "[Decode]" in line or "[Output]" in line:
        return "decode"
    if "Tool parser" in line or "tool_parser" in line or "tool call" in line:
        return "tool"
    if "P-State" in line or "pstate" in line.lower():
        return "pstate"
    if "WARNING" in line or " warning" in line.lower():
        return "warning"
    if "ERROR" in line or " error" in line.lower():
        return "error"
    if "[Fastllm]" in line or "server_start" in line:
        return "startup"
    return None


def category_for_line(line: str) -> str | None:
    """Return the event category used to color *line*, if one is known."""

    match = _EVENT_RE.search(line)
    if match:
        return match.group("category")
    return _legacy_category(line)


def project_user_line(line: str) -> str | None:
    """Select core fields from one debug event without deriving any values."""

    plain = strip_ansi(line)
    match = _EVENT_RE.search(plain)
    if not match:
        upper = plain.upper()
        if (_READY_RE.match(plain) or category_for_line(plain) in {"warning", "error"}
                or any(word in upper for word in ("FATAL", "TRACEBACK", "EXCEPTION"))):
            return plain
        return None
    body = plain[plain.index("[fastllm-event]") + len("[fastllm-event]"):].rstrip("\r\n")
    fields = list(_FIELD_RE.finditer(body))
    values = {item[1]: item[2] for item in fields}
    category, event = values.get("category"), values.get("event")
    if category in {"warning", "error"}:
        return plain
    allowed = _USER_EVENT_FIELDS.get((category, event))
    if allowed is None:
        return None
    # Scheduler progress currently has no trustworthy native generation window;
    # Python callback/request-average rates are diagnostics, so neither is
    # selected as native decode. The raw stream retains all original fields.
    if category == "prefill" and values.get("source") != "native":
        return None
    # Native generation completion may precede tool parsing. Only the API
    # lifecycle event represents request completion in the user projection.
    if event == "request_finished" and values.get("source") != "python":
        return None
    identities = _USER_ID_FIELDS.copy()
    if any(values.get(key) for key in ("public_request_id", "public_request", "request_id")):
        identities.discard("request")
    selected = [item[0] for item in fields if item[1] in allowed or item[1] in identities]
    suffix = "\n" if plain.endswith("\n") else ""
    return "[fastllm-event] " + " ".join(selected) + suffix


def user_line_allowed(line: str) -> bool:
    """Return whether a ready-phase line has a user projection."""

    return project_user_line(line) is not None


def colorize_line(line: str) -> str:
    """Add ANSI color to one line, leaving unknown lines unchanged."""

    plain = strip_ansi(line)
    category = category_for_line(plain)
    color = None
    if category == "cache":
        source = _SOURCE_TIER_RE.search(plain)
        color = CACHE_COLORS.get(source.group("tier")) if source else None
    color = color or COLORS.get(category or "")
    if not color:
        return plain
    body = plain[:-1] if plain.endswith("\n") else plain
    suffix = "\n" if plain.endswith("\n") else ""
    return f"{color}{body}{ANSI_RESET}{suffix}"


def process_lines(
    lines: Iterable[str],
    log_stream: TextIO,
    terminal_stream: TextIO | None = None,
    mode: str | None = None,
    raw_stream: TextIO | None = None,
) -> None:
    """Keep complete plain logs; project only the ready-phase user terminal."""

    mode = observability_mode(mode)
    ready = False
    traceback_active = False
    for line in lines:
        plain = strip_ansi(line)
        log_stream.write(plain)
        log_stream.flush()
        if raw_stream is not None:
            raw_stream.write(plain)
            raw_stream.flush()
        if mode == "off" or not ready:
            # The ready marker itself is part of unchanged startup output.
            if terminal_stream is not None:
                terminal_stream.write(plain)
                terminal_stream.flush()
            if _READY_RE.match(plain):
                ready = True
            continue
        visible = plain
        if mode == "user":
            continuation = traceback_active and (
                not plain.strip() or _TRACEBACK_CONTINUATION_RE.match(plain))
            if not continuation:
                traceback_active = "Traceback (most recent call last):" in plain
                visible = project_user_line(plain)
            if visible is None:
                continue
        if terminal_stream is not None:
            terminal_stream.write(colorize_line(visible))
            terminal_stream.flush()


def _main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--log", required=True, help="plain-text log path")
    parser.add_argument(
        "--raw-log",
        default=None,
        help="optional complete plain-text stream; never filtered by presentation mode",
    )
    parser.add_argument("--tty", default="/dev/tty", help="terminal device (default: /dev/tty)")
    parser.add_argument(
        "--mode",
        choices=("off", "user", "debug"),
        default=None,
        help="presentation mode (default: FASTLLM_OBSERVABILITY_MODE or off)",
    )
    args = parser.parse_args(argv)

    terminal: TextIO | None = None
    try:
        terminal = open(args.tty, "w", encoding="utf-8", buffering=1)
    except OSError:
        # A detached service still gets a complete plain log.  Do not inject
        # ANSI into stdout, because callers may be collecting it as a file.
        terminal = None
    interrupted = False
    try:
        with open(args.log, "a", encoding="utf-8", buffering=1) as log:
            raw = (
                open(args.raw_log, "a", encoding="utf-8", buffering=1)
                if args.raw_log else None
            )
            try:
                process_lines(sys.stdin, log, terminal, args.mode, raw)
            except KeyboardInterrupt:
                # SIGINT is expected when the foreground server is stopped.
                # Return its conventional status without printing a traceback
                # into the user's terminal or plain-text server.log.
                interrupted = True
            finally:
                if raw is not None:
                    raw.close()
    finally:
        if terminal is not None:
            terminal.close()
    return 130 if interrupted else 0


if __name__ == "__main__":
    raise SystemExit(_main())
