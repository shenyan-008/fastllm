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

_USER_EVENTS = {
    ("startup", "request_received"),
    ("cache", "cache_result"),
    ("prefill", "prefill"),
    ("progress", "progress"),
    ("output", "first_token"),
    ("output", "output"),
    ("output", "request_finished"),
    ("tool", "tool_parser_selected"),
    ("tool", "tool_call"),
    ("vision", "vision_encode_begin"),
    ("vision", "vision_prepare_end"),
    ("vision", "vision_cache_lookup"),
    ("vision", "vision_cache_lookup_result"),
    ("vision", "vision_cache_restore"),
    ("vision", "vision_encode_end"),
}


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


def user_line_allowed(line: str) -> bool:
    """Return whether a line belongs in the user-facing stream.

    The server still has legacy C++/loader writers.  In user mode the
    presentation process is the final boundary that prevents those internal
    lines from contaminating the terminal and the plain-text user log.
    """

    plain = strip_ansi(line)
    match = _EVENT_RE.search(plain)
    if match:
        category = match.group("category")
        event_match = _EVENT_NAME_RE.search(plain)
        event = event_match.group("event") if event_match else ""
        return (category, event) in _USER_EVENTS or category in {"warning", "error"}
    upper = plain.upper()
    if any(marker in upper for marker in ("ERROR", "FATAL", "TRACEBACK", "EXCEPTION")):
        return True
    if "Application startup complete" in plain or "Uvicorn running on" in plain:
        return True
    if '" 200 ' in plain and ("/v1/" in plain or "/health" in plain):
        return True
    return False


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
    """Write plain lines, an optional exact raw stream, and terminal output."""

    mode = observability_mode(mode)
    ready = False
    for line in lines:
        if raw_stream is not None:
            raw_stream.write(line)
            raw_stream.flush()
        plain = strip_ansi(line)
        if mode == "debug" and not ready:
            # Startup is an untouched FastLLM stream. Uvicorn logs this marker
            # from Server.startup before the subclass startup hook returns;
            # only subsequent lines belong to the debug presentation channel.
            log_stream.write(plain)
            log_stream.flush()
            if terminal_stream is not None:
                terminal_stream.write(plain)
                terminal_stream.flush()
            if "Uvicorn running on " in plain:
                ready = True
            continue
        if mode == "user" and not user_line_allowed(plain):
            continue
        log_stream.write(plain)
        log_stream.flush()
        if terminal_stream is not None:
            terminal_stream.write(plain if mode == "off" else colorize_line(plain))
            terminal_stream.flush()


def _main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--log", required=True, help="plain-text log path")
    parser.add_argument(
        "--raw-log",
        default=None,
        help="optional raw input stream; preserves every incoming line before ANSI stripping",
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
