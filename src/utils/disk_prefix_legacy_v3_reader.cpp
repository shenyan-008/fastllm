#include "utils/disk_prefix_legacy_v3_reader.h"

#include "utils/disk_prefix_storage_config.h"

#include <sqlite3.h>

#include <filesystem>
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

} // namespace fastllm
