"""A single, mode-gated request observation channel for the Python server."""

from __future__ import annotations

import contextvars
from dataclasses import dataclass, field
from datetime import datetime, timezone
import itertools
import logging
import os
import threading
import time
from typing import Callable, Mapping


_SEQUENCE = itertools.count(1)
_SEQUENCE_LOCK = threading.Lock()


def observability_mode(value: str | None = None) -> str:
    value = os.environ.get("FASTLLM_OBSERVABILITY_MODE", "off") if value is None else value
    value = str(value).strip().lower()
    return value if value in {"off", "user", "debug"} else "off"


def next_observation_sequence(provider: Callable[[], int] | None = None) -> int:
    if provider is not None:
        try:
            value = provider()
            if value is not None:
                return int(value)
        except (AttributeError, OSError, TypeError, ValueError):
            pass
    with _SEQUENCE_LOCK:
        return next(_SEQUENCE)


def _positive(value: object) -> float | None:
    try:
        parsed = float(value)
    except (TypeError, ValueError):
        return None
    return parsed if parsed > 0 else None


@dataclass
class RequestProgressReporter:
    """Emit one correlated lifecycle/progress stream for a request."""

    request_id: str
    emit: Callable[[str], None] | None = None
    clock: Callable[[], float] = time.monotonic
    interval_s: float = 1.0
    native_handle: int | None = None
    mode: str | None = None
    sequence_provider: Callable[[], int] | None = None
    emit_cache_events: bool = True
    _started_at: float = field(init=False)
    _last_report: float = field(init=False)
    _last_output_tokens: int = field(default=0, init=False)
    _output_tokens: int = field(default=0, init=False)
    _prefill_tokens: int = field(default=0, init=False)
    _callback_events: int = field(default=0, init=False)
    _last_callback_events: int = field(default=0, init=False)
    _output_count_known: bool = field(default=False, init=False)
    _cached_input_tokens: int = field(default=0, init=False)
    _missed_tokens: int = field(default=0, init=False)
    _effective_reused_tokens: int = field(default=0, init=False)
    _cache_segments: list[dict[str, object]] = field(default_factory=list, init=False)
    _first_token_at: float | None = field(default=None, init=False)
    _finished: bool = field(default=False, init=False)
    _cache_reported: bool = field(default=False, init=False)
    _cache_lookup_ms: float | None = field(default=None, init=False)
    _restore_elapsed_ms: float | None = field(default=None, init=False)
    _ssd_read_mib_s: float | None = field(default=None, init=False)
    _ssd_restore_tokens_s: float | None = field(default=None, init=False)
    _vision_ssd_mib_s: float | None = field(default=None, init=False)

    def __post_init__(self) -> None:
        now = self.clock()
        self._started_at = now
        self._last_report = now
        # A custom emitter is explicit and useful for contract tests. The
        # production logger path follows the documented off-by-default mode.
        if self.mode is None:
            self.mode = observability_mode()
            if self.emit is not None and "FASTLLM_OBSERVABILITY_MODE" not in os.environ:
                # Preserve the prototype's diagnostic test hook without
                # changing the production logger's documented off default.
                self.mode = "debug"
        else:
            self.mode = observability_mode(self.mode)
        if self.emit is None:
            self.emit = logging.getLogger(__name__).info

    @property
    def enabled(self) -> bool:
        return self.mode != "off"

    def _event(self, category: str, event: str, **fields: object) -> None:
        if not self.enabled:
            return
        parts = [
            "[fastllm-event]",
            f"seq={next_observation_sequence(self.sequence_provider)}",
            f"timestamp_monotonic_ns={time.monotonic_ns()}",
            f"timestamp_utc={datetime.now(timezone.utc).isoformat(timespec='milliseconds').replace('+00:00', 'Z')}",
            "source=python",
            f"category={category}",
            f"request={self.request_id}",
            f"request_id={self.request_id}",
            f"native_handle={self.native_handle if self.native_handle is not None else 'unknown'}",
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
        if self.enabled:
            self._event("cache", "cache_lookup", phase="begin")

    def vision_lookup(self) -> None:
        if self.enabled:
            self._event("vision", "vision_cache_lookup", phase="begin")

    def _emit_cache_segments(self) -> None:
        if self._cache_reported or not self._cache_segments:
            return
        if not self.emit_cache_events:
            self._cache_reported = True
            return
        for segment in self._cache_segments:
            self._event("cache", "cache_result", **segment)
        self._cache_reported = True

    def observe_cache(self, statistics: Mapping[str, object] | None) -> None:
        if not statistics:
            return
        self._cached_input_tokens = max(
            self._cached_input_tokens,
            int(statistics.get("cached_input_tokens", 0) or 0),
        )
        self._missed_tokens = max(
            self._missed_tokens,
            int(statistics.get("missed_input_tokens", 0) or 0),
        )
        raw_segments = statistics.get("cache_segments")
        if isinstance(raw_segments, (list, tuple)):
            normalized: list[dict[str, object]] = []
            for raw in raw_segments:
                if not isinstance(raw, Mapping):
                    continue
                item: dict[str, object] = {
                    "source_tier": str(raw.get("source_tier", "unknown")),
                    "promoted_to": str(raw.get("promoted_to", "NONE")),
                    "source_tokens": max(0, int(raw.get("source_tokens", 0) or 0)),
                    "effective_reused_tokens": max(
                        0, int(raw.get("effective_reused_tokens", 0) or 0)),
                }
                for key in ("lookup_ms", "restore_ms", "read_mib_s", "restore_tokens_s"):
                    value = _positive(raw.get(key))
                    if value is not None:
                        item[key] = f"{value:.3f}"
                normalized.append(item)
            if normalized:
                self._cache_segments = normalized
                self._effective_reused_tokens = min(
                    max(0, self._cached_input_tokens),
                    sum(int(item["effective_reused_tokens"]) for item in normalized),
                )
        else:
            self._effective_reused_tokens = max(
                self._effective_reused_tokens,
                int(statistics.get("effective_reused_tokens", 0) or 0),
            )
        self._emit_cache_segments()

    def callback(self, statistics: Mapping[str, object] | None = None) -> None:
        """Observe callback delivery; an empty heartbeat is not a generated token."""
        self._callback_events += 1
        now = self.clock()
        count = statistics.get("output_tokens") if statistics else None
        if isinstance(count, int) and not isinstance(count, bool) and count >= 0:
            self._output_count_known = True
            delta = count - self._output_tokens
            if delta > 0:
                self.output(delta, now=now)
                return
        self.maybe(now=now)

    def output(self, count: int = 1, *, now: float | None = None) -> None:
        """Observe an explicitly counted backend-token delta, never a text chunk."""
        if count <= 0:
            return
        self._output_count_known = True
        self._output_tokens += count
        current = self.clock() if now is None else now
        if self._first_token_at is None:
            self._first_token_at = current
            self._event(
                "output", "first_token", measurement="api_observed_native_tokens",
                ttft_ms=f"{(current - self._started_at) * 1000:.1f}",
            )
        self.maybe(now=current)

    def prefill(self, tokens: int) -> None:
        if tokens > 0:
            self._prefill_tokens += tokens

    def tool_call(self, count: int = 1) -> None:
        self._event("tool", "tool_call", count=max(1, int(count)))

    def set_cache_timings(
        self,
        *,
        lookup_ms: float | None = None,
        restore_ms: float | None = None,
        ssd_read_mib_s: float | None = None,
        ssd_restore_tokens_s: float | None = None,
        vision_ssd_mib_s: float | None = None,
    ) -> None:
        for name, value in (
            ("_cache_lookup_ms", lookup_ms),
            ("_restore_elapsed_ms", restore_ms),
            ("_ssd_read_mib_s", ssd_read_mib_s),
            ("_ssd_restore_tokens_s", ssd_restore_tokens_s),
            ("_vision_ssd_mib_s", vision_ssd_mib_s),
        ):
            parsed = _positive(value)
            if parsed is not None:
                current = getattr(self, name)
                setattr(self, name, parsed if current is None else max(current, parsed))

    def maybe(self, *, now: float | None = None, force: bool = False) -> bool:
        now = self.clock() if now is None else now
        elapsed = now - self._last_report
        if not force and elapsed < self.interval_s:
            return False
        elapsed = max(elapsed, 1e-9)
        delta_output = self._output_tokens - self._last_output_tokens
        delta_callbacks = self._callback_events - self._last_callback_events
        fields: dict[str, object] = {
            "measurement": "python_callback_interval",
            "elapsed_s": f"{elapsed:.3f}",
            "callback_events": delta_callbacks,
            "python_callback_events_s": f"{delta_callbacks / elapsed:.2f}",
            "reported_prefill_tokens": self._prefill_tokens,
            "cached_input_tokens": self._cached_input_tokens,
            "missed_input_tokens": self._missed_tokens,
            "effective_reused_tokens": self._effective_reused_tokens,
        }
        if self._output_count_known:
            fields["observed_output_tokens"] = self._output_tokens
            fields["python_callback_tokens_s"] = f"{delta_output / elapsed:.2f}"
        for key, value in (
            ("prefix_lookup_ms", self._cache_lookup_ms),
            ("prefix_restore_ms", self._restore_elapsed_ms),
            ("ssd_read_mib_s", self._ssd_read_mib_s),
            ("ssd_restore_tokens_s", self._ssd_restore_tokens_s),
            ("vision_ssd_load_mib_s", self._vision_ssd_mib_s),
        ):
            if value is not None:
                fields[key] = f"{value:.3f}"
        self._event("progress", "progress", **fields)
        self._prefill_tokens = 0
        self._last_output_tokens = self._output_tokens
        self._last_report = now
        self._last_callback_events = self._callback_events
        return True

    def finish(
        self,
        *,
        status: str = "ok",
        output_tokens: int | None = None,
    ) -> None:
        if self._finished:
            return
        if output_tokens is not None and output_tokens >= 0:
            # Native response statistics are authoritative at terminal state;
            # Python chunk iteration can coalesce or omit empty token deltas.
            self._output_tokens = int(output_tokens)
            self._output_count_known = True
        self._emit_cache_segments()
        self.maybe(force=True)
        elapsed_ms = (self.clock() - self._started_at) * 1000
        fields: dict[str, object] = {
            "status": status,
            "output_tokens": self._output_tokens,
            "cached_input_tokens": self._cached_input_tokens,
            "effective_reused_tokens": self._effective_reused_tokens,
            "missed_input_tokens": self._missed_tokens,
            "elapsed_ms": f"{elapsed_ms:.1f}",
        }
        if self._output_count_known and self._output_tokens > 0 and elapsed_ms > 0:
            fields["request_total_average_tokens_s"] = f"{self._output_tokens / (elapsed_ms / 1000):.2f}"
        self._event("output", "request_finished", **fields)
        self._finished = True


class _PreparationHeartbeatMonitor:
    """One timer for preparation work, independent of the asyncio event loop."""

    def __init__(self, *, clock=time.monotonic, start_thread=True):
        self.clock = clock
        self.start_thread = start_thread
        self.condition = threading.Condition(threading.RLock())
        self.active = {}
        self.thread = None

    def add(self, reporter):
        with self.condition:
            self.active[reporter] = self.clock() + 1.0
            if self.start_thread and self.thread is None:
                self.thread = threading.Thread(
                    target=self._run, name="fastllm-input-progress", daemon=True)
                self.thread.start()
            self.condition.notify_all()

    def remove(self, reporter):
        with self.condition:
            self.active.pop(reporter, None)
            self.condition.notify_all()

    def poll(self):
        snapshots = []
        with self.condition:
            now = self.clock()
            for reporter, due in tuple(self.active.items()):
                if now >= due:
                    self.active[reporter] = now + 1.0
                    snapshots.append((reporter, reporter._status_snapshot()))
        # An already captured event may finish writing after close(), with its
        # original identity/stage. Slow logging never owns the registry lock,
        # so it cannot prevent native handover or cancellation cleanup.
        for reporter, snapshot in snapshots:
            reporter._emit_status(snapshot)

    def _run(self):
        while True:
            with self.condition:
                if not self.active:
                    self.thread = None
                    return
                delay = min(self.active.values()) - self.clock()
                if delay > 0:
                    self.condition.wait(delay)
                    continue
            self.poll()


_PREPARATION_HEARTBEATS = _PreparationHeartbeatMonitor()
_CURRENT_PREPARATION = contextvars.ContextVar("fastllm_request_preparation", default=None)


class RequestPhaseReporter:
    """Report only explicitly entered Python stages before native handover."""

    def __init__(self, request_id, *, emit=None, mode=None,
                 sequence_provider=None, clock=time.monotonic, monitor=None):
        self.reporter = RequestProgressReporter(
            request_id, emit=emit, mode=mode, sequence_provider=sequence_provider,
            clock=clock)
        self.monitor = _PREPARATION_HEARTBEATS if monitor is None else monitor
        self.phase = "request_preparation"
        self.detail = "validating_request"
        self.phase_started = clock()
        self.active = False
        self.context_token = None

    @staticmethod
    def current():
        return _CURRENT_PREPARATION.get()

    def __enter__(self):
        self.context_token = _CURRENT_PREPARATION.set(self)
        if self.reporter.enabled:
            with self.monitor.condition:
                self.active = True
                self.phase_started = self.reporter.clock()
                snapshot = self._status_snapshot()
                self.monitor.add(self)
            self._emit_status(snapshot)
        return self

    def __exit__(self, exc_type, exc_value, traceback):
        self.close()
        if self.context_token is not None:
            _CURRENT_PREPARATION.reset(self.context_token)
            self.context_token = None

    def close(self):
        with self.monitor.condition:
            self.active = False
            self.monitor.remove(self)

    def set_phase(self, phase, detail):
        if not self.reporter.enabled:
            return
        with self.monitor.condition:
            if not self.active or (self.phase == phase and self.detail == detail):
                return
            self.phase = phase
            self.detail = detail
            self.phase_started = self.reporter.clock()
            snapshot = self._status_snapshot()
        self._emit_status(snapshot)

    def _status_snapshot(self):
        if not self.active:
            return None
        elapsed_ms = max(0.0, self.reporter.clock() - self.phase_started) * 1000
        return self.phase, self.detail, f"{elapsed_ms:.3f}"

    def _emit_status(self, snapshot):
        if snapshot is None:
            return
        phase, detail, elapsed_ms = snapshot
        # No token count or speed is inferred from preparation time. There is
        # no completed-work signal inside a blocking call; its last explicit
        # update remains phase entry, which is also the idle-clock origin.
        self.reporter._event(
            "progress", "phase_status", phase=phase, detail=detail,
            phase_elapsed_ms=elapsed_ms, idle_ms=elapsed_ms)
