#ifndef FASTLLM_DISK_PREFIX_LEGACY_V3_READER_H
#define FASTLLM_DISK_PREFIX_LEGACY_V3_READER_H

#include <cstdint>
#include <map>
#include <memory>
#include <string>
#include <vector>

namespace fastllm {

// Read-only facade over a legacy v3 prefix-cache root.
//
// It exists so that mounting an old v3 directory for hits never reaches the
// writing DiskPrefixCache implementation: no PrivateDirectory, no FORMAT
// creation, no Recover, no ReapDeadWriters, no PutMetadata, no reservation or
// pin bookkeeping. The catalog is opened with SQLITE_OPEN_READONLY, so every
// write path fails inside SQLite itself rather than by convention.
//
// It deliberately does not scan a parent directory for candidates: the caller
// must name one exact root, taken from the user-approved legacy_roots config.
class LegacyV3Reader {
    struct Impl;
    std::unique_ptr<Impl> impl;
    explicit LegacyV3Reader(std::unique_ptr<Impl> impl);
public:
    struct Checkpoint {
        std::string key, identity, family, kind, dtype, provenance, prefix;
        int length = 0;
        uint64_t bytes = 0, createdNs = 0;
    };

    // Opens `root` read-only. `expectedFamily` is the current model's family
    // identity digest; the legacy catalog must not hold any checkpoint for a
    // different family, otherwise the mount is refused with
    // legacy_identity_mismatch. Never creates or repairs anything; a missing or
    // damaged catalog is reported as legacy_catalog_open / legacy_catalog_query
    // and must be rebuilt on an authorised copy, not in place.
    static std::unique_ptr<LegacyV3Reader> Open(const std::string &root,
                                                const std::string &expectedFamily,
                                                std::string &error);
    ~LegacyV3Reader();
    LegacyV3Reader(const LegacyV3Reader &) = delete;
    LegacyV3Reader &operator=(const LegacyV3Reader &) = delete;

    const std::string &Root() const;
    uint64_t CheckpointCount() const;
    std::vector<Checkpoint> ListCheckpoints(int maxLength,
                                            const std::string &kind = "prefix") const;
    // 读取并**逐对象重算 SHA256** 校验一个旧检查点（§12：后台按需读取并验证旧 refs）。
    // descriptor 是 catalog 中保存的 state 描述；objects 为 hash→已校验字节。
    // 全程只读：不写 catalog/pins/metadata，也不改动容器文件。
    bool ReadCheckpoint(const std::string &key, std::string &descriptor,
                        std::map<std::string, std::string> &objects, std::string &error) const;
};

} // namespace fastllm
#endif
