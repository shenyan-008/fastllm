#ifndef FASTLLM_DISK_PREFIX_CACHE_H
#define FASTLLM_DISK_PREFIX_CACHE_H

#ifdef FASTLLM_DISK_PREFIX_CACHE
#include "json11.hpp"
#include <climits>
#include <cstddef>
#include <cstdint>
#include <filesystem>
#include <functional>
#include <memory>
#include <string>
#include <vector>

namespace fastllm {
// Immutable checksummed prefix records and complete atomic checkpoints. v3 keeps
// payloads in append-only, offset-addressed container files; SQLite is only the
// compact catalog and can be rebuilt/removed without creating one inode per
// tensor.
class DiskPrefixCache {
    struct Impl;
public:
    using Json = json11::Json;
    static constexpr int Version = 3;
    static constexpr size_t ChunkBytes = 8 << 20;
    static constexpr size_t DefaultContainerBytes = size_t(2) << 30;
    static constexpr size_t MaxMetadataBytes = 64 << 20;
    // Independent of FILE_BYTES and checkpoint size. All packing/read workers
    // share this bound rather than allocating a whole container.
    static constexpr size_t BatchBytes = 32 << 20;
    struct Checkpoint {
        std::string key, identity, familyIdentity, kind, kvDtype, provenance;
        int length = 0;
        uint64_t createdNs = 0;
        Json metadata;
    };
    class WriteSession {
        struct State;
        std::unique_ptr<State> state;
        explicit WriteSession(std::unique_ptr<State> state);
        friend class DiskPrefixCache;
    public:
        WriteSession(WriteSession &&) noexcept;
        WriteSession &operator=(WriteSession &&) noexcept;
        ~WriteSession();
        WriteSession(const WriteSession &) = delete;
        WriteSession &operator=(const WriteSession &) = delete;
        // At most ChunkBytes per callback. A previous descriptor is only a
        // hint: its position never proves unchanged contents.
        Json::array StoreBytes(size_t bytes,
            const std::function<void(size_t, char *, size_t)> &read,
            const Json &previous = Json());
        // Stores one already hashed chunk. The caller owns the hash computation;
        // this is used by the model-side bounded hash pipeline and keeps the
        // on-disk object and record semantics identical to StoreBytes().
        Json::object StoreBytesHashed(std::vector<char> payload, const std::string &hash);
        // Hashes up to four independent chunks concurrently, then consumes
        // them in order through the same writer state as StoreBytes().
        Json::array StoreBytesHashedBatch(size_t bytes,
            const std::function<void(size_t, char *, size_t)> &read);
        // State supplies kind, length, family_identity, kv_dtype, provenance.
        // All nested {sha256,bytes} references join the complete commit,
        // including shared KV objects stored by earlier sessions.
        // keepEquivalent retains an existing encoding of the same fully
        // classified target-prefix semantics; arbitrary conflicts still fail.
        bool Commit(const std::string &key, const Json &state, bool keepEquivalent = false);
        uint64_t WrittenBytes() const;
    };
    class ReadSession {
        struct State;
        std::unique_ptr<State> state;
        explicit ReadSession(std::unique_ptr<State> state);
        friend class DiskPrefixCache;
    public:
        struct Request {
            Json chunks;
            size_t expected = 0;
            std::function<void(size_t, const char *, size_t)> write;
        };
        ReadSession(ReadSession &&) noexcept;
        ReadSession &operator=(ReadSession &&) noexcept;
        ~ReadSession();
        ReadSession(const ReadSession &) = delete;
        ReadSession &operator=(const ReadSession &) = delete;
        Json Load(const std::string &key, const std::string &sourceIdentity = "");
        // Each chunk is verified before callback. The caller imports into
        // unpublished state and rolls back if a subsequent chunk fails.
        void ReadBytes(const Json &chunks, size_t expected,
            const std::function<void(size_t, const char *, size_t)> &write);
        // Sorts all extents by container/offset, coalesces bounded ranges, and
        // verifies on bounded I/O workers. Callbacks run on the calling thread.
        void ReadMany(const std::vector<Request> &requests);
        uint64_t ReadBytesCount() const;
    };
    DiskPrefixCache(const std::string &directory, const std::string &identity,
                    uint64_t limitBytes = uint64_t(256) << 30,
                    const std::string &familyIdentity = "",
                    uint64_t containerBytes = DefaultContainerBytes,
                    int ioThreads = 4);
    ~DiskPrefixCache();
    DiskPrefixCache(const DiskPrefixCache &) = delete;
    DiskPrefixCache &operator=(const DiskPrefixCache &) = delete;
    WriteSession BeginWrite(uint64_t reservationBytes = 0);
    ReadSession BeginRead() const;
    // Exact lookup: exactIdentity. Family lookup: empty exactIdentity + family.
    std::vector<Checkpoint> ListCheckpoints(const std::string &exactIdentity = "",
        const std::string &familyIdentity = "", int maxLength = INT_MAX,
        const std::string &kind = "prefix", const std::string &prefix = "") const;
    std::vector<int> CheckpointLengths(const std::string &familyIdentity, int maxLength,
        const std::string &kind = "prefix") const;
    // Calling thread must not hold sessions. Reconstructs references from
    // commits and reclaims interrupted writes and unreachable objects.
    void RebuildIndex();
    std::filesystem::path Directory() const;
    uint64_t ContainerLimitBytes() const;
    uint64_t ContainerCount() const;
    void PutMetadata(const std::string &key, const Json &value);
    Json GetMetadata(const std::string &key) const;
    Json CapacityStatus() const;
    // The Python/C API passes the startup identity through thread-local memory,
    // not environment variables (large manifests would exceed execve limits).
    static void SetStartupManifest(const std::string &manifest);
    static std::string StartupManifest();
    static void Require(bool condition, const char *message);
    static std::string Digest(const void *data, size_t size);
    static std::string Digest(const std::string &value);
    static bool IsDigest(const std::string &value);
    // [store-profile] 写盘路径诊断：返回自上次 reset 以来的哈希/DB 调用次数、
    // 累计字节数与分段耗时。仅用于诊断，不改变任何写入字节。
    static Json StoreProfile(bool reset);
    static std::string PrefixKey(const std::vector<int> &tokens, int length,
                                 const std::string &media = "");
private:
    std::shared_ptr<Impl> impl;
};
} // namespace fastllm
#endif
#endif
