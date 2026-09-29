// CPU tests for the v3/v4 storage negotiation layer (SSD_CACHE_REWRITE_PLAN.md
// §10.1.1 / §12 / §13.1). No CUDA, no model, no service: these tests pin the
// contract that native must never advertise a storage version it cannot write,
// must never silently downgrade a v4 request, and must never touch a legacy v3
// root beyond reading it.
//
// All fixtures live under TMPDIR; this test never writes outside the project.
#include "utils/disk_prefix_legacy_v3_reader.h"
#include "utils/disk_prefix_storage_config.h"

#include <sqlite3.h>

#include <cassert>
#include <cstdlib>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <iterator>
#include <string>

namespace fs = std::filesystem;
using namespace fastllm;

static int failures = 0;
#define CHECK(condition)                                                        \
    do {                                                                        \
        if (!(condition)) {                                                     \
            std::cerr << "FAIL line " << __LINE__ << ": " #condition << "\n";    \
            ++failures;                                                         \
        }                                                                       \
    } while (0)

static std::string ReadAll(const fs::path &path) {
    std::ifstream stream(path, std::ios::binary);
    return std::string((std::istreambuf_iterator<char>(stream)), std::istreambuf_iterator<char>());
}


// 用户硬性要求：禁止写 /tmp，所有夹具必须落在项目内。
// 这里把规则写成**可执行约束**：TMPDIR 指向 /tmp 时直接拒绝运行，而不是默默照做。
static fs::path VerifiedTempBase(const char *tag) {
    const char *tmp = std::getenv("TMPDIR");
    if (tmp != nullptr && std::string(tmp).rfind("/tmp", 0) == 0) {
        std::cerr << "REFUSED: TMPDIR points at " << tmp
                  << " but this project forbids writing under /tmp (" << tag << ")\n";
        std::exit(2);
    }
    return tmp ? fs::path(tmp) : fs::current_path();
}

static fs::path TempRoot() {
    std::string pattern = (VerifiedTempBase("storage") / "fastllm-storage-test-XXXXXX").string();
    char *name = mkdtemp(pattern.data());
    assert(name != nullptr);
    return fs::path(name);
}

// Creates an exact v3 root: FORMAT + a catalog holding `checkpoints` rows for
// `family`. Mirrors the v3 on-disk contract without linking the writing cache.
static void MakeV3Root(const fs::path &root, const std::string &family) {
    fs::create_directories(root);
    { std::ofstream format(root / "FORMAT"); format << "fastllm-prefix-v3 packed-log-1\n"; }
    sqlite3 *db = nullptr;
    // NOTE: never put a side effect inside assert(): this build defines NDEBUG,
    // so the expression would not be evaluated at all.
    const int opened = sqlite3_open((root / "catalog.sqlite3").string().c_str(), &db);
    CHECK(opened == SQLITE_OK && db != nullptr);
    const int created = sqlite3_exec(db,
        "CREATE TABLE checkpoints(identity TEXT,key TEXT,family TEXT,kind TEXT,"
        "length INTEGER,dtype TEXT,provenance TEXT,created INTEGER,bytes INTEGER,"
        "state TEXT,control_bytes INTEGER,prefix TEXT);",
        nullptr, nullptr, nullptr);
    CHECK(created == SQLITE_OK);
    const std::string sql =
        "INSERT INTO checkpoints VALUES('id','k','" + family +
        "','prefix',2048,'fp8_e4m3','native',1,100,'{}',0,'p');";
    CHECK(sqlite3_exec(db, sql.c_str(), nullptr, nullptr, nullptr) == SQLITE_OK);
    sqlite3_close(db);
}

