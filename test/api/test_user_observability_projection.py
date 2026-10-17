#!/usr/bin/env python3
"""User is a presentation subset; the original timeline and colors survive."""
import io
import os
from pathlib import Path
import re
import subprocess
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "tools/fastllm_pytools"))
from terminal_colorizer import COLORS, CACHE_COLORS, colorize_line, process_lines, project_user_line, strip_ansi
from request_progress import RequestProgressReporter

READY = "INFO:     Uvicorn running on http://0.0.0.0:8080 (Press CTRL+C to quit)\n"


def event(category, name, fields="", source="native", request="req-7"):
    return (f"[fastllm-event] seq=1 timestamp_monotonic_ns=42 timestamp_utc=2026-10-17T00:00:00Z "
            f"source={source} category={category} request={request} native_handle=7 "
            f"event={name} {fields}\n")


def render(lines, mode, with_terminal=True):
    log, raw, tty = io.StringIO(), io.StringIO(), io.StringIO()
    process_lines(lines, log, tty if with_terminal else None, mode, raw)
    return log.getvalue(), raw.getvalue(), tty.getvalue()


class UserProjectionTest(unittest.TestCase):
    def test_loading_is_identical_in_all_modes_and_never_colored(self):
        lines = ["Namespace(model='example')\n", "[Fastllm] loading model\n",
                 "[Vision] warmup\n", "[DFlash] initializing\n", "[PrefixCache] initialize\n",
                 event("warning", "warmup"), READY]
        for mode in ("off", "user", "debug"):
            with self.subTest(mode=mode):
                self.assertEqual(render(lines, mode), ("".join(lines),) * 3)

    def test_ready_text_inside_an_event_is_not_a_ready_marker(self):
        lines = [event("warning", "loading", "message=Uvicorn running on example"),
                 "[Decode] loading-stage diagnostic\n", READY,
                 "[Decode] ready-stage diagnostic\n"]
        _, _, tty = render(lines, "user")
        self.assertEqual(tty, "".join(lines[:-1]))

    def test_complete_plain_logs_match_in_all_modes(self):
        lines = ["startup\n", READY, "[Decode] alive=1 pending=0\n",
                 event("decode", "dflash", "accepted=3 draft=8"),
                 event("cache", "cache_result", "source_tier=L1 effective_reused_tokens=128"),
                 "\033[31mERROR: backend failed\033[0m\n"]
        expected = strip_ansi("".join(lines))
        for mode in ("off", "user", "debug"):
            with self.subTest(mode=mode):
                log, raw, tty = render(lines, mode)
                self.assertEqual(log, expected)
                self.assertEqual(raw, expected)
                self.assertNotIn("\033[", log + raw)
                if mode == "off":
                    self.assertEqual(tty, expected)
                elif mode == "debug":
                    self.assertEqual(strip_ansi(tty), expected)
                else:
                    self.assertNotIn("accepted=", tty)
                    self.assertNotIn("alive=", tty)
                    self.assertIn("effective_reused_tokens=128", tty)

    def test_no_terminal_still_keeps_full_timeline(self):
        lines = [READY, event("scheduler", "state", "pending=2")]
        log, raw, tty = render(lines, "user", with_terminal=False)
        self.assertEqual(log, "".join(lines))
        self.assertEqual(raw, log)
        self.assertEqual(tty, "")

    def test_core_fields_are_original_values_and_not_summed(self):
        lines = [event("cache", "cache_result",
                       "source_tier=L1 promoted_to=NONE source_tokens=128 effective_reused_tokens=128 lookup_ms=0.123 internal_ticket=9"),
                 event("cache", "cache_result",
                       "source_tier=L2 promoted_to=L1 source_tokens=256 effective_reused_tokens=256 restore_ms=1.234")]
        for line in lines:
            projected = project_user_line(line)
            self.assertIsNotNone(projected)
            original = line.split()
            for token in projected.split():
                self.assertIn(token, original)
            self.assertNotIn("seq=", projected)
            self.assertNotIn("timestamp_", projected)
            self.assertNotIn("native_handle=", projected)
            self.assertNotIn("internal_ticket=", projected)
        self.assertNotIn("384", "".join(project_user_line(line) for line in lines))

    def test_ssd_rates_are_copied_without_rounding_or_fallbacks(self):
        line = event("cache", "cache_result",
                     "source_tier=L3 promoted_to=L1 effective_reused_tokens=3072 "
                     "lookup_ms=1.435 read_ms=20.001 restore_ms=415.423 promote_ms=2.500 "
                     "read_mib_s=375.731 restore_tokens_s=3132.587")
        projected = project_user_line(line)
        for value in ("read_mib_s=375.731", "restore_tokens_s=3132.587", "promote_ms=2.500"):
            self.assertIn(value, projected)
        missing = project_user_line(event("cache", "cache_result", "source_tier=L3"))
        self.assertNotIn("read_mib_s", missing)
        self.assertNotIn("restore_tokens_s", missing)

    def test_busy_is_preserved_and_never_replaced_by_miss(self):
        line = event("cache", "cache_candidates",
                     "l2_query_status=busy l1_resident_tokens=128 l2_host_tokens=0 "
                     "combined_local_tokens=128 duplicate_pages=1 first_gap_page=2")
        projected = project_user_line(line)
        self.assertIn("l2_query_status=busy", projected)
        self.assertNotIn("MISS", projected)
        self.assertNotIn("duplicate_pages", projected)
        self.assertNotIn("first_gap_page", projected)

    def test_prefix_and_vision_remain_separate(self):
        prefix = project_user_line(event("cache", "cache_result", "source_tier=L1 effective_reused_tokens=39936"))
        vision = project_user_line(event("vision", "vision_cache_lookup_result", "hit=0 lookup_ms=0.500"))
        self.assertIn("source_tier=L1", prefix)
        self.assertIn("category=vision", vision)
        self.assertIn("hit=0", vision)
        self.assertNotIn("source_tier", vision)
        restore = project_user_line(event("vision", "vision_cache_restore", "tier=L1(GPU/RAM) bytes=1024"))
        self.assertIn("bytes=1024", restore)
        self.assertNotIn("GPU", restore)

    def test_unverified_decode_and_callback_rates_are_not_native_speed(self):
        self.assertIsNone(project_user_line(event("progress", "progress", "decode_tokens_s=999")))
        self.assertIsNone(project_user_line(event("progress", "progress", "output_tokens_s=999", source="python")))
        line = event("output", "request_finished", "status=ok output_tokens=12 elapsed_ms=500 output_tokens_s=24", source="python")
        projected = project_user_line(line)
        self.assertIn("output_tokens=12", projected)
        self.assertIn("elapsed_ms=500", projected)
        self.assertNotIn("tokens_s", projected)
        self.assertNotIn("unknown", projected)

    def test_python_prefill_estimate_is_not_native_prefill(self):
        self.assertIsNone(project_user_line(event("prefill", "prefill", "tokens=100 elapsed_ms=1000", source="python")))
        self.assertIn("tokens=100", project_user_line(event("prefill", "prefill", "tokens=100")))

    def test_public_request_id_is_retained_without_relabeling_handle(self):
        line = event("cache", "cache_result", "public_request=req-public source_tier=L1", request="7")
        projected = project_user_line(line)
        self.assertIn("public_request=req-public", projected)
        self.assertNotIn(" request=7", projected)

    def test_tool_precedes_api_finish_without_reordering_raw(self):
        lines = [READY,
                 event("output", "request_finished", "reason=eos output_tokens=12"),
                 event("tool", "tool_call", "count=1", source="python"),
                 event("output", "request_finished", "status=ok output_tokens=12 elapsed_ms=500", source="python")]
        log, raw, tty = render(lines, "user")
        plain = strip_ansi(tty)
        self.assertEqual(log, "".join(lines))
        self.assertEqual(raw, log)
        self.assertEqual(plain.count("event=request_finished"), 1)
        self.assertLess(plain.index("event=tool_call"), plain.index("event=request_finished"))

    def test_concurrent_events_stay_in_arrival_order(self):
        lines = [event("output", "first_token", "ttft_ms=9", source="python", request="b"),
                 event("cache", "cache_result", "source_tier=L1", request="a"),
                 event("tool", "tool_call", "count=1", source="python", request="b")]
        _, _, tty = render([READY] + lines, "user")
        expected = READY + "".join(project_user_line(line) for line in lines)
        self.assertEqual(strip_ansi(tty), expected)

    def test_unknown_debug_event_stays_raw_and_is_hidden_from_user(self):
        line = event("future", "backend_detail", "payload=7")
        self.assertIsNone(project_user_line(line))
        log, raw, tty = render([READY, line], "user")
        self.assertEqual(log, READY + line)
        self.assertEqual(raw, log)
        self.assertEqual(tty, READY)

    def test_warning_error_and_multiline_traceback_survive(self):
        lines = [READY, "WARNING: request delayed\n", "Traceback (most recent call last):\n",
                 '  File "example.py", line 1, in run\n', '    raise ValueError("bad input")\n',
                 "ValueError: bad input\n", event("scheduler", "state", "pending=1")]
        _, _, tty = render(lines, "user")
        self.assertEqual(strip_ansi(tty), "".join(lines[:-1]))

    def test_existing_palette_and_colorization_are_shared(self):
        self.assertEqual(COLORS["vision"], "\033[38;5;45m")
        self.assertEqual(COLORS["decode"], "\033[32m\033[38;5;46m")
        for tier, code in {"L1": 51, "L2": 45, "L3": 39, "MISS": 33}.items():
            line = event("cache", "cache_result", f"source_tier={tier}")
            projected = project_user_line(line)
            expected = f"\033[38;5;{code}m"
            self.assertEqual(CACHE_COLORS[tier], expected)
            self.assertTrue(colorize_line(line).startswith(expected))
            self.assertTrue(colorize_line(projected).startswith(expected))

    def test_python_raw_schema_is_the_same_in_user_and_debug(self):
        streams = []
        for mode in ("user", "debug"):
            now = [0.0]
            lines = []
            reporter = RequestProgressReporter("req-raw", emit=lines.append, mode=mode, clock=lambda: now[0])
            reporter.received(path="/v1/chat/completions")
            reporter.cache_lookup()
            reporter.vision_lookup()
            reporter.set_cache_timings(lookup_ms=1.2, restore_ms=3.4, ssd_read_mib_s=12.5)
            now[0] = 1.0
            reporter.output(4)
            reporter.tool_call(1)
            reporter.finish(output_tokens=4)
            streams.append([re.sub(r"(?:seq|timestamp_monotonic_ns|timestamp_utc)=\S+", "", line) for line in lines])
        self.assertEqual(streams[0], streams[1])


