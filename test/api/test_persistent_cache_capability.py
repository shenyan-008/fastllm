#!/usr/bin/env python3
"""CPU tests for the Python side of the v3/v4 storage negotiation contract.

Covers SSD_CACHE_REWRITE_PLAN.md §13.1 items 3-4 and the identity rule of
§10.1.1: the legacy single-value ABI still means "v3", a v4 request against an
old or incapable library fails closed instead of silently degrading to v3, and
the storage format never enters the model math identity.

Runs standalone (no pytest needed):
    python3 test/api/test_persistent_cache_capability.py
"""
import ctypes
import copy
import os
from pathlib import Path
import sys
import types
from unittest.mock import patch

REPO = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(REPO / "tools" / "fastllm_pytools"))

import persistent_prefix as pp  # noqa: E402
import util  # noqa: E402; parser is dependency-free, no model/CUDA import

FAILURES = []


def check(condition, label):
    if condition:
        print("PASS %s" % label)
    else:
        print("FAIL %s" % label)
        FAILURES.append(label)


def expect_error(label, action, fragment):
    try:
        action()
    except RuntimeError as error:
        check(fragment in str(error), "%s -> %s" % (label, error))
        return
    except ValueError as error:
        check(fragment in str(error), "%s -> %s" % (label, error))
        return
    check(False, "%s (no error raised)" % label)


# --- fake native libraries -------------------------------------------------
# A plain function accepts attribute assignment, so these stand in for the
# ctypes function objects persistent_prefix configures.
def _version_v3():
    return 3


def _caps_v3_only():
    return pp.STORAGE_CAP_READ_V3 | pp.STORAGE_CAP_WRITE_V3 | pp.STORAGE_CAP_CONFIG


def _caps_all():
    return (_CAPS_V3_ONLY_VALUE | pp.STORAGE_CAP_READ_V4 | pp.STORAGE_CAP_WRITE_V4)


def _config_ok(text):
    # Mirrors ctypes c_char_p: a str argument must be rejected here too, or the
    # real service fails with ctypes.ArgumentError at startup.
    if not isinstance(text, bytes):
        raise TypeError("expected bytes, got %s" % type(text).__name__)
    _LAST_CONFIG.append(text)
    return 1


def _config_reject(text):
    _LAST_CONFIG.append(text)
    return 0


_CAPS_V3_ONLY_VALUE = pp.STORAGE_CAP_READ_V3 | pp.STORAGE_CAP_WRITE_V3 | pp.STORAGE_CAP_CONFIG
_LAST_CONFIG = []


def _function(function, argtypes, restype):
    function.argtypes = argtypes
    function.restype = restype
    return function


def old_native():
    """Pre-negotiation library: only the legacy single-value version ABI."""
    library = types.SimpleNamespace()
    library.get_persistent_prefix_cache_version = _function(_version_v3, [], ctypes.c_int)
    library.set_persistent_prefix_manifest = _function(lambda text: 1, [ctypes.c_char_p], ctypes.c_int)
    return library


def new_native(capabilities):
    library = types.SimpleNamespace()
    library.get_persistent_prefix_cache_version = _function(_version_v3, [], ctypes.c_int)
    library.set_persistent_prefix_manifest = _function(lambda text: 1, [ctypes.c_char_p], ctypes.c_int)
    library.get_persistent_prefix_cache_storage_capabilities = _function(
        capabilities, [], ctypes.c_uint32)
    library.set_persistent_prefix_cache_storage_config = _function(
        _config_ok, [ctypes.c_char_p], ctypes.c_int)
    library.get_persistent_prefix_cache_storage_config_error = _function(
        lambda: b"", [], ctypes.c_char_p)
    return library


def args(storage_version=None, legacy_roots=None):
    return types.SimpleNamespace(prefix_cache_storage_version=storage_version,
                                 prefix_cache_legacy_root=legacy_roots)


