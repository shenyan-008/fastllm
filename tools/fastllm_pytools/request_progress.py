"""Request-local lifecycle and one-second progress reporting."""

from __future__ import annotations

from dataclasses import dataclass, field
import logging
import time
from typing import Callable, Mapping


@dataclass
class RequestProgressReporter:
    """Emit correlated lifecycle and rate lines without touching model state."""

    request_id: str
    emit: Callable[[str], None] | None = None
    clock: Callable[[], float] = time.monotonic
    interval_s: float = 1.0
    _started_at: float = field(init=False)
    _last_report: float = field(init=False)
    _last_output_tokens: int = field(default=0, init=False)
    _output_tokens: int = field(default=0, init=False)
    _prefill_tokens: int = field(default=0, init=False)
    _cached_tokens: int = field(default=0, init=False)
    _missed_tokens: int = field(default=0, init=False)
    _first_token_at: float | None = field(default=None, init=False)
    _finished: bool = field(default=False, init=False)
    _cache_elapsed_ms: float = field(default=0.0, init=False)
    _restore_elapsed_ms: float = field(default=0.0, init=False)
    _ssd_read_mib_s: float = field(default=0.0, init=False)
    _ssd_restore_tokens_s: float = field(default=0.0, init=False)
    _vision_ssd_mib_s: float = field(default=0.0, init=False)

    def __post_init__(self) -> None:
        now = self.clock()
        self._started_at = now
        self._last_report = now
        if self.emit is None:
            self.emit = logging.getLogger(__name__).info

    def _event(self, category: str, event: str, **fields: object) -> None:
        parts = [
            "[fastllm-event]",
            f"category={category}",
            f"request={self.request_id}",
            f"event={event}",
        ]
        parts.extend(f"{key}={value}" for key, value in fields.items())
        assert self.emit is not None
        self.emit(" ".join(parts))

    def received(self, *, path: str) -> None:
        self._event("startup", "request_received", path=path)

    def tool_parser_selected(self, parser_name: str) -> None:
        self._event("tool", "tool_parser_selected", parser=parser_name)

    def cache_lookup(self) -> None:
        self._event("cache", "prefix_cache_lookup", phase="begin")

    def vision_lookup(self) -> None:
        self._event("vision", "vision_cache_lookup", phase="begin")

    def observe_cache(self, statistics: Mapping[str, object] | None) -> None:
        if not statistics:
            return
        self._cached_tokens = max(
            self._cached_tokens,
            int(statistics.get("cached_input_tokens", 0) or 0),
        )
        self._missed_tokens = max(
            self._missed_tokens,
            int(statistics.get("missed_input_tokens", 0) or 0),
        )

    def output(self, count: int = 1, *, now: float | None = None) -> None:
        if count <= 0:
            return
        self._output_tokens += count
        if self._first_token_at is None:
            self._first_token_at = self.clock() if now is None else now
            self._event(
                "output",
                "first_token",
                ttft_ms=f"{(self._first_token_at - self._started_at) * 1000:.1f}",
            )
        self.maybe(now=now)

    def prefill(self, tokens: int) -> None:
        if tokens > 0:
            self._prefill_tokens += tokens

    def tool_call(self, count: int = 1) -> None:
        self._event("tool", "tool_call", count=max(1, int(count)))

    def set_cache_timings(
        self,
        *,
        lookup_ms: float = 0.0,
        restore_ms: float = 0.0,
        ssd_read_mib_s: float = 0.0,
        ssd_restore_tokens_s: float = 0.0,
        vision_ssd_mib_s: float = 0.0,
    ) -> None:
        self._cache_elapsed_ms = max(self._cache_elapsed_ms, lookup_ms)
        self._restore_elapsed_ms = max(self._restore_elapsed_ms, restore_ms)
        self._ssd_read_mib_s = max(self._ssd_read_mib_s, ssd_read_mib_s)
        self._ssd_restore_tokens_s = max(
            self._ssd_restore_tokens_s, ssd_restore_tokens_s)
        self._vision_ssd_mib_s = max(self._vision_ssd_mib_s, vision_ssd_mib_s)

    def maybe(self, *, now: float | None = None, force: bool = False) -> bool:
        now = self.clock() if now is None else now
        elapsed = now - self._last_report
        if not force and elapsed < self.interval_s:
            return False
        elapsed = max(elapsed, 1e-9)
        delta_output = self._output_tokens - self._last_output_tokens
        self._event(
            "progress",
            "progress",
            elapsed_s=f"{elapsed:.3f}",
            prefill_tokens_s=f"{self._prefill_tokens / elapsed:.2f}",
            decode_tokens_s=f"{delta_output / elapsed:.2f}",
            l1_reused_tokens=self._cached_tokens,
            l2_reused_tokens=0,
            l3_reused_tokens=0,
            prefix_lookup_ms=f"{self._cache_elapsed_ms:.1f}",
            prefix_restore_ms=f"{self._restore_elapsed_ms:.1f}",
            ssd_read_mib_s=f"{self._ssd_read_mib_s:.2f}",
            ssd_restore_tokens_s=f"{self._ssd_restore_tokens_s:.2f}",
            vision_ssd_load_mib_s=f"{self._vision_ssd_mib_s:.2f}",
        )
        self._prefill_tokens = 0
        self._last_output_tokens = self._output_tokens
        self._last_report = now
        return True

    def finish(self, *, status: str = "ok") -> None:
        if self._finished:
            return
        self.maybe(force=True)
        self._event(
            "output",
            "request_finished",
            status=status,
            output_tokens=self._output_tokens,
            cached_input_tokens=self._cached_tokens,
            missed_input_tokens=self._missed_tokens,
            elapsed_ms=f"{(self.clock() - self._started_at) * 1000:.1f}",
        )
        self._finished = True