class NativeRawT0Test(unittest.TestCase):
    @unittest.skipUnless(os.environ.get("FASTLLM_TEST_OBSERVATION_PROBE"), "standalone native probe not supplied")
    def test_native_raw_is_lossless_in_user_and_debug_and_off_stays_off(self):
        executable = os.environ["FASTLLM_TEST_OBSERVATION_PROBE"]
        streams = {}
        for mode in ("off", "user", "debug"):
            result = subprocess.run([executable], env={**os.environ, "FASTLLM_OBSERVABILITY_MODE": mode},
                                    text=True, capture_output=True, check=True)
            self.assertEqual(result.stderr, "")
            streams[mode] = result.stdout
        self.assertNotIn("[fastllm-event]", streams["off"])
        normalize = lambda text: re.sub(r"timestamp_(?:monotonic_ns|utc)=\S+", "", text)
        self.assertEqual(normalize(streams["user"]), normalize(streams["debug"]))
        self.assertIn("event=backend_detail", streams["user"])
        self.assertIn("event=dflash", streams["user"])
        self.assertIn("event=state", streams["user"])
        self.assertIn("public_request=req-host-7", streams["user"])
        log, raw, tty = render([READY] + streams["user"].splitlines(keepends=True), "user")
        self.assertEqual(log, raw)
        self.assertNotIn("event=backend_detail", tty)
        self.assertNotIn("event=dflash", tty)
        self.assertIn("source_tier=L1", tty)


if __name__ == "__main__":
    unittest.main()