def negotiation_rules():
    old = old_native()
    # New Python + old native + single-root v3: allowed, falls back to the old
    # single-value ABI.
    version, roots, caps = pp._negotiate_storage(args(), old)
    check(version == 3 and roots == [] and caps == 0, "old native accepts single-root v3 fallback")
    # New Python + old native + v4: must fail closed, never downgrade silently.
    expect_error("old native refuses v4",
                 lambda: pp._negotiate_storage(args(pp.STORAGE_FORMAT_V4), old),
                 "does not support the v4 prefix-cache writer")
    # New Python + old native + legacy roots: must fail closed.
    expect_error("old native refuses legacy roots",
                 lambda: pp._negotiate_storage(args(3, ["/srv/old/v3"]), old),
                 "prefix_cache_legacy_root")

    incapable = new_native(_caps_v3_only)
    # New native that does not implement the v4 writer must refuse a v4 request
    # even though it understands the capability protocol.
    expect_error("capable-but-v3 library refuses v4",
                 lambda: pp._negotiate_storage(args(pp.STORAGE_FORMAT_V4), incapable),
                 "does not support the v4 prefix-cache writer")
    # v3 with legacy roots is a valid request for a capable library.
    version, roots, caps = pp._negotiate_storage(args(3, ["/srv/old/v3"]), incapable)
    check(version == 3 and roots == ["/srv/old/v3"] and caps == _CAPS_V3_ONLY_VALUE,
          "capable library accepts v3 with legacy roots")

    capable = new_native(_caps_all)
    version, roots, caps = pp._negotiate_storage(args(pp.STORAGE_FORMAT_V4, ["/srv/old/v3"]), capable)
    check(version == 4 and roots == ["/srv/old/v3"], "capable library accepts v4")


def request_validation():
    expect_error("rejects unknown storage version",
                 lambda: pp._requested_storage(args(5)), "must be 3 or 4")
    expect_error("rejects duplicate legacy roots",
                 lambda: pp._requested_storage(args(4, ["/srv/a", "/srv/a/"])),
                 "must not repeat")
    version, roots = pp._requested_storage(args(4, ["/srv/a/"]))
    check(version == 4 and roots == ["/srv/a"], "normalises a legacy root")


def identity_is_storage_free():
    base = {
        "target": {"math_version": "qwen35-target-v1"},
        "state_abi": {"version": 4, "target": "ordinary_kv+linear_state+speculative"},
        "encoding": {"kv_dtype": "fp8_e4m3"},
        "target_identity": "a" * 64,
        "encoder_identity": "b" * 64,
        "draft_identity": "none",
    }
    v3 = dict(base)
    v4 = dict(base)
    v4 = dict(v4, encoding={"kv_dtype": "fp8_e4m3"})
    v4["storage_format_version"] = 4
    v4["storage_manifest_schema_version"] = 2
    check(pp.identity_keys(v3) == pp.identity_keys(v4),
          "storage format does not enter identity_keys")


def constants_separated():
    check(pp.FORMAT_VERSION == pp.STORAGE_FORMAT_V3 == 3, "FORMAT_VERSION still means v3")
    check(pp.STORAGE_FORMAT_V4 == 4, "STORAGE_FORMAT_V4 is a separate constant")
    check(pp.STORAGE_MANIFEST_SCHEMA_V4 == 2, "v4 manifest schema is its own axis")
    check(pp.STATE_ABI["version"] == 4, "state ABI stays 4 across a storage upgrade")
    # The new CLI fields must be registered in the closed execution schema, or
    # the service refuses to start.
    for name in ("prefix_cache_storage_version", "prefix_cache_legacy_root"):
        entry = pp.EXECUTION_FIELDS.get(name)
        check(entry is not None and entry["scope"] == "runtime-only" and entry["category"] is None,
              "%s classified runtime-only/None" % name)


def storage_config_subgroup():
    # §13.1 item 2: the two fields are recorded under a storage-config subgroup
    # inside the execution record, and are absent from the flat option list.
    record = {"prefix_cache_storage_version": 4, "prefix_cache_legacy_root": ["/srv/old/v3"],
              "kv_cache_dtype": "fp8_e4m3"}
    pp._group_storage_config(record)
    subgroup = record.get("storage_config")
    check(subgroup == {"prefix_cache_storage_version": 4,
                       "prefix_cache_legacy_root": ["/srv/old/v3"]},
          "storage-config subgroup holds both fields")
    check("prefix_cache_storage_version" not in record and "prefix_cache_legacy_root" not in record,
          "storage fields removed from the flat execution options")
    check(record.get("kv_cache_dtype") == "fp8_e4m3", "unrelated execution fields untouched")
    # Regression: the grouped record is re-classified inside build_identity, so
    # the subgroup key itself must be a registered execution field. Missing it
    # made the service fail at startup with "Unclassified ... storage_config".
    try:
        pp._classified(record, "execution")
    except ValueError as error:
        check(False, "grouped execution record is re-classifiable (%s)" % error)
    else:
        check(True, "grouped execution record is re-classifiable")


