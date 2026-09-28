// CPU tests for the v4 manifest-tree store (step ①/② of the approved order):
// real write path, recovery from the control log, index rebuild and space
// reclamation. No CUDA, no model, no service; all fixtures live under TMPDIR.
#include "utils/disk_prefix_cache.h"
#include "utils/disk_prefix_format_v4.h"

#include <cstdlib>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <iterator>
#include <string>
#include <vector>

namespace fs = std::filesystem;
using fastllm::DiskPrefixCache;
using fastllm::DiskPrefixV4Store;

static int failures = 0;
#define CHECK(condition)                                                     \
    do {                                                                     \
        if (!(condition)) {                                                  \
            std::cerr << "FAIL line " << __LINE__ << ": " #condition << "\n"; \
            ++failures;                                                      \
        }                                                                    \
    } while (0)

static fs::path TempRoot() {
    const char *tmp = std::getenv("TMPDIR");
    std::string pattern =
        ((tmp ? fs::path(tmp) : fs::current_path()) / "fastllm-v4store-test-XXXXXX").string();
    char *name = mkdtemp(pattern.data());
    CHECK(name != nullptr);
    return name ? fs::path(name) : fs::current_path();
}

static std::string ReadAll(const fs::path &path) {
    std::ifstream stream(path, std::ios::binary);
    return std::string((std::istreambuf_iterator<char>(stream)), std::istreambuf_iterator<char>());
}

static DiskPrefixV4Store::Object MakeObject(const std::string &bytes, uint32_t kind) {
    DiskPrefixV4Store::Object object;
    object.bytes = bytes;
    object.kind = kind;
    object.hash = DiskPrefixCache::Digest(bytes);
    return object;
}

static void writeReadRecover(const fs::path &root) {
    const std::string identity1 = DiskPrefixCache::Digest("identity-1");
    const auto first = MakeObject(std::string(4096, 'A'), 1);
    const auto second = MakeObject(std::string(1024, 'B'), 3);
    std::string error;
    {
        auto store = DiskPrefixV4Store::Open(root.string(), 1ull << 30, error);
        CHECK(store != nullptr);
        if (!store) { std::cerr << "open: " << error << "\n"; return; }
        CHECK(fs::exists(store->Root() + "/FORMAT"));
        CHECK(ReadAll(fs::path(store->Root()) / "FORMAT") ==
              "fastllm-prefix-v4 manifest-tree-1\n");
        uint64_t sequence = 0;
        CHECK(store->Commit("key-a", identity1, {first, second}, &sequence, error));
        CHECK(sequence > 0);
        CHECK(store->LiveCheckpoints() == 1);
        CHECK(store->LiveBytes() == first.bytes.size() + second.bytes.size());
        std::string identity;
        std::vector<std::string> loaded;
        CHECK(store->Load("key-a", identity, loaded, error));
        CHECK(identity == identity1 && loaded.size() == 2);
        CHECK(loaded[0] == first.bytes && loaded[1] == second.bytes);
        // A hash that does not match the bytes it claims is refused.
        auto forged = first;
        forged.hash = DiskPrefixCache::Digest("something else");
        CHECK(!store->Commit("key-bad", identity1, {forged}, nullptr, error));
        CHECK(error == "v4_object_checksum");
        // Reading an unknown key reports rather than inventing data.
        CHECK(!store->Load("missing", identity, loaded, error));
        CHECK(error == "v4_root_missing");
    }
    // Reopen with the existing catalog: the checkpoint must still load.
    {
        auto store = DiskPrefixV4Store::Open(root.string(), 1ull << 30, error);
        CHECK(store != nullptr);
        if (!store) return;
        CHECK(store->LiveCheckpoints() == 1);
        std::string identity;
        std::vector<std::string> loaded;
        CHECK(store->Load("key-a", identity, loaded, error));
        CHECK(loaded.size() == 2 && loaded[0] == first.bytes);
    }
    // The catalog is only a projection: deleting it must not lose the data.
    {
        fs::remove(fs::path(root) / "v4" / "catalog.sqlite3");
        std::error_code ignored;
        fs::remove(fs::path(root) / "v4" / "catalog.sqlite3-wal", ignored);
        fs::remove(fs::path(root) / "v4" / "catalog.sqlite3-shm", ignored);
        auto store = DiskPrefixV4Store::Open(root.string(), 1ull << 30, error);
        CHECK(store != nullptr);
        if (!store) { std::cerr << "rebuild: " << error << "\n"; return; }
        std::string identity;
        std::vector<std::string> loaded;
        CHECK(store->Load("key-a", identity, loaded, error));
        CHECK(loaded.size() == 2 && loaded[1] == second.bytes);
        CHECK(store->LiveCheckpoints() == 1);
    }
}

