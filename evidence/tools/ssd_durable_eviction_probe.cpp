#include "fastllm.h"
#include "models/qwen3_5.h"
#include "utils/disk_prefix_cache.h"
#include <atomic>
#include <filesystem>
#include <iostream>
#include <list>
#include <map>
#include <memory>
#include <mutex>
#include <set>
#include <condition_variable>
#include <deque>
#include <thread>
#include <tuple>
#include <sqlite3.h>

using namespace fastllm;
using Json = DiskPrefixCache::Json;

// The build script extracts this fragment verbatim from the current product:
// real host-LRU admission, no model or CUDA allocation.
namespace fastllm {
struct Qwen35PrefixWriteStatus { std::atomic<int> state{0}; };
struct Qwen35TestStats { std::atomic<uint64_t> poolBytes{0}, lruEvictedPages{0}; };
static bool Qwen35SpillStatsEnabled() { return false; }
static Qwen35TestStats &Qwen35SpillStatsRef() { static Qwen35TestStats stats; return stats; }
static uint64_t Qwen35L2HostKVPoolLimitBytes() { return 64; }
#include "qwen35_spill_eviction_fragment.inc"
}

static void Require(bool value, const char *message) {
    if (!value) throw std::runtime_error(message);
}

static bool RootExists(const std::filesystem::path &directory, const std::string &key) {
    sqlite3 *database = nullptr;
    if (sqlite3_open_v2((directory / "v4/catalog.sqlite3").c_str(), &database,
                      SQLITE_OPEN_READONLY, nullptr) != SQLITE_OK) {
        if (database) sqlite3_close(database);
        return false;
    }
    sqlite3_stmt *statement = nullptr;
    bool exists = false;
    if (sqlite3_prepare_v2(database, "SELECT 1 FROM roots WHERE key=? AND live=1", -1,
                           &statement, nullptr) == SQLITE_OK) {
        sqlite3_bind_text(statement, 1, key.c_str(), -1, SQLITE_TRANSIENT);
        exists = sqlite3_step(statement) == SQLITE_ROW;
    }
    sqlite3_finalize(statement);
    sqlite3_close(database);
    return exists;
}

int main(int argc, char **argv) {
    if (argc != 2 || std::filesystem::exists(argv[1])) return 2;
    try {
        auto ramOwner = std::make_shared<Qwen35SpillState>();
        auto &ram = *ramOwner;
        std::vector<std::shared_ptr<Qwen35PrefixWriteStatus>> statuses;
        for (int i = 0; i < 4; ++i) {
            Qwen35SpillKey key{uint64_t(i + 1), 0, 0, 0};
            auto page = std::make_shared<Qwen35SpilledPage>();
            page->hostBytes.assign(16, char(i));
            page->writeStatus = std::make_shared<Qwen35PrefixWriteStatus>();
            statuses.push_back(page->writeStatus);
            ram.lru.push_back(key);
            page->lruPosition = std::prev(ram.lru.end());
            ram.pool.emplace(key, page); ram.bytes += 16;
        }
        Require(!Qwen35SpillEvictFor(ram,16) && ram.pool.size() == 4,
                "RAM discarded an unacknowledged last copy");
        const std::filesystem::path directory(argv[1]);
        std::filesystem::create_directories(directory);
        const auto identity = DiskPrefixCache::Digest("durable-eviction-test");
        const auto key = DiskPrefixCache::Digest("checkpoint");
        const std::string payload(4096,'K');
        const auto hash = DiskPrefixCache::Digest(payload);
        const Json state = Json::object{{"kind","prefix"},{"length",128},
            {"family_identity",identity},{"kv_dtype","fp8_e4m3"},
            {"provenance","native"},{"prefix",key},
            {"linear_chunks",Json::array{Json::object{{"sha256",hash},{"bytes",4096}}}}};
        std::string error;
        auto store = DiskPrefixV4Store::Open(directory.string(),64ULL<<20,error);
        Require(bool(store),error.c_str());
        std::atomic<int> callbacks{0};
        std::atomic<bool> premature{false}, onCaller{false};
        const auto caller = std::this_thread::get_id();
        auto acknowledge = [&](bool durable) {
            if (durable && !RootExists(directory,key)) premature.store(true);
            if (std::this_thread::get_id() == caller) onCaller.store(true);
            Qwen35FinishSpillWrite(ramOwner, {statuses[1]}, durable, {});
            ++callbacks;
        };
        Require(store->SubmitStaged(key,identity,identity,state,true,{{hash,payload}},error,acknowledge),
                error.c_str());
        Require(store->ReapCheckpoint(nullptr,error),error.c_str());
        Require(callbacks.load() == 1 && !premature.load() && !onCaller.load(),
                "completion preceded durable root or ran on request caller");
        Require(Qwen35SpillEvictFor(ram,16) && !ram.pool.count({2,0,0,0}) &&
                ram.pool.count({1,0,0,0}) && ram.pool.count({3,0,0,0}),
                "RAM eviction did not select the only durable copy");
        Require(store->SubmitStaged(key,identity,identity,state,true,{{hash,payload}},error,acknowledge),
                error.c_str());
        Require(store->ReapCheckpoint(nullptr,error) && callbacks.load() == 2,
                "durable reuse did not acknowledge exactly once");
        const auto bad = DiskPrefixCache::Digest("invalid-checkpoint");
        auto failedOwner = std::make_shared<std::vector<uint8_t>>(64, uint8_t(17));
        std::weak_ptr<std::vector<uint8_t>> ownerWeak = failedOwner;
        Require(store->SubmitStaged(bad,identity,identity,
            Json::object{{"kind","prefix"},{"length",128},{"family_identity",identity},{"kv","invalid"}},
            false,{},error,[&, owner = failedOwner](bool durable) {
                Qwen35FinishSpillWrite(ramOwner, {statuses[2]}, durable, {owner}); ++callbacks;
            }),
            error.c_str());
        failedOwner.reset();
        Require(!store->ReapCheckpoint(nullptr,error) && callbacks.load() == 3 &&
                statuses[2]->state.load() == -1 && !RootExists(directory,bad),
                "failed accepted write was marked durable");
        Require(!ownerWeak.expired() && ram.failedWriteOwners.size() == 1 &&
                ownerWeak.lock()->at(0) == 17, "failed completion discarded its state owner");
        Require(!Qwen35SpillEvictFor(ram,32) && ram.pool.count({3,0,0,0}),
                "RAM eviction discarded a failed write's last copy");
        std::vector<std::string> data;
        Require(store->Load(key,static_cast<const std::string &>(identity),data,error),error.c_str());
        Require(std::find(data.begin(),data.end(),payload) != data.end(),"durable payload differs");
        std::cout << "T0 actual commit/reuse/failure acknowledgement, state retention and protected RAM eviction: PASS\n";
        return 0;
    } catch (const std::exception &error) {
        std::cerr << "T0 durability: FAIL " << error.what() << '\n';
        return 1;
    }
}
