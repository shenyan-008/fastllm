import os
import runpy
import sys
from pathlib import Path
base = Path(__file__).resolve().parent
sys.path.insert(0, str(base / 'deps/triton32'))
os.environ.setdefault('TRITON_CACHE_DIR', str(base / 'triton32-compiler-cache'))
runpy.run_path(str(base.parents[1] / 'tools/fastllm_triton_server.py'), run_name='__main__')
