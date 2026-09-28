"""Static contract checks for the Python/native persistent-cache drain bridge."""
import ast
from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[2]


def method_source(path, class_name, method_name):
    tree = ast.parse(path.read_text())
    cls = next(n for n in tree.body if isinstance(n, ast.ClassDef) and n.name == class_name)
    method = next(n for n in cls.body
                  if isinstance(n, (ast.FunctionDef, ast.AsyncFunctionDef)) and n.name == method_name)
    return ast.get_source_segment(path.read_text(), method) or ''


class DrainTests(unittest.TestCase):
    def test_model_exposes_native_drain_and_stats(self):
        source = ROOT / 'tools/fastllm_pytools/llm.py'
        wait = method_source(source, 'model', 'wait_persistent_prefix_cache')
        stats = method_source(source, 'model', 'persistent_prefix_cache_statistics')
        self.assertIn('wait_persistent_prefix_cache', wait)
        self.assertIn('ctypes.c_bool', wait)
        self.assertIn('get_persistent_prefix_cache_statistics', stats)
        self.assertIn('json.loads', stats)

    def test_server_shutdown_calls_drain(self):
        source = (ROOT / 'tools/fastllm_pytools/server.py').read_text()
        method = method_source(ROOT / 'tools/fastllm_pytools/server.py',
                              'FastLLMUvicornServer', 'shutdown')
        self.assertIn('wait_persistent_prefix_cache', method)
        self.assertIn('30.0', method)
        self.assertIn('SSD prefix cache drain timed out', source)


if __name__ == '__main__':
    unittest.main()
