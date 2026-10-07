#!/usr/bin/env python3
"""SSD startup rejects obsolete formats before model hashing or filesystem I/O."""
import contextlib
import io
import os
from pathlib import Path
import sys
import types
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "tools/fastllm_pytools"))
import persistent_prefix as pp
import util


def native(caps=0x1c):
    def capability():
        return caps
    def config(value):
        return 1
    return types.SimpleNamespace(
        get_persistent_prefix_cache_storage_capabilities=capability,
        set_persistent_prefix_cache_storage_config=config)


class V4OnlyStartup(unittest.TestCase):
    def setUp(self):
        self.parser = util.make_normal_parser("v4-only SSD")

    def args(self, *extra):
        return self.parser.parse_args(["unused-model", "--prefix_cache_dir", "/unused/cache", *extra])

    def test_default_requires_v4_native(self):
        self.assertEqual(self.args().prefix_cache_storage_version, 4)
        # A pre-capability runtime and a v3-only runtime cannot serve a v4 deployment.
        for library in (types.SimpleNamespace(), native(0x13)):
            with self.subTest(library=library), self.assertRaisesRegex(RuntimeError, "v4"):
                pp._negotiate_storage(self.args(), library)
        self.assertEqual(pp._negotiate_storage(self.args(), native()), (4, 0x1c))

    def test_obsolete_cli_is_rejected(self):
        for argv in (("--prefix_cache_storage_version", "3"),
                     ("--prefix_cache_file_gb", "2"),
                     ("--prefix_cache_legacy_root", "/old/v3")):
            with self.subTest(argv=argv), contextlib.redirect_stderr(io.StringIO()):
                with self.assertRaises(SystemExit):
                    self.args(*argv)

    def test_obsolete_namespace_cannot_bypass_parser(self):
        for field, value in (("prefix_cache_storage_version", 3),
                             ("prefix_cache_legacy_root", ["/old/v3"]),
                             ("prefix_cache_file_gb", 2)):
            args = self.args()
            setattr(args, field, value)
            with self.subTest(field=field), patch.object(pp, "build_identity") as hashing:
                with patch.dict(os.environ, {}, clear=True):
                    with self.assertRaisesRegex(ValueError, "v4|removed|Unclassified"):
                        pp.configure_persistent_prefix(args, True, "unused", native())
                hashing.assert_not_called()

    def test_obsolete_file_limit_env_cannot_affect_v4(self):
        with patch.dict(os.environ, {"FASTLLM_PREFIX_CACHE_FILE_BYTES": "2147483648"}, clear=True):
            with patch.object(pp, "build_identity") as hashing:
                with self.assertRaisesRegex(ValueError, "FILE_BYTES.*removed"):
                    pp.configure_persistent_prefix(self.args(), True, "unused", native())
                hashing.assert_not_called()

    def test_manifest_builder_refuses_v3_before_opening_models(self):
        with patch.object(pp, "_model_plan") as model:
            with self.assertRaisesRegex(ValueError, "v4"):
                pp.build_identity("unused", {}, "unused", storage_format=3)
            model.assert_not_called()

    def test_capacity_and_restore_defaults_preserved(self):
        args = self.args()
        self.assertEqual(args.tokens, -1)
        self.assertEqual(args.max_context_length, -1)
        self.assertEqual(pp.DEFAULT_DISK_BYTES, 256 << 30)
        self.assertEqual(args.prefix_cache_disk_gb, 256.0)
        self.assertEqual(args.prefix_cache_restore_policy, "auto")
        self.assertEqual(args.prefix_cache_checkpoint_interval, 1024)
        self.assertEqual(args.prefix_cache_checkpoint_jobs, 2)
        self.assertEqual(args.prefix_cache_host_limit_mb, 0)


if __name__ == "__main__":
    unittest.main()