def unified_startup_arguments():
    # Exercise the real shared parser, including argument groups and defaults.
    # Hand-written Namespaces and a mocked _execution_record missed this exact
    # integration failure after the official and SSD histories were merged.
    parser = util.make_normal_parser("SSD unified startup contract")
    parsed = parser.parse_args(["unused-model", "--prefix_cache_dir", "/unused/cache",
                                "--prefix_cache_storage_version", "4"])
    check(set(vars(parsed)) <= pp.EXECUTION_FIELDS.keys(),
          "all real parser fields are explicitly classified")
    try:
        record = pp._execution_record(parsed)
        pp._classified(record, "execution")
    except ValueError as error:
        check(False, "unified parser reaches SSD startup (%s)" % error)
        return
    check(record.get("kvmem") is None and record.get("mtp_min_p") is None,
          "disabled defaults accepted without changing target state")
    check(record.get("moe_cache_half_life") == 128. and
          record.get("moe_cache_max_replacements") == 96,
          "expert cache defaults retained for diagnostics")
    check("api_key" not in record, "startup record excludes API credentials")
    # Keep the closed schema: never replace the missing fields with an unknown
    # argument catch-all, which would hide future mathematical incompatibility.
    unknown = copy.deepcopy(parsed)
    unknown.future_target_math = 1
    expect_error("unknown future option still rejected",
                 lambda: pp._execution_record(unknown), "future_target_math")
    for value in ("{}", '{"retrieval_tokens":128}', '{"enabled":true}'):
        enabled = copy.deepcopy(parsed)
        enabled.kvmem = value
        expect_error("sparse attention cannot reuse ordinary SSD state " + value,
                     lambda: pp._execution_record(enabled), "enabled --kvmem")
    disabled = copy.deepcopy(parsed)
    disabled.kvmem = '{"enabled":false}'
    check(pp._execution_record(disabled)["kvmem"] == disabled.kvmem,
          "explicitly disabled KVMem remains accepted and recorded")

    # The actual configure/export path must consume the real parser record.
    # Only model contents/native construction are replaced; no GPU or model
    # files are touched, and the original identity function is used.
    manifest = {"target":{"math_version":"qwen35-target-v1"},
                "state_abi":copy.deepcopy(pp.STATE_ABI),
                "encoding":{"kv_dtype":"fp8_e4m3"},
                "target_identity":"a"*64,"encoder_identity":"b"*64,"draft_identity":"none"}
    seen = []
    def contents(path, execution, library, draft_path, **kwargs):
        seen.append(execution)
        pp._classified(execution, "execution")
        check("moe_cache_rank_by_bytes" in execution and "kvmem" in execution,
              "real exporter forwards classified merged defaults")
        return dict(manifest, execution={"options":execution})
    variant = parser.parse_args(["unused-model", "--prefix_cache_dir", "/unused/cache",
        "--prefix_cache_storage_version", "4", "--moe-cache-half-life", "0",
        "--moe-cache-max-bytes", "32m", "--moe-cache-rank-by-bytes", "--mtp-min-p", "0",
        "--kvmem", '{"enabled":false}'])
    exported = []
    with patch.object(pp,"build_identity",side_effect=contents), \
         patch.object(pp,"_native_manifest_function",return_value=lambda value: True):
        for candidate in (parsed, variant):
            with patch.dict(os.environ,{},clear=True):
                exported.append(pp.configure_persistent_prefix(candidate,True,"unused-library",
                                                                new_native(_caps_all)))
    check(len(seen) == 2 and seen[1]["moe_cache_max_bytes"] == 32 << 20,
          "non-default runtime options retained through actual startup")
    check(exported[0]["FASTLLM_PREFIX_CACHE_IDENTITY"] ==
          exported[1]["FASTLLM_PREFIX_CACHE_IDENTITY"],
          "runtime-only merged options do not split the semantic identity")
    check(all(row["FASTLLM_PREFIX_CACHE_RESTORE_POLICY"] == "never" for row in exported),
          "unified real startup preserves default background restore policy")


def main():
    constants_separated()
    storage_config_subgroup()
    request_validation()
    negotiation_rules()
    identity_is_storage_free()
    unified_startup_arguments()
    if FAILURES:
        print("FAILED: %d check(s)" % len(FAILURES))
        return 1
    print("PASS test_persistent_cache_capability")
    return 0


if __name__ == "__main__":
    sys.exit(main())