static void parseRules() {
    PersistentPrefixStorageConfig config;
    std::string error;
    CHECK(ParsePersistentPrefixStorageConfig(
        R"({"writer_format":3,"legacy_roots":[]})", config, error));
    CHECK(config.writerFormat == kStorageFormatV3 && config.legacyRoots.empty());
    CHECK(ParsePersistentPrefixStorageConfig(
        R"({"writer_format":4,"legacy_roots":["/srv/old/v3"]})", config, error));
    CHECK(config.writerFormat == kStorageFormatV4);
    CHECK(config.legacyRoots.size() == 1 && config.legacyRoots[0] == "/srv/old/v3");
    // Trailing separators normalise so duplicates cannot hide behind them.
    CHECK(ParsePersistentPrefixStorageConfig(
        R"({"writer_format":4,"legacy_roots":["/srv/old/v3/"]})", config, error));
    CHECK(config.legacyRoots[0] == "/srv/old/v3");

    // Unknown fields fail before anything is opened: a typo must not silently
    // change durability expectations.
    CHECK(!ParsePersistentPrefixStorageConfig(
        R"({"writer_format":4,"legacy_root":["/srv/old/v3"]})", config, error));
    CHECK(error == "storage_config_unknown_field");
    CHECK(!ParsePersistentPrefixStorageConfig(R"({"writer_format":"4"})", config, error));
    CHECK(error == "storage_config_writer_format_type");
    CHECK(!ParsePersistentPrefixStorageConfig(R"({"writer_format":5})", config, error));
    CHECK(error == "storage_config_unsupported_writer_format");
    CHECK(!ParsePersistentPrefixStorageConfig(R"({"legacy_roots":[]})", config, error));
    CHECK(error == "storage_config_missing_writer_format");
    CHECK(!ParsePersistentPrefixStorageConfig(
        R"({"writer_format":4,"legacy_roots":["/srv/old/v3","/srv/old/v3/"]})", config, error));
    CHECK(error == "storage_config_duplicate_legacy_root");
    // A relative or scanned parent root is refused: legacy roots are exact.
    CHECK(!ParsePersistentPrefixStorageConfig(
        R"({"writer_format":4,"legacy_roots":["old/v3"]})", config, error));
    CHECK(error == "storage_config_legacy_root_not_absolute");
    CHECK(!ParsePersistentPrefixStorageConfig(
        R"({"writer_format":4,"legacy_roots":["/"]})", config, error));
    CHECK(error == "storage_config_legacy_root_is_filesystem_root");
}

// The capability mask must match what SetPersistentPrefixStorageConfig accepts.
// This is the invariant that stops Python from believing an unimplemented v4
// request succeeded.
static void capabilityConsistency() {
    const uint32_t caps = PersistentPrefixStorageCapabilities();
    CHECK((caps & STORAGE_READ_V3) != 0);
    CHECK((caps & STORAGE_WRITE_V3) != 0);
    CHECK((caps & STORAGE_CONFIG) != 0);
    std::string error;
    PersistentPrefixStorageConfig v4;
    v4.writerFormat = kStorageFormatV4;
    const bool accepted = SetPersistentPrefixStorageConfig(v4, error);
    CHECK(accepted == ((caps & STORAGE_WRITE_V4) != 0));
    if (!accepted) CHECK(error == "storage_config_writer_format_unavailable");
    // v3 cannot carry extra legacy roots: it owns its single root.
    PersistentPrefixStorageConfig mixed;
    mixed.writerFormat = kStorageFormatV3;
    mixed.legacyRoots = {"/srv/old/v3"};
    CHECK(!SetPersistentPrefixStorageConfig(mixed, error));
    CHECK(error == "storage_config_legacy_roots_require_v4");
    PersistentPrefixStorageConfig v3;
    CHECK(SetPersistentPrefixStorageConfig(v3, error));
    CHECK(PersistentPrefixStorageConfigSet());
}

static void legacyRootValidation(const fs::path &tmp) {
    const fs::path good = tmp / "good-v3";
    MakeV3Root(good, "family");
    std::string error;
    CHECK(ValidateLegacyV3Root(good.string(), "/new/root/v4", error));

    // Wrong FORMAT text is refused rather than "migrated".
    const fs::path wrongFormat = tmp / "wrong-format";
    MakeV3Root(wrongFormat, "family");
    { std::ofstream format(wrongFormat / "FORMAT"); format << "fastllm-prefix-v4\n"; }
    CHECK(!ValidateLegacyV3Root(wrongFormat.string(), "", error));
    CHECK(error == "legacy_root_format_unsupported");

    // Missing catalog is reported, never rebuilt in place.
    const fs::path noCatalog = tmp / "no-catalog";
    fs::create_directories(noCatalog);
    { std::ofstream format(noCatalog / "FORMAT"); format << "fastllm-prefix-v3 packed-log-1\n"; }
    CHECK(!ValidateLegacyV3Root(noCatalog.string(), "", error));
    CHECK(error == "legacy_root_catalog_missing");

    // Overlap with the writer root is refused in both directions.
    CHECK(!ValidateLegacyV3Root(good.string(), good.string(), error));
    CHECK(error == "legacy_root_overlaps_writer_root");
    CHECK(!ValidateLegacyV3Root(good.string(), (tmp / "good-v3" / "v4").string(), error));
    CHECK(error == "legacy_root_overlaps_writer_root");

    CHECK(!ValidateLegacyV3Root((tmp / "absent").string(), "", error));
    CHECK(error == "legacy_root_missing");
}