static void unfinishedTailPublishesNothing(const fs::path &root) {
    const std::string identity2 = DiskPrefixCache::Digest("identity-2");
    std::string error;
    const auto committed = MakeObject(std::string(2048, 'C'), 1);
    {
        auto store = DiskPrefixV4Store::Open(root.string(), 1ull << 30, error);
        CHECK(store != nullptr);
        if (!store) return;
        CHECK(store->Commit("tail-key", identity2, {committed}, nullptr, error));
    }
    const fs::path log = fs::path(root) / "v4" / "control.log";
    const std::string before = ReadAll(log);
    // Append a half-written record: it must never become visible.
    {
        std::ofstream out(log, std::ios::binary | std::ios::app);
        const std::string partial(64, '\0');
        out.write(partial.data(), partial.size());
    }
    auto store = DiskPrefixV4Store::Open(root.string(), 1ull << 30, error);
    CHECK(store != nullptr);
    if (!store) { std::cerr << "tail open: " << error << "\n"; return; }
    std::string identity;
    std::vector<std::string> loaded;
    CHECK(store->Load("tail-key", identity, loaded, error));
    CHECK(loaded.size() == 1 && loaded[0] == committed.bytes);
    CHECK(store->LiveCheckpoints() == 1);
    // The trailing garbage is still on disk: nothing silently rewrote it.
    CHECK(ReadAll(log).size() >= before.size() + 64);
}

static void corruptLogFailsClosed(const fs::path &root) {
    const std::string identity3 = DiskPrefixCache::Digest("identity-3");
    std::string error;
    const auto object = MakeObject(std::string(512, 'D'), 1);
    {
        auto store = DiskPrefixV4Store::Open(root.string(), 1ull << 30, error);
        CHECK(store != nullptr);
        if (!store) return;
        CHECK(store->Commit("corrupt-key", identity3, {object}, nullptr, error));
    }
    const fs::path log = fs::path(root) / "v4" / "control.log";
    std::string bytes = ReadAll(log);
    CHECK(bytes.size() > 4096 + 200);
    bytes[4096 + 20] = char(bytes[4096 + 20] ^ 0x1);   // break the second record
    { std::ofstream out(log, std::ios::binary | std::ios::trunc); out.write(bytes.data(), bytes.size()); }
    // Force a rebuild so the corrupt record must be examined.
    std::error_code ignored;
    fs::remove(fs::path(root) / "v4" / "catalog.sqlite3", ignored);
    fs::remove(fs::path(root) / "v4" / "catalog.sqlite3-wal", ignored);
    fs::remove(fs::path(root) / "v4" / "catalog.sqlite3-shm", ignored);
    auto store = DiskPrefixV4Store::Open(root.string(), 1ull << 30, error);
    CHECK(store == nullptr);            // fail closed
    CHECK(!error.empty());
    // The damaged log is preserved, not truncated or "repaired" in place.
    CHECK(ReadAll(log).size() == bytes.size());
}

static void quotaEvictionAndCompaction(const fs::path &root) {
    const std::string identity4 = DiskPrefixCache::Digest("identity-4");
    std::string error;
    const auto small = MakeObject(std::string(1024, 'E'), 1);
    const auto large = MakeObject(std::string(8192, 'F'), 1);
    // Quota fits only the newest checkpoint, forcing FIFO eviction of the first.
    auto store = DiskPrefixV4Store::Open(root.string(), large.bytes.size(), error);
    CHECK(store != nullptr);
    if (!store) { std::cerr << "quota open: " << error << "\n"; return; }
    CHECK(store->Commit("old", identity4, {small}, nullptr, error));
    CHECK(store->LiveCheckpoints() == 1);
    CHECK(store->Commit("new", identity4, {large}, nullptr, error));
    CHECK(store->LiveCheckpoints() == 1);      // "old" was retired
    CHECK(store->LiveBytes() <= large.bytes.size());
    std::string identity;
    std::vector<std::string> loaded;
    CHECK(!store->Load("old", identity, loaded, error));
    CHECK(error == "v4_root_missing");
    CHECK(store->Load("new", identity, loaded, error));
    CHECK(loaded.size() == 1 && loaded[0] == large.bytes);

    const fs::path log = fs::path(root) / "v4" / "control.log";
    const auto beforeCompaction = fs::file_size(log);
    const bool compacted = store->Compact(error);
    if (!compacted) std::cerr << "compact: " << error << "\n";
    CHECK(compacted);
    const auto afterCompaction = fs::file_size(log);
    // Compaction drops the retired checkpoint's object, so the log shrinks.
    CHECK(afterCompaction < beforeCompaction);
    CHECK(store->LiveCheckpoints() == 1);
    CHECK(store->Load("new", identity, loaded, error));
    CHECK(loaded.size() == 1 && loaded[0] == large.bytes);
    // Still readable after a reopen, i.e. the compacted log rebuilds correctly.
    store.reset();
    auto reopened = DiskPrefixV4Store::Open(root.string(), large.bytes.size(), error);
    CHECK(reopened != nullptr);
    if (reopened) {
        CHECK(reopened->LiveCheckpoints() == 1);
        CHECK(reopened->Load("new", identity, loaded, error));
        CHECK(loaded.size() == 1 && loaded[0] == large.bytes);
    }
}

int main() {
    const fs::path tmp = TempRoot();
    std::cout << "v4 store test root: " << tmp << "\n";
    try {
        writeReadRecover(tmp / "basic");
        unfinishedTailPublishesNothing(tmp / "tail");
        corruptLogFailsClosed(tmp / "corrupt");
        quotaEvictionAndCompaction(tmp / "quota");
    } catch (const std::exception &error) {
        std::cerr << "FAIL exception: " << error.what() << "\n";
        ++failures;
    }
    if (failures != 0) {
        std::cerr << "FAILED: " << failures << " check(s)\n";
        return 1;
    }
    std::cout << "PASS disk_prefix_store_v4\n";
    return 0;
}
