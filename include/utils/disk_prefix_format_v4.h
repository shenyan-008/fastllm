#ifndef FASTLLM_DISK_PREFIX_FORMAT_V4_H
#define FASTLLM_DISK_PREFIX_FORMAT_V4_H

#include <cstddef>
#include <cstdint>
#include <string>
#include <vector>

// v4 record/container encoding (SSD_CACHE_REWRITE_PLAN.md §10.1/§10.2).
//
// This module only encodes and decodes bytes: it never opens a directory, never
// allocates from an untrusted length and never touches SQLite. Every field is
// fixed-width little-endian and every length is validated before any allocation,
// so a truncated or hostile record is rejected instead of trusted.
namespace fastllm {
namespace prefix_v4 {

// Distinct from the v3 magics ("FLKV3P01" / "FLKV3L01"): a v3 reader must not
// mistake a v4 container for its own, even beside it.
extern const char kContainerMagic[8];
extern const char kRecordMagic[8];
constexpr const char *kFormatText = "fastllm-prefix-v4 manifest-tree-1\n";

constexpr uint64_t kAlignment = 4096;
constexpr uint64_t kContainerHeaderBytes = kAlignment;
constexpr uint64_t kRecordHeaderBytes = 128;
// Initial bounds from the plan. A smaller file limit must shrink the batch
// further instead of exceeding these and fixing up afterwards.
constexpr uint64_t kMaxPackedPayloadBytes = 16ull << 20;
constexpr uint64_t kMaxObjectBytes = 8ull << 20;
constexpr uint64_t kMaxNodeBytes = 1ull << 20;
constexpr uint32_t kMaxManifestFanout = 64;
constexpr uint32_t kMaxManifestDepth = 8;

enum StorageObjectKind : uint32_t {
    kObjectData = 1,
    kObjectLayout = 2,
    kObjectKvNode = 3,
    kObjectStateNode = 4,
};

enum RecordType : uint32_t {
    kRecordObjectBatch = 1,
    kRecordManifestPrepare = 2,
    kRecordManifestCommit = 3,
    kRecordErase = 4,
    kRecordMetadata = 5,
};

// The object table alone decides an OBJECT_BATCH digest: the digest binds what
// objects should exist, their kind/length/offset and their content hashes; it
// deliberately does not re-scan every large payload.
enum CoverageMode : uint32_t {
    kCoverageObjectTableOnly = 1,
    kCoverageFullRecord = 2,
};

// No critical flag is defined yet, so every non-zero bit is unknown and rejected
// rather than ignored.
constexpr uint32_t kKnownRecordFlags = 0;

uint32_t Crc32(const void *data, size_t size);
// Domain-separated digest so a LAYOUT node hash can never be reinterpreted as a
// DATA hash or vice versa.
std::string DomainDigest(const char *domain, const void *data, size_t size);
std::string DomainDigest(const char *domain, const std::string &value);
bool IsDigest(const std::string &value);
uint64_t AlignUp(uint64_t value, std::string &error);

struct RecordHeader {
    uint32_t type = 0;
    uint32_t flags = 0;
    uint32_t headerBytes = uint32_t(kRecordHeaderBytes);
    uint32_t digestAlgo = 1;                  // 1 = SHA-256
    uint32_t coverageMode = 0;
    uint64_t payloadBytes = 0;
    uint64_t physicalBytes = 0;
    uint64_t sequence = 0;
    std::string digest;                       // 64 lowercase hex chars
};

std::vector<char> EncodeRecordHeader(const RecordHeader &header);
bool DecodeRecordHeader(const char *data, size_t size, RecordHeader &out, std::string &error);

struct ObjectEntry {
    uint32_t kind = 0;
    uint64_t bytes = 0;
    uint64_t offset = 0;   // offset inside this record's payload region
    std::string hash;
};

// Table layout: u32 count, u32 reserved, u64 payloadRegionBytes, then entries
// (u32 kind, u32 flags, u64 bytes, u64 offset, 64-byte hex hash).
std::vector<char> EncodeObjectTable(const std::vector<ObjectEntry> &entries,
                                    uint64_t payloadRegionBytes);
bool DecodeObjectTable(const char *data, size_t size, std::vector<ObjectEntry> &out,
                       uint64_t &payloadRegionBytes, std::string &error);

struct BundleRef {
    uint32_t rank = 0;
    uint32_t layoutId = 0;
    uint64_t tokenStart = 0;
    uint64_t tokenEnd = 0;   // exclusive
    uint64_t bytes = 0;
    std::string hash;
};

struct ChildRef {
    uint64_t tokenStart = 0;
    uint64_t tokenEnd = 0;   // exclusive
    uint64_t nodeBytes = 0;
    std::string hash;
};

struct ManifestNode {
    bool leaf = true;
    uint64_t tokenStart = 0;
    uint64_t tokenEnd = 0;   // exclusive
    std::vector<BundleRef> bundles;
    std::vector<ChildRef> children;
};

// Leaf layout: u8 type, u8 reserved[3], u32 count, u64 tokenStart, u64 tokenEnd,
//              then count * (u32 rank, u32 layoutId, u64 tokenStart, u64 tokenEnd,
//              u64 bytes, 64-byte hash).
// Inner layout: same prefix, then count * (u64 tokenStart, u64 tokenEnd,
//              u64 nodeBytes, 64-byte hash).
std::vector<char> EncodeManifestNode(const ManifestNode &node);
// `parentRange` (when hasRange) and `depth` are supplied by the caller walking
// the tree, so a node cannot claim a token range its parent never covered.
bool DecodeManifestNode(const char *data, size_t size, uint64_t depth,
                        bool hasParentRange, uint64_t parentStart, uint64_t parentEnd,
                        ManifestNode &out, std::string &error);

} // namespace prefix_v4
} // namespace fastllm
#endif
