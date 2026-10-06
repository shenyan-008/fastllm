#include "utils/disk_prefix_legacy_v3_reader.h"

#include "utils/disk_prefix_storage_config.h"

#include "json11.hpp"
#include <openssl/evp.h>
#include <sqlite3.h>
#include <fcntl.h>
#include <unistd.h>

#include <cstdio>
#include <filesystem>
#include <map>
#include <string>
#include <vector>

namespace fastllm {
namespace {
namespace fs = std::filesystem;

struct Statement {
    sqlite3_stmt *value = nullptr;
    Statement(sqlite3 *database, const char *sql) {
        sqlite3_prepare_v2(database, sql, -1, &value, nullptr);
    }
    ~Statement() { if (value) sqlite3_finalize(value); }
    Statement(const Statement &) = delete;
    Statement &operator=(const Statement &) = delete;
    void Text(int index, const std::string &text) {
        sqlite3_bind_text(value, index, text.data(), int(text.size()), SQLITE_TRANSIENT);
    }
    void Number(int index, int64_t number) { sqlite3_bind_int64(value, index, number); }
    bool Row() { return sqlite3_step(value) == SQLITE_ROW; }
    std::string Text(int column) const {
        const auto *text = sqlite3_column_text(value, column);
        return text ? std::string(reinterpret_cast<const char *>(text),
                                  size_t(sqlite3_column_bytes(value, column))) : "";
    }
    uint64_t Number(int column) const { return uint64_t(sqlite3_column_int64(value, column)); }
};
bool IsV3Digest(const std::string &value) {
    if (value.size() != 64) return false;
    for (const char c : value) {
        if (!((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f'))) return false;
    }
    return true;
}

std::string V3Sha256Hex(const std::string &payload) {
    unsigned char raw[EVP_MAX_MD_SIZE];
    unsigned int count = 0;
    if (EVP_Digest(payload.data(), payload.size(), raw, &count, EVP_sha256(), nullptr) != 1 ||
        count != 32) {
        return std::string();
    }
    static const char digits[] = "0123456789abcdef";
    std::string text;
    for (unsigned i = 0; i < count; ++i) { text += digits[raw[i] >> 4]; text += digits[raw[i] & 15]; }
    return text;
}

// 与 v3 提交期同规则：递归收集 {sha256,bytes} 引用，并拒绝 raw tokens 落盘。
void CollectV3Refs(const json11::Json &node, std::map<std::string, uint64_t> &refs, int depth,
                   std::string &error) {
    if (depth > 64) { if (error.empty()) error = "legacy_metadata_depth"; return; }
    if (node.is_array()) {
        for (const auto &child : node.array_items()) {
            CollectV3Refs(child, refs, depth + 1, error);
            if (!error.empty()) return;
        }
        return;
    }
    if (!node.is_object()) return;
    const auto &object = node.object_items();
    if (object.count("sha256") && object.count("bytes")) {
        const std::string hash = node["sha256"].string_value();
        const double raw = node["bytes"].number_value();
        if (!IsV3Digest(hash)) { if (error.empty()) error = "legacy_invalid_digest"; return; }
        if (!(raw > 0) || raw > double(8 << 20)) {
            if (error.empty()) error = "legacy_invalid_object_size";
            return;
        }
        refs[hash] = uint64_t(raw);
        return;
    }
    for (const auto &entry : object) {
        if ((entry.first == "tokens" || entry.first == "token_ids" || entry.first == "input_ids") &&
            entry.second.is_array()) {
            if (error.empty()) error = "legacy_raw_tokens_in_commit";
            return;
        }
        CollectV3Refs(entry.second, refs, depth + 1, error);
        if (!error.empty()) return;
    }
}
} // namespace

struct LegacyV3Reader::Impl {
    std::string root, family, catalogPath;
    sqlite3 *db = nullptr;
    ~Impl() { if (db) sqlite3_close(db); }
};

LegacyV3Reader::LegacyV3Reader(std::unique_ptr<Impl> value) : impl(std::move(value)) {}
LegacyV3Reader::~LegacyV3Reader() = default;

std::unique_ptr<LegacyV3Reader> LegacyV3Reader::Open(const std::string &root,
                                                     const std::string &expectedFamily,
                                                     std::string &error) {
    if (expectedFamily.empty()) { error = "legacy_identity_required"; return nullptr; }
    // Structural validation first: FORMAT v3 packed-log-1 + catalog present.
    if (!ValidateLegacyV3Root(root, "", error)) return nullptr;
    auto impl = std::make_unique<Impl>();
    impl->root = fs::path(root).lexically_normal().string();
    impl->family = expectedFamily;
    impl->catalogPath = (fs::path(impl->root) / "catalog.sqlite3").string();
    // SQLITE_OPEN_READONLY is the real enforcement, not a convention: any write
    // attempt made through this handle fails inside SQLite. This is what keeps
    // "read-only mount" from silently becoming "Recover/PutMetadata".
    if (sqlite3_open_v2(impl->catalogPath.c_str(), &impl->db,
                        SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX, nullptr) != SQLITE_OK) {
        if (impl->db) { sqlite3_close(impl->db); impl->db = nullptr; }
        error = "legacy_catalog_open";
        return nullptr;
    }
    sqlite3_busy_timeout(impl->db, 5000);
    // Identity gate at the checkpoint level: a catalog holding checkpoints for
    // another model family must never be mounted as this model's prefix cache.
    {
        Statement query(impl->db, "SELECT COUNT(*) FROM checkpoints WHERE family<>?");
        if (query.value == nullptr) { error = "legacy_catalog_query"; return nullptr; }
        query.Text(1, expectedFamily);
        if (!query.Row()) { error = "legacy_catalog_query"; return nullptr; }
        if (query.Number(0) != 0) { error = "legacy_identity_mismatch"; return nullptr; }
    }
    return std::unique_ptr<LegacyV3Reader>(new LegacyV3Reader(std::move(impl)));
}

const std::string &LegacyV3Reader::Root() const { return impl->root; }

uint64_t LegacyV3Reader::CheckpointCount() const {
    Statement query(impl->db, "SELECT COUNT(*) FROM checkpoints");
    if (query.value == nullptr || !query.Row()) return 0;
    return query.Number(0);
}

std::vector<LegacyV3Reader::Checkpoint>
LegacyV3Reader::ListCheckpoints(int maxLength, const std::string &kind) const {
    std::vector<Checkpoint> result;
    Statement query(impl->db,
        "SELECT key,identity,family,kind,length,dtype,provenance,created,bytes,prefix "
        "FROM checkpoints WHERE kind=? AND length<=? ORDER BY length DESC,created ASC");
    if (query.value == nullptr) return result;
    query.Text(1, kind);
    query.Number(2, maxLength);
    while (query.Row()) {
        Checkpoint value;
        value.key = query.Text(0);
        value.identity = query.Text(1);
        value.family = query.Text(2);
        value.kind = query.Text(3);
        value.length = int(query.Number(4));
        value.dtype = query.Text(5);
        value.provenance = query.Text(6);
        value.createdNs = query.Number(7);
        value.bytes = query.Number(8);
        value.prefix = query.Text(9);
        result.push_back(std::move(value));
    }
    return result;
}

bool LegacyV3Reader::ReadCheckpoint(const std::string &key, std::string &descriptor,
                                    std::map<std::string, std::string> &objects,
                                    std::string &error) const {
    objects.clear();
    descriptor.clear();
    if (key.empty()) { error = "legacy_key_required"; return false; }
    // impl->root 已经是"精确 v3 根"（即 <prefix_cache_dir>/v3），容器就在它下面。
    const fs::path containers = fs::path(impl->root) / "containers";
    // v3 的 checkpoints.state 保存的是**指向 state 记录的清单**（chunks 数组），
    // state 正文本身是另一个对象：先按清单取出并校验 state 正文，再解析它。
    auto readOne = [&](const std::string &hash, uint64_t expected, std::string &out) {
        Statement query(impl->db,
                        "SELECT container,offset,payload_offset,bytes FROM objects WHERE hash=?");
        if (query.value == nullptr) { error = "legacy_catalog_query"; return false; }
        query.Text(1, hash);
        if (!query.Row()) { error = "legacy_object_missing"; return false; }
        const uint64_t containerId = query.Number(0);
        const uint64_t offset = query.Number(1);
        const uint64_t payloadOffset = query.Number(2);
        const uint64_t bytes = query.Number(3);
        if (bytes != expected) { error = "legacy_object_size"; return false; }
        char name[64];
        std::snprintf(name, sizeof(name), "container-%012llu.data", (unsigned long long)containerId);
        const int fd = open((containers / name).c_str(), O_RDONLY | O_CLOEXEC);
        if (fd < 0) { error = "legacy_container_open"; return false; }
        std::string body(size_t(bytes), '\0');
        size_t done = 0;
        bool ok = true;
        while (done < body.size()) {
            const ssize_t got = pread(fd, body.data() + done, body.size() - done,
                                      off_t(offset + payloadOffset + done));
            if (got < 0) {
                if (errno == EINTR) continue;
                ok = false;
                break;
            }
            if (got == 0) { ok = false; break; }
            done += size_t(got);
        }
        close(fd);
        if (!ok) { error = "legacy_container_short_read"; return false; }
        if (V3Sha256Hex(body) != hash) { error = "legacy_object_checksum"; return false; }
        out = std::move(body);
        return true;
    };
    auto readChunks = [&](const json11::Json &chunks, std::string &out) {
        if (!chunks.is_array() || chunks.array_items().empty()) {
            error = "legacy_state_descriptor";
            return false;
        }
        out.clear();
        for (const auto &chunk : chunks.array_items()) {
            if (!chunk.is_object()) { error = "legacy_state_descriptor"; return false; }
            const std::string hash = chunk["sha256"].string_value();
            const double raw = chunk["bytes"].number_value();
            if (!IsV3Digest(hash) || !(raw > 0) || raw > double(8 << 20)) {
                error = "legacy_state_descriptor";
                return false;
            }
            std::string body;
            if (!readOne(hash, uint64_t(raw), body)) return false;
            out += body;
        }
        return true;
    };
    std::string stateDescriptor;
    {
        Statement query(impl->db, "SELECT state FROM checkpoints WHERE family=? AND key=?");
        if (query.value == nullptr) { error = "legacy_catalog_query"; return false; }
        query.Text(1, impl->family);
        query.Text(2, key);
        if (!query.Row()) { error = "legacy_checkpoint_missing"; return false; }
        stateDescriptor = query.Text(0);
    }
    std::string parseError;
    const auto chunkList = json11::Json::parse(stateDescriptor, parseError);
    if (!parseError.empty()) { error = "legacy_state_descriptor"; return false; }
    std::string stateText;
    if (!readChunks(chunkList, stateText)) return false;
    std::string stateError;
    const auto parsed = json11::Json::parse(stateText, stateError);
    if (!stateError.empty() || !parsed.is_object()) { error = "legacy_state_json"; return false; }
    std::map<std::string, uint64_t> refs;
    CollectV3Refs(parsed, refs, 0, error);
    if (!error.empty()) return false;
    for (const auto &reference : refs) {
        std::string body;
        if (!readOne(reference.first, reference.second, body)) return false;
        objects[reference.first] = std::move(body);
    }
    descriptor = stateText;
    return true;
}

} // namespace fastllm
