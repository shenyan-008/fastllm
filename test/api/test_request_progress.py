#!/usr/bin/env python3
import sys
from pathlib import Path
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "tools" / "fastllm_pytools"))
from request_progress import RequestProgressReporter


class RequestProgressTest(unittest.TestCase):
    def test_mock_clock_emits_one_second_rates_and_finish(self):
        now = [0.0]
        events = []
        reporter = RequestProgressReporter(
            "req-1", emit=events.append, clock=lambda: now[0], interval_s=1.0)
        reporter.received(path="/v1/chat/completions")
        self.assertIn("source=python", events[0])
        reporter.prefill(100)
        now[0] = 1.0
        reporter.output(4)
        self.assertTrue(any("event=progress" in line for line in events))
        progress = next(line for line in events if "event=progress" in line)
        self.assertIn("request=req-1", progress)
        self.assertIn("prefill_tokens_s=100.00", progress)
        self.assertIn("decode_tokens_s=4.00", progress)
        reporter.finish()
        self.assertTrue(any("event=request_finished" in line for line in events))


if __name__ == "__main__":
    unittest.main()
