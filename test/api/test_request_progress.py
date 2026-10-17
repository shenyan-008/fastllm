#!/usr/bin/env python3
import sys
from pathlib import Path
import unittest
sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "tools/fastllm_pytools"))
from request_progress import RequestProgressReporter

class RequestProgressTest(unittest.TestCase):
    def reporter(self):
        self.now = [0.0]; self.events = []
        return RequestProgressReporter("req-1", emit=self.events.append, mode="debug", clock=lambda: self.now[0])

    def test_callback_rates_are_labeled_and_not_native_decode(self):
        r=self.reporter();r.received(path="/v1/chat/completions");self.now[0]=1.0
        r.callback({"output_tokens":4})
        progress=next(x for x in self.events if "event=progress" in x)
        self.assertIn("measurement=python_callback_interval",progress)
        self.assertIn("python_callback_tokens_s=4.00",progress)
        self.assertIn("python_callback_events_s=1.00",progress)
        self.assertNotIn(" decode_tokens_s=",progress)
        self.assertNotIn(" output_tokens_s=",progress)
        self.now[0]=2.0;r.finish(output_tokens=5)
        done=next(x for x in self.events if "event=request_finished" in x)
        self.assertIn("output_tokens=5",done)
        self.assertIn("request_total_average_tokens_s=2.50",done)

    def test_empty_heartbeat_cannot_create_output_or_first_token(self):
        r=self.reporter();self.now[0]=5.0;r.callback({})
        self.assertFalse(any("event=first_token" in x for x in self.events))
        self.assertEqual(r._output_tokens,0)
        self.assertNotIn("python_callback_tokens_s",self.events[-1])
        self.now[0]=6.0;r.callback({"output_tokens":3})
        first=next(x for x in self.events if "event=first_token" in x)
        self.assertIn("ttft_ms=6000.0",first)
        self.assertIn("measurement=api_observed_native_tokens",first)
        self.assertEqual(r._output_tokens,3)

    def test_coalesced_or_empty_text_uses_native_count(self):
        r=self.reporter();self.now[0]=1.0;r.callback({"output_tokens":8})
        self.now[0]=2.0;r.callback({"output_tokens":8})
        self.assertEqual(r._output_tokens,8)
        self.assertEqual(sum("event=first_token" in x for x in self.events),1)

    def test_terminal_authoritative_count_replaces_previous_observation(self):
        r=self.reporter();self.now[0]=1.0;r.output(4);self.now[0]=2.0;r.finish(output_tokens=3)
        self.assertEqual(r._output_tokens,3)
        self.assertIn("output_tokens=3",self.events[-1])

    def test_off_remains_silent(self):
        events=[];r=RequestProgressReporter("req",emit=events.append,mode="off")
        r.received(path="/");r.callback({"output_tokens":4});r.finish(output_tokens=4)
        self.assertEqual(events,[])

if __name__ == "__main__":unittest.main()
