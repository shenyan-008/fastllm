"""Color FastLLM event lines for a terminal while keeping the log plain text.

The service is commonly started as ``server 2>&1 | tee server.log``.  In that
layout the service stdout is a pipe, so an ``isatty(stdout)`` check cannot
decide whether a human terminal is present.  This small process owns the
plain-text log file and writes a separately colorized copy to ``/dev/tty``.
"""

from __future__ import annotations

import argparse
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
_EVENT_RE = re.compile(r"\[fastllm-event\]\s+category=(?P<category>[^\s]+)")
_SOURCE_TIER_RE = re.compile(r"\bsource_tier=(?P<tier>L1|L2|L3|MISS)\b")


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
) -> None:
    """Write plain lines to *log_stream* and colored lines to the terminal."""

    for line in lines:
        plain = strip_ansi(line)
        log_stream.write(plain)
        log_stream.flush()
        if terminal_stream is not None:
            terminal_stream.write(colorize_line(plain))
            terminal_stream.flush()


def _main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--log", required=True, help="plain-text log path")
    parser.add_argument("--tty", default="/dev/tty", help="terminal device (default: /dev/tty)")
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
            try:
                process_lines(sys.stdin, log, terminal)
            except KeyboardInterrupt:
                # SIGINT is expected when the foreground server is stopped.
                # Return its conventional status without printing a traceback
                # into the user's terminal or plain-text server.log.
                interrupted = True
    finally:
        if terminal is not None:
            terminal.close()
    return 130 if interrupted else 0


if __name__ == "__main__":
    raise SystemExit(_main())
