#ifndef FASTLLM_DISK_PREFIX_STORAGE_CONFIG_H
#define FASTLLM_DISK_PREFIX_STORAGE_CONFIG_H

#include <cstdint>
#include <string>
#include <vector>

namespace fastllm {

// Storage capability bitmask reported to Python by
// get_persistent_prefix_cache_storage_capabilities().
//
// Contract (SSD_CACHE_REWRITE_PLAN.md §13.1): the legacy single-value
// get_persistent_prefix_cache_version() ABI keeps meaning "legacy v3
// persistent-cache ABI" and is NOT replaced by this bitmask. New Python asks
// for the bitmask; old Python keeps asking for the single value.
enum PersistentPrefixStorageCapability : uint32_t {
    STORAGE_READ_V3  = 1u << 0,
    STORAGE_WRITE_V3 = 1u << 1,
    STORAGE_READ_V4  = 1u << 2,
    STORAGE_WRITE_V4 = 1u << 3,
    STORAGE_CONFIG   = 1u << 4,
};

// v3 is the legacy on-disk container format (FLKV3P01 / FLKV3L01).
// v4 is the new manifest-tree format written under <prefix_cache_dir>/v4.
constexpr int kStorageFormatV3 = 3;
constexpr int kStorageFormatV4 = 4;
// v4 manifest schema version. This is a third, independent version axis:
// storage format != manifest schema != model state ABI.
constexpr int kStorageManifestSchemaV4 = 2;
// Model state semantics. Must not change merely because the storage format
// changed; a storage upgrade does not change the model's math identity.
constexpr int kStateAbiVersion = 4;

struct PersistentPrefixStorageConfig {
    int writerFormat = kStorageFormatV3;
    // Exact v3 root directories explicitly allowed for read-only mounting.
    // Never a parent directory that would have to be scanned.
    std::vector<std::string> legacyRoots;
};

// Strict JSON parse of {"writer_format":4,"legacy_roots":["/exact/v3/root"]}.
// Rejects unknown fields, wrong field types, duplicate roots and any
// writer_format other than 3 or 4. Never touches the filesystem.
bool ParsePersistentPrefixStorageConfig(const std::string &text,
                                        PersistentPrefixStorageConfig &out,
                                        std::string &error);

// Process-wide storage configuration, set once by Python before the model
// opens the cache. Storage config is runtime-only: it must never enter
// identity_keys(), family_identity or the model math hash.
// Fails closed (returns false) for writer_format values this build cannot
// actually write, and for legacy roots that fail structural validation.
bool SetPersistentPrefixStorageConfig(const PersistentPrefixStorageConfig &config,
                                      std::string &error);
bool PersistentPrefixStorageConfigSet();
PersistentPrefixStorageConfig GetPersistentPrefixStorageConfig();

// Capability bits actually implemented by this build. This must report the
// truth: advertising WRITE_V4 while no v4 writer exists would make Python
// silently believe a v4 request succeeded.
uint32_t PersistentPrefixStorageCapabilities();

// Format of the manifest a request asked for, including the v3 fallback path.
struct PersistentPrefixStoragePlan {
    int writerFormat = kStorageFormatV3;
    bool v4Writer = false;
    std::vector<std::string> legacyRoots;
    std::string writerRoot;   // <prefix_cache_dir>/v4 when v4Writer
};
bool PlanPersistentPrefixStorage(const std::string &prefixCacheDir,
                                 PersistentPrefixStoragePlan &out,
                                 std::string &error);

// Structural, read-only validation of one legacy v3 root. Requires an existing
// real (non-symlink) directory holding a v3 FORMAT file and a catalog. Refuses
// the v4 writer root and any overlap with it. Never creates, recovers or
// rewrites anything, and never scans a parent directory for candidates.
bool ValidateLegacyV3Root(const std::string &root, const std::string &writerRoot,
                          std::string &error);

} // namespace fastllm
#endif