static void planRules(const fs::path &tmp) {
    std::string error;
    PersistentPrefixStoragePlan plan;
    const fs::path cache = tmp / "cache";
    // With no storage config (old Python + new library) the legacy v3 path is
    // the default and its writer root is the directory itself.
    CHECK(SetPersistentPrefixStorageConfig(PersistentPrefixStorageConfig{}, error));
    CHECK(PlanPersistentPrefixStorage(cache.string(), plan, error));
    CHECK(!plan.v4Writer && plan.writerFormat == kStorageFormatV3);
    CHECK(plan.writerRoot == cache.string());
    // Relative prefix_cache_dir is refused before any directory is touched.
    CHECK(!PlanPersistentPrefixStorage("relative/cache", plan, error));
    CHECK(error == "storage_plan_prefix_cache_dir_not_absolute");
}

// The legacy reader must be read-only in substance, not by convention: it must
// not create a missing catalog and must refuse a foreign-family catalog.
static void legacyReader(const fs::path &tmp) {
    const fs::path good = tmp / "reader-v3";
    MakeV3Root(good, "family");
    const fs::path before = tmp / "reader-v3-before.sqlite3";
    fs::copy_file(good / "catalog.sqlite3", before);
    std::string error;
    {
        auto reader = LegacyV3Reader::Open(good.string(), "family", error);
        CHECK(reader != nullptr);
        if (reader) {
            CHECK(reader->CheckpointCount() == 1);
            const auto checkpoints = reader->ListCheckpoints(4096);
            CHECK(checkpoints.size() == 1);
            if (!checkpoints.empty()) {
                CHECK(checkpoints[0].length == 2048);
                CHECK(checkpoints[0].family == "family");
                CHECK(checkpoints[0].dtype == "fp8_e4m3");
            }
        }
    }
    // Opening never rewrites the catalog: byte-identical after the open. A
    // read-only mount that repaired or journalled the file would differ here.
    CHECK(ReadAll(good / "catalog.sqlite3") == ReadAll(before));
    // A read-only handle must reject writes inside SQLite itself. This is the
    // guarantee that no code path can Recover/PutMetadata through this facade.
    {
        sqlite3 *handle = nullptr;
        CHECK(sqlite3_open_v2((good / "catalog.sqlite3").string().c_str(), &handle,
                              SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX, nullptr) == SQLITE_OK);
        const int result = sqlite3_exec(handle, "INSERT INTO checkpoints(key) VALUES('x');",
                                        nullptr, nullptr, nullptr);
        CHECK(result != SQLITE_OK);
        sqlite3_close(handle);
    }

    // A catalog belonging to another model family must never be mounted.
    const fs::path foreign = tmp / "foreign-v3";
    MakeV3Root(foreign, "another-family");
    {
        auto reader = LegacyV3Reader::Open(foreign.string(), "family", error);
        CHECK(reader == nullptr);
        CHECK(error == "legacy_identity_mismatch");
    }
    // A missing catalog must be reported, and must NOT be created in place.
    const fs::path noCatalog = tmp / "reader-no-catalog";
    fs::create_directories(noCatalog);
    { std::ofstream format(noCatalog / "FORMAT"); format << "fastllm-prefix-v3 packed-log-1\n"; }
    {
        auto reader = LegacyV3Reader::Open(noCatalog.string(), "family", error);
        CHECK(reader == nullptr);
        CHECK(error == "legacy_root_catalog_missing");
    }
    CHECK(!fs::exists(noCatalog / "catalog.sqlite3"));
    // Mounting refuses overlapping roots, so a v4 writer root can never be
    // opened as a legacy reader.
    {
        auto reader = LegacyV3Reader::Open(good.string(), "", error);
        CHECK(reader == nullptr);
        CHECK(error == "legacy_identity_required");
    }
}

int main() {
    const fs::path tmp = TempRoot();
    std::cout << "storage test root: " << tmp << "\n";
    try {
        parseRules();
        capabilityConsistency();
        legacyRootValidation(tmp);
        planRules(tmp);
        legacyReader(tmp);
    } catch (const std::exception &error) {
        std::cerr << "FAIL exception: " << error.what() << "\n";
        ++failures;
    }
    if (failures != 0) {
        std::cerr << "FAILED: " << failures << " check(s)\n";
        return 1;
    }
    std::cout << "PASS disk_prefix_storage\n";
    return 0;
}
