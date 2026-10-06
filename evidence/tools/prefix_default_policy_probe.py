#!/usr/bin/env python3
"""T0: exercise the actual startup exporter without model files or CUDA."""
import importlib.util
import os
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

repo = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location('persistent_prefix',repo/'tools/fastllm_pytools/persistent_prefix.py')
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)
args = SimpleNamespace(prefix_cache_dir=str(repo/'build-rewrite/unused-policy-probe'),path='unused-model')
with patch.object(m,'_negotiate_storage',return_value=(4,[],31)), \
     patch.object(m,'_execution_record',return_value={}), \
     patch.object(m,'build_identity',return_value={}), \
     patch.object(m,'identity_keys',return_value={'identity':'a'*64,'family_identity':'b'*64}), \
     patch.object(m,'_native_manifest_function',return_value=lambda value: True), \
     patch.object(m,'_storage_config_function',return_value=lambda value: True):
    for environment, option, expected in [({},None,'never'),({'FASTLLM_PREFIX_CACHE_RESTORE_POLICY':'auto'},None,'auto'),({},'always','always')]:
        with patch.dict(os.environ,environment,clear=True):
            args.prefix_cache_restore_policy = option
            exported = m.configure_persistent_prefix(args,True,'unused-library')
            actual = exported['FASTLLM_PREFIX_CACHE_RESTORE_POLICY']
            assert actual == expected,(actual,expected)
            assert os.environ['FASTLLM_PREFIX_CACHE_RESTORE_POLICY'] == expected
            print('T0 startup policy:',expected,'PASS')
