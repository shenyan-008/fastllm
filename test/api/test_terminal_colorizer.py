#!/usr/bin/env python3
import io
import sys
from pathlib import Path
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "tools" / "fastllm_pytools"))
from terminal_colorizer import (ANSI_RESET, colorize_line, process_lines, strip_ansi)


class TerminalColorizerTest(unittest.TestCase):
    def test_event_line_is_colored_without_changing_plain_text(self):
        line = "[fastllm-event] category=decode request=7 event=progress decode_tokens_s=3\n"
        colored = colorize_line(line)
        self.assertIn("\033[32m", colored)
        self.assertEqual(strip_ansi(colored), line)

    def test_unknown_line_stays_plain(self):
        line = "ordinary server message\n"
        self.assertEqual(colorize_line(line), line)

    def test_log_stream_never_receives_ansi(self):
        source = [
            "[fastllm-event] category=error request=9 event=failed\n",
            "plain\n",
        ]
        log = io.StringIO()
        terminal = io.StringIO()
        process_lines(source, log, terminal)
        self.assertNotIn("\033[", log.getvalue())
        self.assertIn("\033[31m", terminal.getvalue())
        self.assertEqual(strip_ansi(terminal.getvalue()), log.getvalue())


if __name__ == "__main__":
    unittest.main()
