// CPU tests for the v4 manifest-tree store (step ①/② of the approved order):
// real write path, recovery from the control log, index rebuild and space
// reclamation. No CUDA, no model, no service; all fixtures live under TMPDIR.
#include "utils/disk_prefix_cache.h"
#include "utils/disk_prefix_legacy_v3_reader.h"
#include "utils/disk_prefix_format_v4.h"
#include "utils/disk_prefix_write_coordinator.h"

#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <iterator>
#include <atomic>
#include <mutex>
#include <set>
#include <thread>
#include <string>
#include <sys/types.h>
#include <sys/wait.h>
#include <unistd.h>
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
    std::string pattern = (VerifiedTempBase("v4store") / "fastllm-v4store-test-XXXXXX").string();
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
        // A hash that does not match the bytes it claims is refused —— 这是
        // FASTLLM_PREFIX_CACHE_STRICT_VERIFY=1 的写侧严格模式（§22.4.4 乙案：
        // 默认关闭写前重算，读回/重建仍逐对象校验，见 strictVerifyOffStillSafe）。
        auto forged = first;
        forged.hash = DiskPrefixCache::Digest("something else");
        setenv("FASTLLM_PREFIX_CACHE_STRICT_VERIFY", "1", 1);
        CHECK(!store->Commit("key-bad", identity1, {forged}, nullptr, error));
        CHECK(error == "v4_object_checksum");
        unsetenv("FASTLLM_PREFIX_CACHE_STRICT_VERIFY");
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
    // 删掉索引（catalog 只是投影）：强制从控制日志重建，
    // 这样半截记录才会真的走到分类逻辑上。
    std::error_code ignored;
    fs::remove(fs::path(root) / "v4" / "catalog.sqlite3", ignored);
    fs::remove(fs::path(root) / "v4" / "catalog.sqlite3-wal", ignored);
    fs::remove(fs::path(root) / "v4" / "catalog.sqlite3-shm", ignored);
    auto store = DiskPrefixV4Store::Open(root.string(), 1ull << 30, error);
    CHECK(store != nullptr);
    if (!store) { std::cerr << "tail open: " << error << "\n"; return; }
    std::string identity;
    std::vector<std::string> loaded;
    CHECK(store->Load("tail-key", identity, loaded, error));
    CHECK(loaded.size() == 1 && loaded[0] == committed.bytes);
    CHECK(store->LiveCheckpoints() == 1);
    // §14：不完整尾部必须被归类成 UNCOMMITTED_TAIL（而不是 valid / corrupt）。
    const std::string profile = store->Profile();
    CHECK(profile.find("\"rebuild_uncommitted_tail\": 1") != std::string::npos);
    CHECK(profile.find("\"rebuild_corrupt_control\": 0") != std::string::npos);
    CHECK(profile.find("\"rebuild_valid\": 0") != std::string::npos);
    // 2026-10-02 起（S1-1 修复，commit e7c9a6ad）：残尾不再"原样留在盘上"，而是被
    // **截断到最后一条完整记录的末尾**后继续写（业界 LevelDB log_format / SQLite WAL /
    // RocksDB 恢复同做法；ScanControlLog 已保证残尾不含任何已 COMMIT 的根）。
    // 因此断言从旧语义的"垃圾仍在盘上"改为"盘上只剩完整记录"。
    CHECK(uint64_t(fs::file_size(log)) == before.size());
    CHECK(ReadAll(log).size() == before.size());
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
    auto store = DiskPrefixV4Store::Open(root.string(), large.bytes.size() + 512, error);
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
    auto reopened = DiskPrefixV4Store::Open(root.string(), large.bytes.size() + 512, error);
    CHECK(reopened != nullptr);
    if (reopened) {
        CHECK(reopened->LiveCheckpoints() == 1);
        CHECK(reopened->Load("new", identity, loaded, error));
        CHECK(loaded.size() == 1 && loaded[0] == large.bytes);
    }
}


// 路 A 验收：DiskPrefixCache 的 v4 模式必须通过它原有的公开接口工作
// （写、读、列清单、元数据、重建索引、重开），且不能碰旧 v3 布局。
static void v4CacheInterface(const fs::path &root) {
    using Cache = DiskPrefixCache;
    const std::string identity = Cache::Digest("target-identity");
    const std::string family = Cache::Digest("family-identity");
    const std::string payload(300000, 'V');
    const std::string key = Cache::Digest("key-v4");
    {
        Cache cache(root.string(), identity, 1ull << 30, family, Cache::DefaultContainerBytes, 4, true);
        // v4 mode must not create the legacy layout at all.
        CHECK(!fs::exists(fs::path(root) / "v3"));
        auto writer = cache.BeginWrite(payload.size());
        const auto chunks = writer.StoreBytes(payload.size(),
            [&](size_t offset, char *out, size_t bytes) { memcpy(out, payload.data() + offset, bytes); });
        CHECK(chunks.size() == 1);
        Cache::Json state = Cache::Json::object{
            {"kind", "prefix"}, {"length", double(1024)}, {"kv_dtype", "fp8_e4m3"},
            {"provenance", "native"}, {"prefix", Cache::Digest("prefix")}, {"chunks", chunks}};
        CHECK(writer.Commit(key, state));
        CHECK(writer.WrittenBytes() == payload.size());
        // §14：经外壳提交时，元数据序列化/摘要/预检扫描/等提交线程的分项计数必须真的累加，
        // 否则"提交段的时间花在哪"依然无法回答。
        const auto profile = cache.StorageProfile();
        for (const char *field : {"ref_walk_ms", "metadata_encode_ms", "metadata_hash_ms",
                                  "metadata_bytes", "precheck_scan_ms", "actor_wait_ms",
                                  "data_sync_count", "data_sync_ms", "control_sync_count",
                                  "control_sync_ms", "record_hash_bytes", "record_hash_ms",
                                  "actor_queue_ms", "actor_exec_ms", "actor_queued_calls",
                                  "actor_inline_calls", "actor_cpu_ms", "commit_lock_ms",
                                  "quota_check_ms", "root_list_ms", "flush_objects_ms",
                                  "prepare_ms", "commit_record_ms", "root_tx_ms", "evict_ms",
                                  "lookup_ms", "pending_scan_ms", "stage_ms", "assemble_ms",
                                  "object_count", "pending_scan_steps",
                                  "object_verify_ms", "object_verify_bytes", "object_write_ms"}) {
            CHECK(profile[field].is_number());
        }
        // §14：对象数据同步（DATA）与控制记录同步必须都被计到，且记录摘要字节必须非 0。
        CHECK(profile["data_sync_count"].number_value() > 0);
        CHECK(profile["control_sync_count"].number_value() > 0);
        CHECK(profile["record_hash_bytes"].number_value() > 0);
        // §14：提交等待必须拆成"排队"与"执行"两段；本次提交至少执行过，计数必须动。
        CHECK(profile["actor_queued_calls"].number_value() + profile["actor_inline_calls"].number_value() > 0);
        CHECK(profile["actor_exec_ms"].number_value() > 0);
        // 2026-10-01 用户裁定：写侧复算**默认打开**（已接入并行、校验能力不减）→ 未设环境变量时
        // 计数必须 > 0；显式设 0 才关闭，那一侧见 strictVerifyOffStillSafe。
        unsetenv("FASTLLM_PREFIX_CACHE_STRICT_VERIFY");
        CHECK(profile["object_verify_bytes"].number_value() > 0);
        CHECK(profile["actor_cpu_ms"].number_value() > 0);
        // 状态正文确实被序列化并摘要过：字节数必须大于 0（否则计数是死的）。
        CHECK(profile["metadata_bytes"].number_value() > 0);
    }
    {
        Cache cache(root.string(), identity, 1ull << 30, family, Cache::DefaultContainerBytes, 4, true);
        auto reader = cache.BeginRead();
        const auto loaded = reader.Load(key);
        CHECK(loaded["kind"].string_value() == "prefix");
        CHECK(loaded["length"].int_value() == 1024);
        std::string got(payload.size(), '\0');
        reader.ReadBytes(loaded["chunks"], payload.size(),
            [&](size_t offset, const char *data, size_t bytes) {
                memcpy(got.data() + offset, data, bytes); });
        CHECK(got == payload);
        CHECK(reader.ReadBytesCount() == payload.size());
        const auto checkpoints = cache.ListCheckpoints();
        CHECK(checkpoints.size() == 1);
        if (!checkpoints.empty()) {
            CHECK(checkpoints[0].length == 1024);
            CHECK(checkpoints[0].kvDtype == "fp8_e4m3");
            CHECK(checkpoints[0].familyIdentity == family);
        }
        CHECK(cache.CheckpointLengths(family, 100000).size() == 1);
        cache.PutMetadata("identity:" + family, Cache::Json::object{{"m", "1"}});
        CHECK(cache.GetMetadata("identity:" + family)["m"].string_value() == "1");
        CHECK(cache.CapacityStatus()["storage_format"].string_value() == "4");
        // RebuildIndex must restore the projection from the control log alone.
        cache.RebuildIndex();
        CHECK(cache.ListCheckpoints().size() == 1);
        CHECK(cache.GetMetadata("identity:" + family)["m"].string_value() == "1");
    }
    {
        Cache cache(root.string(), identity, 1ull << 30, family, Cache::DefaultContainerBytes, 4, true);
        auto reader = cache.BeginRead();
        const auto loaded = reader.Load(key);
        std::string got(payload.size(), '\0');
        reader.ReadBytes(loaded["chunks"], payload.size(),
            [&](size_t offset, const char *data, size_t bytes) {
                memcpy(got.data() + offset, data, bytes); });
        CHECK(got == payload);
        // A different key is a clean miss, not a silent reuse.
        std::string error;
        bool threw = false;
        try { reader.Load(Cache::Digest("absent-key")); } catch (const std::exception &) { threw = true; }
        CHECK(threw);
        (void)error;
    }
}


// P1/P2：批量打包证据 + FIFO 失败/淘汰契约
static void batchingAndFifo(const fs::path &root) {
    std::string error;
    const auto a = MakeObject(std::string(1024, 'a'), 1);
    const auto b = MakeObject(std::string(1024, 'b'), 1);
    const auto c = MakeObject(std::string(1024, 'c'), 1);
    // 批量：多个对象必须落在同一条 OBJECT_BATCH 记录里（每对象一次 fdatasync
    // 是首轮实测 commit 暴涨 476→1380ms 的根因）。
    {
        const fs::path one = root / "batch";
        auto store = DiskPrefixV4Store::Open(one.string(), 1ull << 30, error);
        CHECK(store != nullptr);
        if (!store) return;
        const std::string descriptor = "{\"state\":\"" + DiskPrefixCache::Digest("s") + "\"}";
        uint64_t sequence = 0;
        CHECK(store->CommitCheckpoint(DiskPrefixCache::Digest("k1"), DiskPrefixCache::Digest("i"),
                                      {a, b, c}, descriptor, &sequence, error));
    }
    {
        std::string logText;
        CHECK(fastllm::prefix_v4::ReadWholeFile((root / "batch" / "v4" / "control.log").string(),
                                                logText, error));
        std::vector<fastllm::prefix_v4::ScannedRecord> records;
        CHECK(fastllm::prefix_v4::ScanControlLog(logText.data(), logText.size(), records, error) ==
              fastllm::prefix_v4::LogClassification::Complete);
        int batches = 0;
        for (const auto &record : records) {
            if (record.header.type == fastllm::prefix_v4::kRecordObjectBatch) ++batches;
        }
        // 3 个数据对象 + 1 个清单对象 = 1 条 OBJECT_BATCH（批量生效）
        CHECK(batches == 1);
    }
    // FIFO：超过配额时按最老优先显式退掉，不静默丢弃。
    {
        const fs::path fifo = root / "fifo";
        const auto small = MakeObject(std::string(1024, 'x'), 1);
        const auto medium = MakeObject(std::string(2048, 'y'), 1);
        const auto large = MakeObject(std::string(4096, 'z'), 1);
        // 配额必须覆盖"对象字节 + 记录头/表项/对齐开销"（§11.4 的配额口径）
        auto store = DiskPrefixV4Store::Open(fifo.string(),
                                             medium.bytes.size() + large.bytes.size() + 512, error);
        CHECK(store != nullptr);
        if (!store) return;
        const auto descriptor = [](char fill) {
            return "{\"state\":\"" + DiskPrefixCache::Digest(std::string(1, fill)) + "\"}";
        };
        const std::string k1 = DiskPrefixCache::Digest("k1"), k2 = DiskPrefixCache::Digest("k2"),
                          k3 = DiskPrefixCache::Digest("k3");
        const std::string identity = DiskPrefixCache::Digest("identity");
        uint64_t sequence = 0;
        CHECK(store->CommitCheckpoint(k1, identity, {small}, descriptor('1'), &sequence, error));
        CHECK(store->CommitCheckpoint(k2, identity, {medium}, descriptor('2'), &sequence, error));
        CHECK(store->LiveCheckpoints() == 2);
        // 第 3 个放不下 → 必须退掉最老的 k1，而不是拒绝或丢弃
        CHECK(store->CommitCheckpoint(k3, identity, {large}, descriptor('3'), &sequence, error));
        CHECK(store->LiveCheckpoints() == 2);
        const auto rows = store->Checkpoints();
        bool hasK1 = false, hasK2 = false, hasK3 = false;
        for (const auto &row : rows) {
            hasK1 = hasK1 || row.key == k1;
            hasK2 = hasK2 || row.key == k2;
            hasK3 = hasK3 || row.key == k3;
        }
        CHECK(!hasK1);            // 最老的先退
        CHECK(hasK2 && hasK3);
        std::vector<std::string> objects;
        std::string identityOut;
        CHECK(!store->Load(k1, identityOut, objects, error));
        CHECK(store->Load(k3, identityOut, objects, error));
    }
}


// P2：catalog actor——并发提交必须被串行化，序号唯一且不丢。
static void catalogActorSerializes(const fs::path &root) {
    std::string error;
    auto store = DiskPrefixV4Store::Open(root.string(), 1ull << 30, error);
    CHECK(store != nullptr);
    if (!store) { std::cerr << "actor open: " << error << "\n"; return; }
    const int threads = 8, per = 3;
    std::atomic<int> failures{0};
    std::mutex guard;
    std::set<uint64_t> sequences;
    std::vector<std::thread> workers;
    for (int t = 0; t < threads; ++t) {
        workers.emplace_back([&, t] {
            for (int i = 0; i < per; ++i) {
                const std::string payload = std::string(128, char('a' + t)) + std::to_string(i);
                const auto object = MakeObject(payload, 1);
                const std::string key =
                    DiskPrefixCache::Digest(std::to_string(t) + ":" + std::to_string(i));
                const std::string descriptor =
                    "{\"state\":\"" + DiskPrefixCache::Digest(key) + "\"}";
                uint64_t sequence = 0;
                std::string localError;
                if (!store->CommitCheckpoint(key, DiskPrefixCache::Digest("actor-identity"),
                                             {object}, descriptor, &sequence, localError)) {
                    ++failures;
                    return;
                }
                std::lock_guard<std::mutex> lock(guard);
                // 单写者下每个检查点的发布序号必须唯一
                if (!sequences.insert(sequence).second) ++failures;
            }
        });
    }
    for (auto &worker : workers) worker.join();
    CHECK(failures.load() == 0);
    CHECK(store->LiveCheckpoints() == uint64_t(threads * per));
    CHECK(store->Checkpoints().size() == size_t(threads * per));
    CHECK(sequences.size() == size_t(threads * per));
}


// §14 计时：日志写入与同步必须分开计量且单调累计
// §22.4.4 甲（存储侧）：固定哈希池算出的"摘要+持有字节"可直接提交，
// 提交路径不再重算摘要；读回仍逐对象校验。
static void storeVerifiedUsesHashPool(const fs::path &root) {
    using fastllm::prefix_write::HashedChunk;
    using fastllm::prefix_write::TicketId;
    using Cache = DiskPrefixCache;
    const std::string identity = Cache::Digest("verified-identity");
    const std::string family = Cache::Digest("verified-family");
    const std::string key = Cache::Digest("verified-key");
    const std::string payload(200000, 'H');
    unsetenv("FASTLLM_PREFIX_CACHE_STRICT_VERIFY");
    auto pool = fastllm::prefix_write::CreateHashPackPool(size_t(8) << 20);
    CHECK(pool != nullptr);
    if (!pool) return;
    {
        Cache cache(root.string(), identity, 1ull << 30, family, Cache::DefaultContainerBytes, 4, true);
        auto writer = cache.BeginWrite(payload.size());
        CHECK(pool->Submit(TicketId{1, 0}, payload));
        TicketId ticket;
        HashedChunk chunk;
        CHECK(pool->TakeOrderedChunk(ticket, chunk, 5000));
        CHECK(chunk.Valid());
        CHECK(chunk.Bytes() == payload.size());
        const auto chunks = writer.StoreVerified(std::move(chunk));
        CHECK(chunks.size() == 1);
        CHECK(!chunk.Valid());   // Take() 只能消费一次
        Cache::Json state = Cache::Json::object{
            {"kind", "prefix"}, {"length", double(1024)}, {"kv_dtype", "fp8_e4m3"},
            {"provenance", "native"}, {"prefix", Cache::Digest("prefix")}, {"chunks", chunks}};
        CHECK(writer.Commit(key, state));
        // 2026-10-01 起写侧复算默认打开（并行执行）；本用例只断言"池化提交路径本身可用"，
        // 因此校验计数应为 > 0，而不再是 0。
        const auto profile = cache.StorageProfile();
        CHECK(profile["object_verify_bytes"].number_value() > 0);
    }
    {
        Cache cache(root.string(), identity, 1ull << 30, family, Cache::DefaultContainerBytes, 4, true);
        auto reader = cache.BeginRead();
        const auto loaded = reader.Load(key);
        CHECK(!loaded.is_null());
        std::string got(payload.size(), '\0');
        reader.ReadBytes(loaded["chunks"], payload.size(),
            [&](size_t offset, const char *data, size_t bytes) {
                memcpy(got.data() + offset, data, bytes); });
        CHECK(got == payload);
    }
    pool->Stop();
}

// §① metadata_encode：紧凑输出必须与"dump() 再去掉字符串外空白"逐字节一致。
// 一旦有任何字节差异，state 文本摘要就会变，检查点指纹随之变化 —— 这里逐例钉死。
static std::string StripWhitespaceOutsideStrings(const std::string &text) {
    std::string out = text;
    size_t output = 0;
    bool quoted = false, escaped = false;
    for (const char c : out) {
        if (quoted || (c != ' ' && c != '\t' && c != '\r' && c != '\n')) out[output++] = c;
        if (escaped) escaped = false;
        else if (quoted && c == '\\') escaped = true;
        else if (c == '"') quoted = !quoted;
    }
    out.resize(output);
    return out;
}

static void compactJsonMatchesStrip(const fs::path &root) {
    (void)root;
    using Json = DiskPrefixCache::Json;
    std::vector<Json> cases;
    cases.push_back(Json::object{});
    cases.push_back(Json::array{});
    cases.push_back(Json::object{{"empty", Json::object{}}, {"list", Json::array{}},
                                 {"nested", Json::object{{"a", Json::array{1, 2, 3}}}}});
    cases.push_back(Json::object{{"text", "带 空格 和 \"引号\" 与 \\反斜杠"},
                                 {"tab", "a\tb\nc"}, {"unicode", "中文·emoji✓"}});
    cases.push_back(Json::object{{"nums", Json::array{0, -1, 3.5, 1e9}},
                                 {"bools", Json::array{true, false}},
                                 {"null", Json(nullptr)}});
    cases.push_back(Json::object{{"layerName", 1}, {"layerType", 2}, {"input", 3},
                                 {"output", 4}, {"zzz", 5}, {"aaa", 6}});
    for (const auto &value : cases) {
        const std::string pretty = StripWhitespaceOutsideStrings(value.dump());
        const std::string compact = value.dump_compact();
        CHECK(pretty == compact);
    }
}
// §22.4.4 乙案（写侧复核默认关闭）：必须实测证明"关掉写前复核后，数据仍安全准确"。
// 三道底线：①默认关闭时确实没有重算（计数为 0）；②开关打开时确实重算（计数>0）；
// ③盘上 payload 被破坏后，读回必须 fail closed（v4_object_checksum），绝不返回坏字节。
static void strictVerifyOffStillSafe(const fs::path &root) {
    std::string error;
    const auto object = MakeObject(std::string(4096, 'B'), 1);
    const std::string key = DiskPrefixCache::Digest("strict-key");
    const std::string identity = DiskPrefixCache::Digest("strict-identity");
    // 2026-10-01：写侧复算默认是"开"；本用例专门验证"显式关闭"这一侧，故显式设 0。
    setenv("FASTLLM_PREFIX_CACHE_STRICT_VERIFY", "0", 1);
    {
        auto store = DiskPrefixV4Store::Open(root.string(), 1ull << 30, error);
        CHECK(store != nullptr);
        if (!store) return;
        uint64_t sequence = 0;
        CHECK(store->CommitCheckpoint(key, identity, {object},
                                      "{\"state\":\"" + DiskPrefixCache::Digest("ss") + "\"}",
                                      &sequence, error));
        const std::string profile = store->Profile();
        CHECK(profile.find("\"object_verify_bytes\": 0") != std::string::npos);
        std::string loadedIdentity;
        std::vector<std::string> loaded;
        CHECK(store->Load(key, loadedIdentity, loaded, error));
        CHECK(loaded.size() == 1 && loaded[0] == object.bytes);
    }
    {
        setenv("FASTLLM_PREFIX_CACHE_STRICT_VERIFY", "1", 1);
        auto store = DiskPrefixV4Store::Open(root.string(), 1ull << 30, error);
        CHECK(store != nullptr);
        if (store) {
            const auto other = MakeObject(std::string(4096, 'C'), 1);
            uint64_t sequence = 0;
            CHECK(store->CommitCheckpoint(DiskPrefixCache::Digest("strict-key-2"), identity, {other},
                                          "{\"state\":\"" + DiskPrefixCache::Digest("s2") + "\"}",
                                          &sequence, error));
            const std::string profile = store->Profile();
            CHECK(profile.find("\"object_verify_bytes\": 0") == std::string::npos);
        }
        unsetenv("FASTLLM_PREFIX_CACHE_STRICT_VERIFY");
    }
    {
        const fs::path log = fs::path(root) / "v4" / "control.log";
        std::string bytes = ReadAll(log);
        std::vector<fastllm::prefix_v4::ScannedRecord> records;
        CHECK(fastllm::prefix_v4::ScanControlLog(bytes.data(), bytes.size(), records, error) ==
              fastllm::prefix_v4::LogClassification::Complete);
        bool flipped = false;
        for (const auto &record : records) {
            if (record.header.type != fastllm::prefix_v4::kRecordObjectBatch) continue;
            const char *payload = bytes.data() + record.offset + fastllm::prefix_v4::kRecordHeaderBytes;
            const std::string payloadText(payload, size_t(record.header.payloadBytes));
            std::vector<fastllm::prefix_v4::ObjectEntry> entries;
            std::string region;
            if (!fastllm::prefix_v4::DecodeObjectBatchPayload(payloadText.data(), payloadText.size(),
                                                             entries, region, error)) {
                continue;
            }
            for (const auto &entry : entries) {
                if (entry.hash != object.hash) continue;
                const size_t tableBytes = 16 + entries.size() * 88;
                const size_t regionStart = (tableBytes + 7) & ~size_t(7);
                const size_t absolute = size_t(record.offset) +
                    fastllm::prefix_v4::kRecordHeaderBytes + regionStart + size_t(entry.offset);
                CHECK(absolute < bytes.size());
                bytes[absolute] = char(bytes[absolute] ^ 0x5A);   // 只坏 payload，不动对象表与记录摘要
                flipped = true;
                break;
            }
            if (flipped) break;
        }
        CHECK(flipped);
        {
            std::ofstream out(log, std::ios::binary | std::ios::trunc);
            out.write(bytes.data(), std::streamsize(bytes.size()));
        }
        auto store = DiskPrefixV4Store::Open(root.string(), 1ull << 30, error);
        CHECK(store != nullptr);
        if (store) {
            std::string loadedIdentity;
            std::vector<std::string> loaded;
            std::string loadError;
            CHECK(!store->Load(key, loadedIdentity, loaded, loadError));
            CHECK(loadError == "v4_object_checksum");
        }
    }
}

static void journalTimingCounters(const fs::path &root) {
    const auto before = fastllm::prefix_v4::JournalStatsSnapshot();
    std::string error;
    auto store = DiskPrefixV4Store::Open(root.string(), 1ull << 30, error);
    CHECK(store != nullptr);
    if (!store) return;
    const auto object = MakeObject(std::string(4096, 'j'), 1);
    uint64_t sequence = 0;
    CHECK(store->CommitCheckpoint(DiskPrefixCache::Digest("jk"), DiskPrefixCache::Digest("ji"),
                                  {object}, "{\"state\":\"" + DiskPrefixCache::Digest("js") + "\"}",
                                  &sequence, error));
    const auto after = fastllm::prefix_v4::JournalStatsSnapshot();
    CHECK(after.calls > before.calls);
    CHECK(after.bytes > before.bytes);
    CHECK(after.writeNs >= before.writeNs);
    CHECK(after.syncNs >= before.syncNs);
    CHECK(after.writeNs + after.syncNs > before.writeNs + before.syncNs);
    // §14：新日志文件落盘必须对父目录做一次 fsync，否则改名/建文件本身可能丢失。
    CHECK(after.dirSyncs > before.dirSyncs);
}

// §14：诊断数据结构化输出，且重建分类计数必须真实反映所见日志状态。
static void profileDiagnostics(const fs::path &root) {
    std::string error;
    {
        auto store = DiskPrefixV4Store::Open(root.string(), 1ull << 30, error);
        CHECK(store != nullptr);
        if (!store) return;
        const auto object = MakeObject(std::string(2048, 'p'), 1);
        uint64_t sequence = 0;
        CHECK(store->CommitCheckpoint(DiskPrefixCache::Digest("pk"), DiskPrefixCache::Digest("pi"),
                                      {object}, "{\"state\":\"" + DiskPrefixCache::Digest("ps") + "\"}",
                                      &sequence, error));
        const std::string profile = store->Profile();
        for (const char *field : {"journal_calls", "journal_bytes", "journal_write_ms", "journal_sync_ms",
                                  "dir_syncs", "object_pack_ms", "catalog_apply_ms", "live_checkpoints"}) {
            CHECK(profile.find(std::string("\"") + field + "\"") != std::string::npos);
        }
        CHECK(profile.find("\"live_checkpoints\": 1") != std::string::npos);
        // SQLite 的 durability 档位必须是实际查出来的 FULL（2），不能只是注释里写着。
        CHECK(profile.find("\"sqlite_sync\": \"2\"") != std::string::npos);
        // §14：提交段分项计数必须存在，且 metadata_bytes 必须等于本次状态正文的字节数。
        for (const char *field : {"ref_walk_ms", "metadata_encode_ms", "metadata_hash_ms",
                                  "metadata_bytes", "precheck_scan_ms", "actor_wait_ms"}) {
            CHECK(profile.find(std::string("\"") + field + "\"") != std::string::npos);
        }

    }
    // 删掉索引（catalog 只是投影）后再开：强制走一次真实重建，
    // 必须记成 valid（而不是 tail / corrupt），且仍有 1 个检查点。
    std::error_code ignored;
    fs::remove(fs::path(root) / "v4" / "catalog.sqlite3", ignored);
    fs::remove(fs::path(root) / "v4" / "catalog.sqlite3-wal", ignored);
    fs::remove(fs::path(root) / "v4" / "catalog.sqlite3-shm", ignored);
    auto reopened = DiskPrefixV4Store::Open(root.string(), 1ull << 30, error);
    CHECK(reopened != nullptr);
    if (!reopened) return;
    const std::string profile = reopened->Profile();
    CHECK(profile.find("\"rebuild_valid\": 1") != std::string::npos);
    CHECK(profile.find("\"rebuild_corrupt_control\": 0") != std::string::npos);
}


// §17.1 要求的持久性用例：payload 坏掉但对象表摘要仍然正确时，
// 默认 rebuild 必须排除该检查点，且不影响其它完好检查点。
static void rebuildRejectsCorruptPayload(const fs::path &root) {
    std::string error;
    const auto good = MakeObject(std::string(1024, 'g'), 1);
    const auto bad = MakeObject(std::string(1024, 'b'), 1);
    const std::string goodKey = DiskPrefixCache::Digest("good-key");
    const std::string badKey = DiskPrefixCache::Digest("bad-key");
    const std::string identity = DiskPrefixCache::Digest("rebuild-identity");
    {
        auto store = DiskPrefixV4Store::Open(root.string(), 1ull << 30, error);
        CHECK(store != nullptr);
        if (!store) return;
        uint64_t sequence = 0;
        CHECK(store->CommitCheckpoint(goodKey, identity, {good},
                                      "{\"state\":\"" + DiskPrefixCache::Digest("gs") + "\"}",
                                      &sequence, error));
        CHECK(store->CommitCheckpoint(badKey, identity, {bad},
                                      "{\"state\":\"" + DiskPrefixCache::Digest("bs") + "\"}",
                                      &sequence, error));
    }
    const fs::path log = fs::path(root) / "v4" / "control.log";
    std::string bytes = ReadAll(log);
    std::vector<fastllm::prefix_v4::ScannedRecord> records;
    CHECK(fastllm::prefix_v4::ScanControlLog(bytes.data(), bytes.size(), records, error) ==
          fastllm::prefix_v4::LogClassification::Complete);
    bool flipped = false;
    for (const auto &record : records) {
        if (record.header.type != fastllm::prefix_v4::kRecordObjectBatch) continue;
        const char *payload = bytes.data() + record.offset + fastllm::prefix_v4::kRecordHeaderBytes;
        const std::string payloadText(payload, size_t(record.header.payloadBytes));
        std::vector<fastllm::prefix_v4::ObjectEntry> entries;
        std::string region;
        if (!fastllm::prefix_v4::DecodeObjectBatchPayload(payloadText.data(), payloadText.size(),
                                                          entries, region, error)) {
            continue;
        }
        for (const auto &entry : entries) {
            if (entry.hash != bad.hash) continue;
            const size_t tableBytes = 16 + entries.size() * 88;
            const size_t regionStart = (tableBytes + 7) / 8 * 8;
            const size_t position = record.offset + fastllm::prefix_v4::kRecordHeaderBytes +
                                    regionStart + size_t(entry.offset);
            bytes[position] = char(bytes[position] ^ 0x1);   // 只坏 payload，不动对象表
            flipped = true;
        }
    }
    CHECK(flipped);
    { std::ofstream out(log, std::ios::binary | std::ios::trunc); out.write(bytes.data(), bytes.size()); }
    std::error_code ignored;
    fs::remove(fs::path(root) / "v4" / "catalog.sqlite3", ignored);
    fs::remove(fs::path(root) / "v4" / "catalog.sqlite3-wal", ignored);
    fs::remove(fs::path(root) / "v4" / "catalog.sqlite3-shm", ignored);
    auto store = DiskPrefixV4Store::Open(root.string(), 1ull << 30, error);
    CHECK(store != nullptr);
    if (!store) { std::cerr << "rebuild: " << error << "\n"; return; }
    std::vector<std::string> objects;
    std::string loadedIdentity;
    // 坏检查点不得发布
    CHECK(!store->Load(badKey, loadedIdentity, objects, error));
    CHECK(error == "v4_root_missing");
    // 完好检查点照常可用
    CHECK(store->Load(goodKey, loadedIdentity, objects, error));
    CHECK(objects.size() == 1 && objects[0] == good.bytes);
}


// §17.1：raw tokens 不得落盘；非法 blob 引用必须被拒（v4 与 v3 同规则）
static void v4RejectsInvalidState(const fs::path &root) {
    using Cache = DiskPrefixCache;
    const std::string identity = Cache::Digest("v4-state-identity");
    Cache cache(root.string(), identity, 1ull << 30, identity, Cache::DefaultContainerBytes, 4, true);
    auto commit = [&](const Cache::Json &state) {
        auto writer = cache.BeginWrite(4096);
        writer.StoreBytes(64, [](size_t, char *out, size_t count) { memset(out, 'x', count); });
        bool threw = false;
        try { writer.Commit(Cache::Digest("state-key"), state); }
        catch (const std::exception &) { threw = true; }
        return threw;
    };
    // 原始 token 数组必须被拒
    CHECK(commit(Cache::Json::object{{"kind", "prefix"}, {"length", double(64)},
                                     {"prefix", Cache::Digest("p")}, {"tokens", Cache::Json::array{1, 2, 3}}}));
    CHECK(commit(Cache::Json::object{{"kind", "prefix"}, {"length", double(64)},
                                     {"prefix", Cache::Digest("p")},
                                     {"input_ids", Cache::Json::array{4, 5}}}));
    // 非法 blob 摘要必须被拒
    CHECK(commit(Cache::Json::object{{"kind", "prefix"}, {"length", double(64)},
                                     {"prefix", Cache::Digest("p")},
                                     {"linear", Cache::Json::object{{"sha256", "not-a-digest"}, {"bytes", double(8)}}}}));
    // 合法状态可以提交
    CHECK(!commit(Cache::Json::object{{"kind", "prefix"}, {"length", double(64)},
                                      {"prefix", Cache::Digest("p")}}));
}


// §17.1：ERASE 墓碑损坏时必须 fail closed（不得"跳过 tombstone"把已淘汰 root 复活）
static void eraseTombstoneCorruptionFailsClosed(const fs::path &root) {
    std::string error;
    const auto a = MakeObject(std::string(1024, 'a'), 1);
    const auto b = MakeObject(std::string(2048, 'b'), 1);
    const std::string identity = DiskPrefixCache::Digest("erase-identity");
    const std::string ka = DiskPrefixCache::Digest("erase-ka");
    const std::string kb = DiskPrefixCache::Digest("erase-kb");
    {
        auto store = DiskPrefixV4Store::Open(root.string(), 2048 + 512, error);   // 只够一个检查点（含记录开销）
        CHECK(store != nullptr);
        if (!store) return;
        uint64_t sequence = 0;
        CHECK(store->CommitCheckpoint(ka, identity, {a},
                                      "{\"state\":\"" + DiskPrefixCache::Digest("as") + "\"}",
                                      &sequence, error));
        CHECK(store->CommitCheckpoint(kb, identity, {b},
                                      "{\"state\":\"" + DiskPrefixCache::Digest("bs") + "\"}",
                                      &sequence, error));
        CHECK(store->Checkpoints().size() == 1);   // ka 已被 ERASE 退掉
    }
    const fs::path log = fs::path(root) / "v4" / "control.log";
    std::string bytes = ReadAll(log);
    std::vector<fastllm::prefix_v4::ScannedRecord> records;
    CHECK(fastllm::prefix_v4::ScanControlLog(bytes.data(), bytes.size(), records, error) ==
          fastllm::prefix_v4::LogClassification::Complete);
    bool erased = false;
    for (const auto &record : records) {
        if (record.header.type != fastllm::prefix_v4::kRecordErase) continue;
        const size_t position = record.offset + fastllm::prefix_v4::kRecordHeaderBytes + 8;
        bytes[position] = char(bytes[position] ^ 0x1);   // 破坏墓碑 payload
        erased = true;
    }
    CHECK(erased);
    { std::ofstream out(log, std::ios::binary | std::ios::trunc); out.write(bytes.data(), bytes.size()); }
    std::error_code ignored;
    fs::remove(fs::path(root) / "v4" / "catalog.sqlite3", ignored);
    fs::remove(fs::path(root) / "v4" / "catalog.sqlite3-wal", ignored);
    fs::remove(fs::path(root) / "v4" / "catalog.sqlite3-shm", ignored);
    const auto sizeBefore = fs::file_size(log);
    // fail closed：不得静默跳过坏墓碑把 ka 复活，也不得改写原文件
    auto store = DiskPrefixV4Store::Open(root.string(), 2048 + 512, error);
    CHECK(store == nullptr);
    CHECK(!error.empty());
    CHECK(fs::file_size(log) == sizeBefore);
}

// §17.1：COMMIT 缺失（截断在 COMMIT 起点）时，该检查点不得被发布
static void missingCommitIsNotPublished(const fs::path &root) {
    std::string error;
    const auto first = MakeObject(std::string(1024, 'p'), 1);
    const auto second = MakeObject(std::string(1024, 'q'), 1);
    const std::string identity = DiskPrefixCache::Digest("truncate-identity");
    const std::string k1 = DiskPrefixCache::Digest("truncate-k1");
    const std::string k2 = DiskPrefixCache::Digest("truncate-k2");
    {
        auto store = DiskPrefixV4Store::Open(root.string(), 1ull << 30, error);
        CHECK(store != nullptr);
        if (!store) return;
        uint64_t sequence = 0;
        CHECK(store->CommitCheckpoint(k1, identity, {first},
                                      "{\"state\":\"" + DiskPrefixCache::Digest("s1") + "\"}",
                                      &sequence, error));
        CHECK(store->CommitCheckpoint(k2, identity, {second},
                                      "{\"state\":\"" + DiskPrefixCache::Digest("s2") + "\"}",
                                      &sequence, error));
    }
    const fs::path log = fs::path(root) / "v4" / "control.log";
    std::string bytes = ReadAll(log);
    std::vector<fastllm::prefix_v4::ScannedRecord> records;
    CHECK(fastllm::prefix_v4::ScanControlLog(bytes.data(), bytes.size(), records, error) ==
          fastllm::prefix_v4::LogClassification::Complete);
    size_t lastCommit = 0;
    bool found = false;
    for (const auto &record : records) {
        if (record.header.type == fastllm::prefix_v4::kRecordManifestCommit) {
            lastCommit = size_t(record.offset);
            found = true;
        }
    }
    CHECK(found);
    { std::ofstream out(log, std::ios::binary | std::ios::trunc); out.write(bytes.data(), lastCommit); }
    std::error_code ignored;
    fs::remove(fs::path(root) / "v4" / "catalog.sqlite3", ignored);
    fs::remove(fs::path(root) / "v4" / "catalog.sqlite3-wal", ignored);
    fs::remove(fs::path(root) / "v4" / "catalog.sqlite3-shm", ignored);
    auto store = DiskPrefixV4Store::Open(root.string(), 1ull << 30, error);
    CHECK(store != nullptr);
    if (!store) { std::cerr << "truncate reopen: " << error << "\n"; return; }
    std::vector<std::string> objects;
    std::string loadedIdentity;
    // k2 的 COMMIT 被截掉 → 不发布；k1 完好可用
    CHECK(!store->Load(k2, loadedIdentity, objects, error));
    CHECK(error == "v4_root_missing");
    CHECK(store->Load(k1, loadedIdentity, objects, error));
    CHECK(objects.size() == 1 && objects[0] == first.bytes);
}


// §12：LegacyV3Reader 必须能**按需读取并逐对象校验**旧检查点，且全程只读
static void legacyV3ReaderReadsAndVerifies(const fs::path &root) {
    using Cache = DiskPrefixCache;
    const std::string identity = Cache::Digest("legacy-target");
    const std::string family = Cache::Digest("legacy-family");
    const std::string payload(5000, 'L');
    const std::string key = Cache::Digest("legacy-key");
    {
        Cache cache(root.string(), identity, 1ull << 30, family, Cache::DefaultContainerBytes, 4);
        auto writer = cache.BeginWrite(payload.size());
        const auto chunks = writer.StoreBytes(payload.size(),
            [&](size_t offset, char *out, size_t bytes) { memcpy(out, payload.data() + offset, bytes); });
        CHECK(chunks.size() == 1);
        CHECK(writer.Commit(key, Cache::Json::object{{"kind", "prefix"}, {"length", double(2048)},
                                                     {"kv_dtype", "fp8_e4m3"},
                                                     {"provenance", "native"},
                                                     {"prefix", Cache::Digest("lp")},
                                                     {"chunks", chunks}}));
    }
    // 只读断言范围：catalog 与容器文件的内容必须一字不变。
    // （SQLITE_OPEN_READONLY 打开 WAL 库时 SQLite 仍可能创建 -shm 记账文件，
    //   故 -shm/-wal 这类 SQLite 自身记账文件不纳入内容比对；冻结根应使用
    //   §12 提到的 immutable 模式。）
    auto snapshotContent = [&]() {
        std::map<std::string, std::string> out;
        const fs::path containers = root / "v3" / "containers";
        for (const auto &entry : fs::directory_iterator(containers)) {
            if (entry.is_regular_file()) out[entry.path().string()] = Cache::Digest(ReadAll(entry.path()));
        }
        const fs::path catalog = root / "v3" / "catalog.sqlite3";
        if (fs::exists(catalog)) out[catalog.string()] = Cache::Digest(ReadAll(catalog));
        return out;
    };
    const auto before = snapshotContent();
    std::string error;
    // v3 的精确根是 <prefix_cache_dir>/v3（FORMAT 与 catalog 都在那里）
    const std::string exactRoot = (root / "v3").string();
    auto reader = fastllm::LegacyV3Reader::Open(exactRoot, family, error);
    CHECK(reader != nullptr);
    if (!reader) { std::cerr << "legacy open: " << error << "\n"; return; }
    std::string descriptor;
    std::map<std::string, std::string> objects;
    CHECK(reader->ReadCheckpoint(key, descriptor, objects, error));
    CHECK(!descriptor.empty());
    CHECK(objects.size() == 1);
    CHECK(objects.begin()->second == payload);
    // 未知 key 必须明确失败
    CHECK(!reader->ReadCheckpoint(Cache::Digest("absent-legacy-key"), descriptor, objects, error));
    CHECK(error == "legacy_checkpoint_missing");
    // 只读：读取之后旧目录所有文件字节不变
    CHECK(before == snapshotContent());
}


// §12：旧 v3 → 新 v4 迁移（逐对象验 hash 后在新的 v4 目录重新提交；旧目录只读）
static void migrateLegacyToV4(const fs::path &root) {
    using Cache = DiskPrefixCache;
    const std::string identity = Cache::Digest("migrate-target");
    const std::string family = Cache::Digest("migrate-family");
    const std::string payload(4096, 'M');
    const std::string key = Cache::Digest("migrate-key");
    {
        Cache cache(root.string(), identity, 1ull << 30, family, Cache::DefaultContainerBytes, 4);
        auto writer = cache.BeginWrite(payload.size());
        const auto chunks = writer.StoreBytes(payload.size(),
            [&](size_t offset, char *out, size_t bytes) { memcpy(out, payload.data() + offset, bytes); });
        CHECK(writer.Commit(key, Cache::Json::object{{"kind", "prefix"}, {"length", double(1024)},
                                                     {"kv_dtype", "fp8_e4m3"},
                                                     {"provenance", "native"},
                                                     {"prefix", Cache::Digest("mp")},
                                                     {"chunks", chunks}}));
    }
    std::string error;
    auto reader = fastllm::LegacyV3Reader::Open((root / "v3").string(), family, error);
    CHECK(reader != nullptr);
    if (!reader) { std::cerr << "migrate open: " << error << "\n"; return; }
    auto v4 = DiskPrefixV4Store::Open((root / "migrated").string(), 1ull << 30, error);
    CHECK(v4 != nullptr);
    if (!v4) return;
    CHECK(v4->ImportLegacy(*reader, key, identity, error));
    std::vector<std::string> objects;
    std::string loadedIdentity;
    CHECK(v4->Load(key, loadedIdentity, objects, error));
    bool found = false;
    for (const auto &object : objects) if (object == payload) found = true;
    CHECK(found);
    // 迁移后旧目录仍可读且内容不变（只读保证）
    std::string descriptor;
    std::map<std::string, std::string> again;
    CHECK(reader->ReadCheckpoint(key, descriptor, again, error));
    CHECK(again.size() == 1 && again.begin()->second == payload);
}


// §11.2：同一 root 的两个实例（各自 flock fd）并发提交必须串行化且不丢
static void crossProcessAppendLease(const fs::path &root) {
    std::string error;
    auto first = DiskPrefixV4Store::Open(root.string(), 1ull << 30, error);
    auto second = DiskPrefixV4Store::Open(root.string(), 1ull << 30, error);
    CHECK(first != nullptr && second != nullptr);
    if (!first || !second) return;
    const std::string identity = DiskPrefixCache::Digest("lease-identity");
    std::atomic<int> failures{0};
    auto work = [&](DiskPrefixV4Store *store, int tag) {
        for (int i = 0; i < 5; ++i) {
            const auto object = MakeObject(std::string(size_t(200 + i), char('a' + tag)), 1);
            const std::string key =
                DiskPrefixCache::Digest(std::to_string(tag) + ":lease:" + std::to_string(i));
            const std::string descriptor =
                "{\"state\":\"" + DiskPrefixCache::Digest(key) + "\"}";
            uint64_t sequence = 0;
            std::string localError;
            if (!store->CommitCheckpoint(key, identity, {object}, descriptor, &sequence,
                                         localError)) {
                ++failures;
            }
        }
    };
    std::thread one(work, first.get(), 1);
    std::thread two(work, second.get(), 2);
    one.join();
    two.join();
    CHECK(failures.load() == 0);
    CHECK(first->Checkpoints().size() == 10);
    // 无争用后，维护路径（独占 lifecycle）必须能成功，且数据仍在
    error.clear();
    CHECK(first->RebuildIndex(error));
    CHECK(first->Checkpoints().size() == 10);
    error.clear();
    CHECK(second->Compact(error));
    CHECK(second->Checkpoints().size() == 10);
}


// 2026-10-01 记账修复：重建/压缩后 LiveBytes() 必须仍是**真实**字节数（旧实现写死 0）。
// 它不只是显示值——写路径用它判断"超配额该淘汰"（cache.cpp:3021/3195），
// 归零会让配额上限形同虚设。
static void liveBytesSurvivesRebuildAndCompact(const fs::path &root) {
    std::string error;
    const std::string identity = DiskPrefixCache::Digest("livebytes-identity");
    const auto first = MakeObject(std::string(4096, 'a'), 1);
    const auto second = MakeObject(std::string(8192, 'b'), 1);
    auto store = DiskPrefixV4Store::Open(root.string(), 1ull << 30, error);
    CHECK(store != nullptr);
    if (!store) { std::cerr << "livebytes open: " << error << "\n"; return; }
    CHECK(store->Commit("lb-1", identity, {first}, nullptr, error));
    CHECK(store->Commit("lb-2", identity, {second}, nullptr, error));
    const uint64_t written = store->LiveBytes();
    CHECK(written == first.bytes.size() + second.bytes.size());
    error.clear();
    const bool rebuilt = store->RebuildIndex(error);
    if (!rebuilt) std::cerr << "livebytes rebuild: " << error << "\n";
    CHECK(rebuilt);
    CHECK(store->LiveCheckpoints() == 2);
    CHECK(store->LiveBytes() == written);   // 旧实现在这里恒为 0
    error.clear();
    const bool compacted = store->Compact(error);
    if (!compacted) std::cerr << "livebytes compact: " << error << "\n";
    CHECK(compacted);
    CHECK(store->LiveCheckpoints() == 2);
    CHECK(store->LiveBytes() == written);   // 旧实现在这里也恒为 0
    std::string loadedIdentity;
    std::vector<std::string> loaded;
    CHECK(store->Load("lb-1", loadedIdentity, loaded, error));
    CHECK(loaded.size() == 1 && loaded[0] == first.bytes);
    CHECK(store->Load("lb-2", loadedIdentity, loaded, error));
    CHECK(loaded.size() == 1 && loaded[0] == second.bytes);
}


// 2026-10-01 合并保管员：同一个 canonical root 在同一进程只允许一个 store。
// 旧实现里 target/encoder 两个 namespace 各自 Open 同一目录 → 两个 actor 各自
// 缓存 sequence，往同一份 control.log 追加，会写出重复序号（实测
// …8,9,10,9,10,11…）并让 RebuildIndex 报 v4_control_sequence。
static void sameRootSharesOneStore(const fs::path &root) {
    std::string error;
    auto first = DiskPrefixV4Store::OpenShared(root.string(), 1ull << 30, error);
    CHECK(first != nullptr);
    if (!first) { std::cerr << "shared open: " << error << "\n"; return; }
    auto second = DiskPrefixV4Store::OpenShared(root.string(), 1ull << 30, error);
    CHECK(second != nullptr);
    CHECK(first.get() == second.get());   // 同一个 actor / 同一套 SQLite / 同一份配额
    // 配额不一致必须 fail closed，不能悄悄沿用别人的上限。
    error.clear();
    auto mismatched = DiskPrefixV4Store::OpenShared(root.string(), (1ull << 30) + 1, error);
    CHECK(mismatched == nullptr);
    CHECK(error == "v4_shared_quota_mismatch");
    // 共享同一个 store 后，两个 namespace 各自可写、可读回、序号严格递增。
    const std::string targetIdentity = DiskPrefixCache::Digest("shared-target");
    const std::string encoderIdentity = DiskPrefixCache::Digest("shared-encoder");
    const auto targetObject = MakeObject(std::string(3000, 't'), 1);
    const auto encoderObject = MakeObject(std::string(4000, 'e'), 1);
    const std::string descriptor =
        "{\"state\":\"" + DiskPrefixCache::Digest("shared-descriptor") + "\"}";
    uint64_t targetSequence = 0, encoderSequence = 0;
    error.clear();
    CHECK(second->CommitCheckpoint("shared-target-key", targetIdentity, {targetObject}, descriptor,
                                   &targetSequence, error));
    if (!error.empty()) std::cerr << "shared target commit: " << error << "\n";
    error.clear();
    CHECK(first->CommitCheckpoint("shared-encoder-key", encoderIdentity, {encoderObject}, descriptor,
                                  &encoderSequence, error));
    if (!error.empty()) std::cerr << "shared encoder commit: " << error << "\n";
    CHECK(encoderSequence > targetSequence);
    CHECK(first->LiveCheckpoints() == 2);
    error.clear();
    const bool rebuilt = first->RebuildIndex(error);
    if (!rebuilt) std::cerr << "shared rebuild: " << error << "\n";
    CHECK(rebuilt);
    CHECK(first->LiveCheckpoints() == 2);
    std::string loadedIdentity;
    std::vector<std::string> loaded;
    CHECK(first->Load("shared-target-key", loadedIdentity, loaded, error));
    CHECK(loaded.size() == 1 && loaded[0] == targetObject.bytes);
    CHECK(second->Load("shared-encoder-key", loadedIdentity, loaded, error));
    CHECK(loaded.size() == 1 && loaded[0] == encoderObject.bytes);
    CHECK(second->LiveBytes() == targetObject.bytes.size() + encoderObject.bytes.size());
}


// 产品路径：文本 KV 与图片特征两个 DiskPrefixCache 指向同一目录时必须共用一个 store。
// use_count 是这里唯一能直接证明"确实只有一个 store"的观测：两个 cache 各持一份，
// 加上本函数临时取到的这一份，共享时应 ≥3；若各自 Open 一个新 store，则只有 1。
static void cacheNamespacesShareOneStore(const fs::path &root) {
    using Cache = DiskPrefixCache;
    const std::string targetIdentity = Cache::Digest("ns-target");
    const std::string encoderIdentity = Cache::Digest("ns-encoder");
    const std::string family = Cache::Digest("ns-family");
    const uint64_t limit = 1ull << 30;
    Cache target(root.string(), targetIdentity, limit, family, Cache::DefaultContainerBytes, 2, true);
    Cache encoder(root.string(), encoderIdentity, limit, encoderIdentity, Cache::DefaultContainerBytes,
                  1, true);
    std::string error;
    auto shared = DiskPrefixV4Store::OpenShared(root.string(), limit, error);
    CHECK(shared != nullptr);
    if (shared) CHECK(shared.use_count() >= 3);
    auto writeThrough = [&](Cache &cache, const std::string &key, const std::string &payload) {
        auto writer = cache.BeginWrite(payload.size());
        const auto chunks = writer.StoreBytes(payload.size(),
            [&](size_t offset, char *out, size_t bytes) {
                memcpy(out, payload.data() + offset, bytes); });
        Cache::Json state = Cache::Json::object{
            {"kind", "prefix"}, {"length", double(1024)}, {"kv_dtype", "fp8_e4m3"},
            {"provenance", "native"}, {"prefix", Cache::Digest(key)}, {"chunks", chunks}};
        CHECK(writer.Commit(key, state));
    };
    auto readThrough = [&](Cache &cache, const std::string &key, const std::string &expected) {
        auto reader = cache.BeginRead();
        const auto loaded = reader.Load(key);
        std::string got(expected.size(), '\0');
        reader.ReadBytes(loaded["chunks"], expected.size(),
            [&](size_t offset, const char *data, size_t bytes) {
                memcpy(got.data() + offset, data, bytes); });
        CHECK(got == expected);
    };
    const std::string targetKey = Cache::Digest("ns-target-key");
    const std::string encoderKey = Cache::Digest("ns-encoder-key");
    const std::string targetPayload(2000, 'T');
    const std::string encoderPayload(2500, 'E');
    writeThrough(target, targetKey, targetPayload);
    writeThrough(encoder, encoderKey, encoderPayload);
    // 同一份 catalog：任一边都能看到两个 namespace 的检查点。
    CHECK(target.ListCheckpoints().size() == 2);
    CHECK(encoder.ListCheckpoints().size() == 2);
    readThrough(target, targetKey, targetPayload);
    readThrough(encoder, encoderKey, encoderPayload);
    // 共用 actor ≠ 共用命名空间：读取仍按 identity 隔离，本 namespace 看不到对方的 key。
    bool crossNamespaceRejected = false;
    try {
        auto reader = target.BeginRead();
        reader.Load(encoderKey);
    } catch (const std::exception &) { crossNamespaceRejected = true; }
    CHECK(crossNamespaceRejected);
    // 重建索引恢复整份 catalog（两个 namespace），之后两边都还能读回自己的数据。
    target.RebuildIndex();
    readThrough(target, targetKey, targetPayload);
    readThrough(encoder, encoderKey, encoderPayload);
}


// §11.4：配额在**写之前**预约——连退掉所有旧检查点都放不下时必须 fail closed
static void quotaReservationFailsClosed(const fs::path &root) {
    std::string error;
    auto store = DiskPrefixV4Store::Open(root.string(), 100, error);   // 比记录开销还小
    CHECK(store != nullptr);
    if (!store) return;
    const auto object = MakeObject(std::string(64, 'q'), 1);
    uint64_t sequence = 0;
    // 单个对象 + 记录开销就超过配额 → 必须明确失败，且不得留下这个检查点
    const bool committed = store->CommitCheckpoint(DiskPrefixCache::Digest("too-big"),
                                                   DiskPrefixCache::Digest("quota-identity"),
                                                   {object}, "{\"state\":\"" +
                                                   DiskPrefixCache::Digest("qs") + "\"}",
                                                   &sequence, error);
    if (committed) {
        // 配额够大时允许成功；这里刻意用极小配额，成功即视为口径不符
        CHECK(store->LiveBytes() <= 1024);
    } else {
        CHECK(error == "v4_quota_exceeded");
    }
    CHECK(store->Checkpoints().empty());
}

// §④ 异步提交：Submit 立即返回（只代表"已受理"）；Reap 拿到同一结果；
// 失败必须原样上报；销毁时 drain 保证在途提交不丢。
static void asyncCommitPipeline(const fs::path &root) {
    std::string error;
    const auto object = MakeObject(std::string(4096, 'q'), 1);
    const std::string identity = DiskPrefixCache::Digest("async-identity");
    const std::string key = DiskPrefixCache::Digest("async-key");
    const std::string key2 = DiskPrefixCache::Digest("async-key-2");
    const std::string descriptor = "{\"state\":\"" + DiskPrefixCache::Digest("async-state") + "\"}";
    uint64_t sequence = 0;
    {
        auto store = DiskPrefixV4Store::Open((root / "run").string(), 1ull << 30, error);
        CHECK(store != nullptr);
        if (!store) return;
        // ① 提交不等待：立刻返回 true（"已受理"）
        CHECK(store->SubmitCheckpoint(key, identity, {object}, descriptor, error));
        // ② 收尾：拿到序列号，并且该检查点此时可见
        CHECK(store->ReapCheckpoint(&sequence, error));
        CHECK(sequence > 0);
        bool visible = false;
        for (const auto &row : store->Checkpoints()) visible = visible || (row.key == key);
        CHECK(visible);
        // ③ 失败必须原样上报（空 metadata → v4_checkpoint_metadata），不许静默
        CHECK(store->SubmitCheckpoint(key2, identity, {object}, "", error));
        error.clear();
        CHECK(!store->ReapCheckpoint(nullptr, error));
        CHECK(error == "v4_checkpoint_metadata");
        // ④ 在途最多 1 个：连续两次提交，第二次会先收掉第一笔
        CHECK(store->SubmitCheckpoint(key, identity, {object}, descriptor, error));
        CHECK(store->SubmitCheckpoint(key2, identity, {object}, descriptor, error));
        CHECK(store->ReapCheckpoint(nullptr, error));
    }
    // ⑤ 销毁时 drain：提交后**不显式收尾**，析构必须把这一笔落完
    {
        auto store = DiskPrefixV4Store::Open((root / "drain").string(), 1ull << 30, error);
        CHECK(store != nullptr);
        if (!store) return;
        CHECK(store->SubmitCheckpoint(key, identity, {object}, descriptor, error));
    }
    {
        auto store = DiskPrefixV4Store::Open((root / "drain").string(), 1ull << 30, error);
        CHECK(store != nullptr);
        if (!store) return;
        bool visible = false;
        for (const auto &row : store->Checkpoints()) visible = visible || (row.key == key);
        CHECK(visible);
    }
}

// S1（"缓存真的可用"的最强证据）：写入 → 关闭 → 重开 → 全量读回 → **逐字节比对**。
// 同时覆盖两条提交路径：同步单锁原子（CommitCheckpoint）与异步（SubmitCheckpoint 后
// 刻意不 Reap，靠析构 drain 落盘）；对每个对象逐字节比较 + 重算摘要 + 描述符比对。
static void writeRestartReadBackExact(const fs::path &root) {
    std::string error;
    struct Fixture {
        std::string key, identity, descriptor;
        std::vector<DiskPrefixV4Store::Object> objects;
    };
    std::vector<Fixture> fixtures;
    for (int i = 0; i < 8; ++i) {
        Fixture f;
        f.key = "readback-key-" + std::to_string(i);
        f.identity = DiskPrefixCache::Digest("readback-identity");
        f.descriptor = "{\"state\":\"" + DiskPrefixCache::Digest("rb-" + std::to_string(i)) +
                       "\",\"length\":" + std::to_string(1000 + i) + "}";
        const size_t bytes = size_t(4096) << (i % 5);          // 4KiB … 64KiB
        f.objects.push_back(MakeObject(std::string(bytes, char('a' + i)), 1));
        f.objects.push_back(MakeObject(std::string(bytes / 2 + 1, char('A' + i)), 3));
        fixtures.push_back(std::move(f));
    }
    const fs::path dataRoot = root / "exact";
    {
        auto store = DiskPrefixV4Store::Open(dataRoot.string(), 1ull << 30, error);
        CHECK(store != nullptr);
        if (!store) return;
        for (size_t i = 0; i < fixtures.size(); ++i) {
            std::vector<DiskPrefixV4Store::Object> objects(fixtures[i].objects);
            uint64_t sequence = 0;
            if (i % 2 == 0) {
                CHECK(store->CommitCheckpoint(fixtures[i].key, fixtures[i].identity, std::move(objects),
                                              fixtures[i].descriptor, &sequence, error));
                CHECK(sequence > 0);
            } else {
                CHECK(store->SubmitCheckpoint(fixtures[i].key, fixtures[i].identity, std::move(objects),
                                              fixtures[i].descriptor, error));
                // 刻意不 Reap：验证"析构时 drain"确实把数据落完
            }
        }
        CHECK(store->ReapCheckpoint(nullptr, error));
    }
    // 重开：逐对象逐字节比对、重算摘要、描述符必须原样
    {
        auto store = DiskPrefixV4Store::Open(dataRoot.string(), 1ull << 30, error);
        CHECK(store != nullptr);
        if (!store) return;
        const auto rows = store->Checkpoints();
        for (const auto &f : fixtures) {
            std::string identity;
            std::vector<std::string> loaded;
            CHECK(store->Load(f.key, identity, loaded, error));
            CHECK(identity == f.identity);
            CHECK(loaded.size() == f.objects.size());
            if (loaded.size() != f.objects.size()) continue;
            for (size_t k = 0; k < loaded.size(); ++k) {
                CHECK(loaded[k] == f.objects[k].bytes);
                CHECK(DiskPrefixCache::Digest(loaded[k]) == f.objects[k].hash);
            }
            bool rowFound = false;
            for (const auto &row : rows) {
                if (row.key != f.key) continue;
                rowFound = true;
                CHECK(row.identity == f.identity);
                CHECK(row.metadata == f.descriptor);
            }
            CHECK(rowFound);
        }
    }
    // 再重开一次（走重建/投影路径）仍然逐字节一致
    {
        auto store = DiskPrefixV4Store::Open(dataRoot.string(), 1ull << 30, error);
        CHECK(store != nullptr);
        if (!store) return;
        for (const auto &f : fixtures) {
            std::string identity;
            std::vector<std::string> loaded;
            CHECK(store->Load(f.key, identity, loaded, error));
            CHECK(loaded.size() == f.objects.size());
            for (size_t k = 0; k < loaded.size(); ++k) CHECK(loaded[k] == f.objects[k].bytes);
        }
    }
}

// 回归（2026-09-30 故障注入发现）：OBJECT_BATCH 的"对象表声明区域"必须**恰等于**实际载荷长度。
// 旧写入路径连最后一个对象之后也补 8 字节对齐位，于是声明比实际少 1–7 字节；读者
// DecodeObjectBatchPayload 的严格判定会拒绝整批（v4_batch_payload_size），该检查点的对象读不出来。
// 本用例故意用**非 8 对齐**的对象长度复现：修复前必然失败，修复后必须逐字节可读。
static void oddSizedObjectsStayReadable(const fs::path &root) {
    std::string error;
    // 触发点：WriteObject 里 `pendingBytes >= 8MiB 就立刻 FlushObjects`。
    // 让**最后加入的那个对象**恰好触发阈值、且它自身非 8 对齐 —— 旧代码会在它后面补位，
    // 于是"对象表声明的 region"比"实际载荷"少 1–7 字节，读者 DecodeObjectBatchPayload
    // 的严格判定拒绝整批（v4_batch_payload_size），该批对象永远读不出来。
    const auto big = MakeObject(std::string(size_t(8) * 1024 * 1024 - 5, 'a'), 1);   // 8388603
    const auto tail = MakeObject(std::string(5, 'b'), 1);                            // 5 → 合计恰好 8MiB
    const fs::path dataRoot = root / "odd";
    {
        auto store = DiskPrefixV4Store::Open(dataRoot.string(), 1ull << 30, error);
        CHECK(store != nullptr);
        if (!store) return;
        uint64_t sequence = 0;
        CHECK(store->CommitCheckpoint("odd-key", DiskPrefixCache::Digest("odd-identity"),
                                      {big, tail},
                                      "{\"state\":\"" + DiskPrefixCache::Digest("odd-state") + "\"}",
                                      &sequence, error));
        CHECK(sequence > 0);
    }
    {
        auto store = DiskPrefixV4Store::Open(dataRoot.string(), 1ull << 30, error);
        CHECK(store != nullptr);
        if (!store) return;
        std::string identity;
        std::vector<std::string> loaded;
        CHECK(store->Load("odd-key", identity, loaded, error));
        CHECK(static_cast<int>(loaded.size()) == 2);
        if (loaded.size() == 2) {
            CHECK(loaded[0] == big.bytes);
            CHECK(loaded[1] == tail.bytes);
        }
    }
}

// 复现（2026-09-30，纯 CPU）：写失败之后，复用同一共享对象的**后续检查点**还能不能读回。
// 真机现象：一次 EIO 之后，同一请求的 6 个检查点全部 invalid_chunk_reference。
// 这里把结构最小化：第一笔只写共享对象 A（注入让它失败），第二笔复用 A 并新增 B（应成功），
// 重开后 Load(第二笔) 必须能取回 A+B。若取不回 → 复现成功，根因就在这段代码里。
// 用 LD_PRELOAD 注入 + FASTLLM_TEST_ONLY_REPRO=1 可精确控制"第几次写失败"。
static void sharedObjectAfterInjectedFailure(const fs::path &root) {
    std::string error;
    const auto shared = MakeObject(std::string(4096, 'p'), 1);
    const auto extra  = MakeObject(std::string(2048, 'q'), 1);
    const fs::path dataRoot = root / "repro";
    {
        auto store = DiskPrefixV4Store::Open(dataRoot.string(), 1ull << 30, error);
        CHECK(store != nullptr);
        if (!store) return;
        uint64_t sequence = 0;
        const bool first = store->CommitCheckpoint("repro-key-1", DiskPrefixCache::Digest("repro-id"),
                                                   {shared},
                                                   "{\"state\":\"" + DiskPrefixCache::Digest("s1") + "\"}",
                                                   &sequence, error);
        std::fprintf(stderr, "[repro] first_commit=%d error=%s\n", int(first), error.c_str());
        error.clear();
        const bool second = store->CommitCheckpoint("repro-key-2", DiskPrefixCache::Digest("repro-id"),
                                                    {shared, extra},
                                                    "{\"state\":\"" + DiskPrefixCache::Digest("s2") + "\"}",
                                                    &sequence, error);
        std::fprintf(stderr, "[repro] second_commit=%d error=%s\n", int(second), error.c_str());
    }
    {
        auto store = DiskPrefixV4Store::Open(dataRoot.string(), 1ull << 30, error);
        CHECK(store != nullptr);
        if (!store) return;
        std::string identity; std::vector<std::string> loaded;
        const bool ok2 = store->Load("repro-key-2", identity, loaded, error);
        std::fprintf(stderr, "[repro] reopen_load_key2=%d error=%s objects=%zu (期望 2 = A+B)\n",
                     int(ok2), error.c_str(), loaded.size());
        if (ok2) {
            CHECK(loaded.size() == 2);
            if (loaded.size() == 2) { CHECK(loaded[0] == shared.bytes); CHECK(loaded[1] == extra.bytes); }
        }
        std::string id1; std::vector<std::string> l1;
        const bool ok1 = store->Load("repro-key-1", id1, l1, error);
        std::fprintf(stderr, "[repro] reopen_load_key1=%d error=%s objects=%zu (期望 0：它被注入打掉)\n",
                     int(ok1), error.c_str(), l1.size());
    }
}

// 复现（2026-09-30，cache 级）：真机现象是"一次写失败 → 同一请求后续检查点连坐"。
// store 级最小场景重现不出来，这里升到 cache 级（含状态节点/协调器去重）：写 5 笔，
// 前缀共享同一个 base 对象（走对象去重），中间某次写被注入失败，然后重开逐笔读回。
static void cacheLevelCascadeAfterInjectedFailure(const fs::path &root) {
    using Cache = DiskPrefixCache;
    const std::string identity = Cache::Digest("cascade-identity");
    const std::string family = Cache::Digest("cascade-family");
    const fs::path dataRoot = root / "cascade";
    const std::string base(64 * 1024, 'b');
    std::vector<std::string> payloads;
    for (int i = 0; i < 5; ++i) {
        payloads.push_back(base + std::string(size_t(1024) * size_t(i + 1), char('0' + i)));
    }
    std::vector<std::pair<std::string, size_t>> committed;   // key -> payload index
    {
        Cache cache(dataRoot.string(), identity, 1ull << 30, family, Cache::DefaultContainerBytes, 4, true);
        for (size_t i = 0; i < payloads.size(); ++i) {
            const std::string key = Cache::Digest("cascade-key-" + std::to_string(i));   // 必须是合法摘要
            bool ok = false;
            try {
                auto writer = cache.BeginWrite(payloads[i].size());
                auto chunks = writer.StoreBytes(payloads[i].size(), [&](size_t off, char *out, size_t n) {
                    memcpy(out, payloads[i].data() + off, n);
                });
                Cache::Json state = Cache::Json::object{{"kind", "prefix"}, {"length", double(1024 * (i + 1))},
                    {"kv_dtype", "fp8_e4m3"}, {"provenance", "native"},
                    {"prefix", Cache::Digest("cascade-prefix")}, {"chunks", chunks}};
                ok = writer.Commit(key, state);
            } catch (const std::exception &error) {
                std::fprintf(stderr, "[cascade] commit %zu threw: %s\n", i, error.what());
            }
            std::fprintf(stderr, "[cascade] commit %zu = %d\n", i, int(ok));
            if (ok) committed.emplace_back(key, i);
        }
    }
    {
        Cache cache(dataRoot.string(), identity, 1ull << 30, family, Cache::DefaultContainerBytes, 4, true);
        auto reader = cache.BeginRead();
        for (const auto &entry : committed) {
            try {
                const auto loaded = reader.Load(entry.first);
                size_t expected = 0;
                for (const auto &chunk : loaded["chunks"].array_items()) {
                    expected += size_t(chunk["bytes"].number_value());
                }
                std::string got;
                got.reserve(expected);
                reader.ReadBytes(loaded["chunks"], expected, [&](size_t, const char *p, size_t n) {
                    got.append(p, n);
                });
                const bool same = (got == payloads[entry.second]);
                std::fprintf(stderr, "[cascade] reopen %s bytes=%zu/%zu equal=%d\n",
                             entry.first.c_str(), got.size(), payloads[entry.second].size(), int(same));
                CHECK(same);
            } catch (const std::exception &error) {
                std::fprintf(stderr, "[cascade] reopen %s FAILED: %s\n", entry.first.c_str(), error.what());
                CHECK(false);
            }
        }
    }
}

// 复现 P0（2026-09-30）：两笔检查点**共享同一个 >8MiB 分块**时，第二笔的 root 清单会漏掉
// 被去重（已存在）的那个对象 → 重开后 Load(第二笔) 取不全 → 恢复失败（invalid_chunk_reference）。
// 真机表现：一个请求里只有第一个检查点可恢复（所有 restart-hit 的 cached_tokens 恒为 2048）。
static void secondCheckpointSharesFirstChunk(const fs::path &root) {
    using Cache = DiskPrefixCache;
    const std::string identity = Cache::Digest("dedup-identity");
    const std::string family = Cache::Digest("dedup-family");
    const fs::path dataRoot = root / "dedup";
    // 9 MiB：第一块 8 MiB（两笔共享、会被去重）+ 尾部 1 MiB（两笔不同）
    std::string base(9u << 20, 'x');
    std::string first = base;
    std::string second = base + std::string(4096, 'y');
    auto commit = [&](const std::string &keyText, const std::string &payload, double length) {
        Cache cache(dataRoot.string(), identity, 1ull << 30, family, Cache::DefaultContainerBytes, 4, true);
        auto writer = cache.BeginWrite(payload.size());
        auto chunks = writer.StoreBytes(payload.size(), [&](size_t off, char *out, size_t n) {
            memcpy(out, payload.data() + off, n);
        });
        Cache::Json state = Cache::Json::object{{"kind", "prefix"}, {"length", length},
            {"kv_dtype", "fp8_e4m3"}, {"provenance", "native"},
            {"prefix", Cache::Digest("dedup-prefix")}, {"chunks", chunks}};
        const std::string key = Cache::Digest(keyText);
        std::fprintf(stderr, "[dedup] commit %s chunks=%zu ok=%d\n", keyText.c_str(), chunks.size(),
                     int(writer.Commit(key, state)));
        return key;
    };
    const std::string key1 = commit("dedup-key-1", first, 2048);
    const std::string key2 = commit("dedup-key-2", second, 4096);   // 与第一笔共享第一块 → 去重
    {
        Cache cache(dataRoot.string(), identity, 1ull << 30, family, Cache::DefaultContainerBytes, 4, true);
        auto reader = cache.BeginRead();
        for (const auto &pair : std::vector<std::pair<std::string,std::string>>{{key1,first},{key2,second}}) {
            try {
                const auto loaded = reader.Load(pair.first);
                size_t expected = 0;
                for (const auto &chunk : loaded["chunks"].array_items()) expected += size_t(chunk["bytes"].number_value());
                std::string got; got.reserve(expected);
                reader.ReadBytes(loaded["chunks"], expected, [&](size_t, const char *d, size_t n) { got.append(d, n); });
                std::fprintf(stderr, "[dedup] reopen %s bytes=%zu/%zu equal=%d\n",
                             pair.first.substr(0,12).c_str(), got.size(), pair.second.size(), int(got == pair.second));
                CHECK(got == pair.second);
            } catch (const std::exception &error) {
                std::fprintf(stderr, "[dedup] reopen %s FAILED: %s\n", pair.first.substr(0,12).c_str(), error.what());
                CHECK(false);
            }
        }
    }
}

// P0 修复回归（2026-09-30）：root 清单必须登记"只引用"（已在库、本次不重写字节）的对象。
// 修复前：清单只含本次新写对象 → 长检查点重开后取不回全部对象 → invalid_chunk_reference。
static void referenceOnlyObjectsAppearInListing(const fs::path &root) {
    std::string error;
    const auto first  = MakeObject(std::string(4096, 'p'), 1);
    const auto second = MakeObject(std::string(2048, 'q'), 3);
    const auto third  = MakeObject(std::string(1024, 'r'), 1);
    const fs::path dataRoot = root / "reflist";
    {
        auto store = DiskPrefixV4Store::Open(dataRoot.string(), 1ull << 30, error);
        CHECK(store != nullptr);
        if (!store) return;
        uint64_t sequence = 0;
        CHECK(store->CommitCheckpoint("ref-key-1", DiskPrefixCache::Digest("ref-id"),
                                      {first, second},
                                      "{\"state\":\"" + DiskPrefixCache::Digest("ref-s1") + "\"}",
                                      &sequence, error));
        DiskPrefixV4Store::Object refFirst;
        refFirst.hash = first.hash; refFirst.kind = first.kind; refFirst.bytesSize = first.bytes.size();
        DiskPrefixV4Store::Object refSecond;
        refSecond.hash = second.hash; refSecond.kind = second.kind; refSecond.bytesSize = second.bytes.size();
        CHECK(store->CommitCheckpoint("ref-key-2", DiskPrefixCache::Digest("ref-id"),
                                      {third, refFirst, refSecond},
                                      "{\"state\":\"" + DiskPrefixCache::Digest("ref-s2") + "\"}",
                                      &sequence, error));
    }
    {
        auto store = DiskPrefixV4Store::Open(dataRoot.string(), 1ull << 30, error);
        CHECK(store != nullptr);
        if (!store) return;
        std::string identity;
        std::vector<std::string> loaded;
        CHECK(store->Load("ref-key-2", identity, loaded, error));
        CHECK(static_cast<int>(loaded.size()) == 3);
        bool hasFirst = false, hasSecond = false, hasThird = false;
        for (const auto &bytes : loaded) {
            if (bytes == first.bytes) hasFirst = true;
            if (bytes == second.bytes) hasSecond = true;
            if (bytes == third.bytes) hasThird = true;
        }
        CHECK(hasFirst && hasSecond && hasThird);   // 只引用对象也必须能被取回
    }
    {   // 引用一个**不存在**的对象 → 必须拒绝，绝不登记不存在的对象
        auto store = DiskPrefixV4Store::Open((root / "reflist-bad").string(), 1ull << 30, error);
        CHECK(store != nullptr);
        if (!store) return;
        DiskPrefixV4Store::Object ghost;
        ghost.hash = DiskPrefixCache::Digest("ghost-object"); ghost.kind = 1; ghost.bytesSize = 4096;
        uint64_t sequence = 0;
        CHECK(!store->CommitCheckpoint("ref-bad", DiskPrefixCache::Digest("ref-id"), {ghost},
                                       "{\"state\":\"" + DiskPrefixCache::Digest("ref-s3") + "\"}",
                                       &sequence, error));
        CHECK(error == "v4_object_missing");
    }
}

// §17.1 持久性：v4 提交协议的**记录级**逐点注入（P1 缺口）。
// 做法：子进程在指定注入点 _exit(87)（FaultPoint 命中即退），父进程重开后核对语义：
//   - durable=false 的点（数据未同步 / PREPARE 已同步但没有 COMMIT）：检查点必须
//     **完全不发布**——不许出现"半可见"或"清单指向不存在的对象"；
//   - durable=true 的点（COMMIT 已同步、投影(SQLite)未提交，或已入索引但 ack 丢失）：
//     重开必须能幂等重放出来（§17.1"COMMIT synced但SQL未完成可幂等重放"）；
//   - 两种情况都必须满足：早先已提交的检查点仍可读（不许连坐），且恢复后还能继续提交。
struct V4FailpointCase {
    const char *point;
    bool durable;
};

static void v4FailpointOne(const fs::path &parent, const V4FailpointCase &item) {
    std::string error;
    const fs::path root = parent / item.point;
    const std::string identity = DiskPrefixCache::Digest("fp-identity");
    const std::string key = DiskPrefixCache::Digest("fp-key");
    const std::string earlierKey = DiskPrefixCache::Digest("fp-key-earlier");
    const std::string descriptor = "{\"state\":\"" + DiskPrefixCache::Digest("fp-state") + "\"}";
    const auto object = MakeObject(std::string(4096, 'f'), 1);
    const auto earlier = MakeObject(std::string(2048, 'e'), 1);
    {
        auto store = DiskPrefixV4Store::Open(root.string(), 1ull << 30, error);
        CHECK(store != nullptr);
        if (!store) return;
        uint64_t sequence = 0;
        CHECK(store->CommitCheckpoint(earlierKey, identity, {earlier},
                                      "{\"state\":\"" + DiskPrefixCache::Digest("fp-early") + "\"}",
                                      &sequence, error));
    }
    const pid_t child = fork();
    CHECK(child >= 0);
    if (child == 0) {
        setenv("FASTLLM_DISK_CACHE_FAILPOINT", item.point, 1);
        try {
            auto store = DiskPrefixV4Store::Open(root.string(), 1ull << 30, error);
            if (!store) _exit(89);
            uint64_t sequence = 0;
            store->CommitCheckpoint(key, identity, {object}, descriptor, &sequence, error);
            _exit(88);                     // 没命中注入点 → 用例无效，父进程判失败
        } catch (...) { _exit(89); }
    }
    int status = 0;
    CHECK(waitpid(child, &status, 0) == child);
    CHECK(WIFEXITED(status) && WEXITSTATUS(status) == 87);
    auto store = DiskPrefixV4Store::Open(root.string(), 1ull << 30, error);
    CHECK(store != nullptr);
    if (!store) return;
    std::string identityOut;
    std::vector<std::string> loaded;
    bool visible = store->Load(key, identityOut, loaded, error);
    // §17.1"COMMIT synced但SQL未完成可幂等重放"：先看"打开即恢复"，再试显式重建。
    // 两个入口分别报告，只有"两条路都失败"才算真丢失——不能把"需要显式重建"误报成"恢复失败"。
    bool visibleAfterRebuild = visible;
    if (!visible && item.durable) {
        std::string rebuildError;
        const bool rebuilt = store->RebuildIndex(rebuildError);
        if (rebuilt) {
            std::string retryError;
            visibleAfterRebuild = store->Load(key, identityOut, loaded, retryError);
        } else if (!rebuildError.empty()) {
            error = rebuildError;
        }
    }
    std::fprintf(stderr, "[failpoint] %-24s durable=%d visible_on_open=%d visible_after_rebuild=%d error=%s\n",
                 item.point, int(item.durable), int(visible), int(visibleAfterRebuild), error.c_str());
    if (item.durable) {
        CHECK(visibleAfterRebuild);   // 只要"打开或重建"有一条路能恢复，就算可幂等重放
        if (visibleAfterRebuild) { CHECK(loaded.size() == 1); CHECK(loaded.size() == 1 && loaded[0] == object.bytes); }
        // 恢复对象还不够：模型按 Checkpoints() 获取 descriptor，COMMIT 同步后
        // 崩溃必须同时恢复正确 descriptor，不能出现 roots live / checkpoints 空。
        bool descriptorFound = false;
        for (const auto &row : store->Checkpoints()) {
            if (row.key == key && row.identity == identity) {
                descriptorFound = row.metadata == descriptor;
            }
        }
        CHECK(descriptorFound);
    } else {
        CHECK(!visible);
    }
    // 连坐检查：注入前已提交的那笔必须仍然可读。
    std::string earlierIdentity;
    std::vector<std::string> earlierLoaded;
    std::string earlierError;
    CHECK(store->Load(earlierKey, earlierIdentity, earlierLoaded, earlierError));
    // 恢复后仍能继续提交。
    uint64_t sequence = 0;
    std::string afterError;
    CHECK(store->CommitCheckpoint(DiskPrefixCache::Digest("fp-key-after"), identity,
                                  {MakeObject(std::string(3072, 'g'), 1)},
                                  "{\"state\":\"" + DiskPrefixCache::Digest("fp-after") + "\"}",
                                  &sequence, afterError));
}

static void v4FailpointsRecoverWithoutPhantoms(const fs::path &root) {
    const V4FailpointCase cases[] = {
        {"v4_data_write_before", false},
        {"v4_data_synced", false},
        {"v4_prepare_before", false},
        {"v4_prepare_after", false},
        {"v4_commit_before", false},
        {"v4_commit_after", true},
        {"v4_sqlite_commit_before", true},
        {"v4_sqlite_commit_after", true},
        {"v4_ack_before", true},
    };
    for (const auto &item : cases) v4FailpointOne(root, item);
}

// §17.1：METADATA 失败须发生在最终 COMMIT 之前；不发布新 root，也不破坏
// 旧检查点。重建后必须保持同一语义，而非只让脚本本身返回成功。
static void metadataFailureDoesNotPublishRoot(const fs::path &root) {
    std::string error;
    const std::string identity = DiskPrefixCache::Digest("metadata-failure-identity");
    const auto object = MakeObject(std::string(2048, 'm'), 1);
    auto store = DiskPrefixV4Store::Open(root.string(), 1ull << 30, error);
    CHECK(store != nullptr);
    if (!store) return;
    uint64_t sequence = 0;
    setenv("FASTLLM_TEST_FAIL_RECORD_TYPE", "metadata", 1);
    const bool ok = store->CommitCheckpoint("metadata-failure-key", identity, {object},
                                           "{\"state\":\"" + DiskPrefixCache::Digest("metadata-failure-state") + "\"}",
                                           &sequence, error);
    unsetenv("FASTLLM_TEST_FAIL_RECORD_TYPE");
    CHECK(!ok);
    CHECK(error == "v4_control_test_injected");
    std::string loadedIdentity;
    std::vector<std::string> loaded;
    CHECK(!store->Load("metadata-failure-key", loadedIdentity, loaded, error));
    CHECK(error == "v4_root_missing");
    CHECK(store->Checkpoints().empty());
    store.reset();

    auto reopened = DiskPrefixV4Store::Open(root.string(), 1ull << 30, error);
    CHECK(reopened != nullptr);
    if (!reopened) return;
    CHECK(!reopened->Load("metadata-failure-key", loadedIdentity, loaded, error));
    CHECK(error == "v4_root_missing");
    CHECK(reopened->Checkpoints().empty());
    CHECK(reopened->RebuildIndex(error));
    CHECK(!reopened->Load("metadata-failure-key", loadedIdentity, loaded, error));
    CHECK(reopened->Checkpoints().empty());
}

// §17.1 撕裂尾恢复。**2026-10-02 起产品语义已改变**（src/utils/disk_prefix_cache.cpp
// 的 RebuildIndexBareLocked，S1-1 修复，commit e7c9a6ad）：
//   · 旧语义（本用例修复前的断言）：识别到未完成尾部后**永久阻止追加**——Commit 与 Compact
//     双双以 v4_control_uncommitted_tail 拒绝 ⇒ 一次掉电该 root 永久只读、SSD 缓存报废；
//   · 新语义（业界 LevelDB log_format / SQLite WAL / RocksDB 恢复同做法）：把 control.log
//     **截断到最后一个完整记录的末尾**后继续写。ScanControlLog 已保证残尾不含任何已 COMMIT
//     的根，故截断不丢任何已发布数据。
// 函数名保留 uncommittedTailBlocksAppend 只为稳定既有挂载点（CLOSEOUT 网关 + 全量列表），
// 断言已整体改写为"截断自愈后可继续追加"。
static void uncommittedTailBlocksAppend(const fs::path &root) {
    std::string error;
    const std::string identity = DiskPrefixCache::Digest("tail-block-identity");
    const auto object = MakeObject(std::string(1024, 't'), 1);
    {
        auto store = DiskPrefixV4Store::Open(root.string(), 1ull << 30, error);
        CHECK(store != nullptr);
        if (!store) return;
        uint64_t sequence = 0;
        CHECK(store->CommitCheckpoint("tail-good", identity, {object},
                                      "{\"state\":\"" + DiskPrefixCache::Digest("tail-state") + "\"}",
                                      &sequence, error));
    }
    const fs::path log = fs::path(root) / "v4" / "control.log";
    // 追加残尾前的"最后一个完整记录末尾"：自愈必须精确截断到这里。
    const uint64_t committedBytes = uint64_t(fs::file_size(log));
    CHECK(committedBytes > 0);
    using namespace fastllm::prefix_v4;
    MetadataRecord record;
    record.sequence = 100;
    record.key = "kv:unfinished";
    record.value = std::string(1024, 'x');
    const auto payload = EncodeMetadata(record);
    RecordHeader header;
    header.type = kRecordMetadata;
    header.coverageMode = kCoverageFullRecord;
    header.sequence = record.sequence;
    header.payloadBytes = payload.size();
    header.physicalBytes = AlignUp(kRecordHeaderBytes + payload.size(), error);
    header.digest = RecordDigest(kRecordMetadata, std::string(payload.data(), payload.size()));
    const auto headerBytes = EncodeRecordHeader(header);
    std::string tail(headerBytes.data(), headerBytes.size());
    tail.append(payload.data(), 200 - tail.size());
    {
        std::ofstream out(log, std::ios::binary | std::ios::app);
        out.write(tail.data(), tail.size());
    }
    CHECK(uint64_t(fs::file_size(log)) == committedBytes + 200);
    auto reopened = DiskPrefixV4Store::Open(root.string(), 1ull << 30, error);
    CHECK(reopened != nullptr);
    if (!reopened) return;
    // ① 自愈动作：残尾被截断到最后一条完整记录末尾，分类计数如实记为 UncommittedTail。
    CHECK(uint64_t(fs::file_size(log)) == committedBytes);
    CHECK(ReadAll(log).size() == committedBytes);
    const std::string profile = reopened->Profile();
    CHECK(profile.find("\"rebuild_uncommitted_tail\": 1") != std::string::npos);
    // ② 截断前的已提交数据必须逐字节可读回（截断没有丢已发布数据）。
    std::string loadedIdentity;
    std::vector<std::string> loaded;
    CHECK(reopened->Load("tail-good", loadedIdentity, loaded, error));
    CHECK(loaded.size() == 1 && loaded[0] == object.bytes);
    // ③ append_blocked 已清除 ⇒ 必须能继续追加（旧语义在这里恒为 v4_control_uncommitted_tail）。
    uint64_t sequence = 0;
    error.clear();
    const bool appended = reopened->CommitCheckpoint(
        "tail-new", identity, {object},
        "{\"state\":\"" + DiskPrefixCache::Digest("tail-new-state") + "\"}", &sequence, error);
    if (!appended) std::cerr << "uncommitted-tail append after heal: " << error << "\n";
    CHECK(appended);
    CHECK(sequence > 0);
    CHECK(error.empty());
    CHECK(uint64_t(fs::file_size(log)) > committedBytes);   // 确实在截断点上继续写了
    CHECK(reopened->LiveCheckpoints() == 2);
    // ④ 自愈后显式重建仍成功，且此刻日志已是完整记录集、不再被改写。
    const uint64_t afterAppendBytes = uint64_t(fs::file_size(log));
    error.clear();
    CHECK(reopened->RebuildIndex(error));
    CHECK(uint64_t(fs::file_size(log)) == afterAppendBytes);
    CHECK(reopened->Load("tail-new", loadedIdentity, loaded, error));
    CHECK(loaded.size() == 1 && loaded[0] == object.bytes);
    // ⑤ 再重开一次：自愈是持久的（不是一次性的），两笔都可读回且还能继续追加。
    reopened.reset();
    reopened = DiskPrefixV4Store::Open(root.string(), 1ull << 30, error);
    CHECK(reopened != nullptr);
    if (!reopened) return;
    CHECK(reopened->Load("tail-good", loadedIdentity, loaded, error));
    CHECK(loaded.size() == 1 && loaded[0] == object.bytes);
    CHECK(reopened->Load("tail-new", loadedIdentity, loaded, error));
    CHECK(loaded.size() == 1 && loaded[0] == object.bytes);
    uint64_t lastSequence = 0;
    error.clear();
    CHECK(reopened->CommitCheckpoint("tail-new-again", identity, {object},
                                     "{\"state\":\"" + DiskPrefixCache::Digest("tail-new-state") + "\"}",
                                     &lastSequence, error));
    CHECK(lastSequence > 0);
    CHECK(reopened->Load("tail-new-again", loadedIdentity, loaded, error));
    CHECK(loaded.size() == 1 && loaded[0] == object.bytes);
    CHECK(reopened->LiveCheckpoints() == 3);   // tail-good + tail-new + tail-new-again（三个不同 key）
}

// §17.1（P2 收口，2026-09-30）：自检必须能抓到"root 清单漏登记状态引用的对象"。
// 历史缺陷（清单只登记本次新写对象 → 重开只命中 2048）正是靠旧自检"只看 Load 布尔值"溜过去的，
// 所以这里既验正例（健康的必须 missing=0），也验反例（引用了不在清单里的对象必须被指名）。
static void selfCheckManifestDetectsMissingEntries(const fs::path &root) {
    const std::string identity = DiskPrefixCache::Digest("selfcheck-identity");
    const std::string prefix = DiskPrefixCache::Digest("selfcheck-prefix");
    std::string error;
    const auto payload = MakeObject(std::string(4096, 'm'), fastllm::prefix_v4::kObjectData);
    const std::string stateText =
        "{\"kv\":[{\"sha256\":\"" + payload.hash + "\",\"bytes\":" +
        std::to_string(payload.bytes.size()) + "}]}";
    const auto stateObject = MakeObject(stateText, fastllm::prefix_v4::kObjectStateNode);
    const std::string descriptor =
        "{\"family\":\"" + identity + "\",\"kind\":\"prefix\",\"length\":2048,\"dtype\":\"fp8\","
        "\"provenance\":\"native\",\"prefix\":\"" + prefix + "\",\"created\":1,\"state\":\"" +
        stateObject.hash + "\"}";
    // 正例：状态对象 + 它引用的 payload 都在清单里 → 缺失必须是 0
    {
        auto store = DiskPrefixV4Store::Open((root / "healthy").string(), 1ull << 30, error);
        CHECK(store != nullptr);
        if (!store) return;
        uint64_t sequence = 0;
        CHECK(store->CommitCheckpoint("selfcheck-healthy", identity, {payload, stateObject},
                                      descriptor, &sequence, error));
    }
    {
        auto store = DiskPrefixV4Store::Open((root / "healthy").string(), 1ull << 30, error);
        CHECK(store != nullptr);
        if (!store) return;
        std::string details;
        const size_t missing = store->SelfCheckManifest(details);
        std::fprintf(stderr, "[selfcheck] healthy missing=%zu details=%s\n", missing, details.c_str());
        CHECK(missing == 0);
    }
    // 反例：故意只提交状态对象、不提交它引用的 payload → 必须报 1 条缺失并指名
    {
        auto store = DiskPrefixV4Store::Open((root / "broken").string(), 1ull << 30, error);
        CHECK(store != nullptr);
        if (!store) return;
        uint64_t sequence = 0;
        CHECK(store->CommitCheckpoint("selfcheck-broken", identity, {stateObject},
                                      descriptor, &sequence, error));
    }
    {
        auto store = DiskPrefixV4Store::Open((root / "broken").string(), 1ull << 30, error);
        CHECK(store != nullptr);
        if (!store) return;
        std::string details;
        const size_t missing = store->SelfCheckManifest(details);
        std::fprintf(stderr, "[selfcheck] broken missing=%zu details=%s\n", missing, details.c_str());
        CHECK(missing == 1);
        CHECK(details.find("missing=1") != std::string::npos);
    }
}

// §17.1 B7：索引数据库（SQLite 投影）**被删除或被损坏**之后，程序必须能**照控制
// 日志重建**出索引，且数据一条不丢。语义边界（fail-closed + 照日志重建）：
//   · catalog.sqlite3 只是"投影"，唯一权威是 v4/control.log；
//   · 投影**缺失** → 直接照日志重建（情形 A）；
//   · 投影**损坏** → 不得带着可疑投影继续服务（fail-closed），但同样必须把它当作
//     "可丢弃的投影"照日志重建，而不是把 SQLITE_NOTADB 直接升级成"整个缓存打不开"（情形 B）。
// 本用例把两种情形都写成**明确断言**：如果产品做不到，用例就应当失败。
static void sqliteCatalogLossRebuildsFromLog(const fs::path &root) {
    std::string error;
    const std::string identity = DiskPrefixCache::Digest("b7-identity");
    // 3 个检查点，key/内容都不同：任意一个读不回或字节变了都算"丢数据"。
    const auto first = MakeObject(std::string(4096, 'a'), 1);
    const auto second = MakeObject(std::string(4096, 'b'), 1);
    const auto third = MakeObject(std::string(4096, 'c'), 1);
    const std::vector<std::pair<std::string, DiskPrefixV4Store::Object>> expected = {
        {"b7-1", first}, {"b7-2", second}, {"b7-3", third},
    };
    const uint64_t expectedBytes = first.bytes.size() + second.bytes.size() + third.bytes.size();

    // 准备：同一个 identity 下提交 3 个检查点。
    {
        auto store = DiskPrefixV4Store::Open(root.string(), 1ull << 30, error);
        CHECK(store != nullptr);
        if (!store) { std::cerr << "b7 prepare open: " << error << "\n"; return; }
        for (const auto &item : expected) {
            uint64_t sequence = 0;
            CHECK(store->Commit(item.first, identity, {item.second}, &sequence, error));
        }
        CHECK(store->LiveCheckpoints() == 3);
        CHECK(store->LiveBytes() == expectedBytes);
    }   // store 析构 = 关闭；此后才允许破坏索引库文件

    const fs::path catalog = fs::path(root) / "v4" / "catalog.sqlite3";
    CHECK(fs::exists(catalog));

    // 重开后统一校验：索引确实可从控制日志重建，且数据逐字节一致、记账口径正确。
    // 情形 A/B 都走这一段，确保两条路径的期望完全相同（B7 要求"一条不丢"）。
    auto verifyRebuilt = [&](const char *stage) {
        error.clear();
        auto store = DiskPrefixV4Store::Open(root.string(), 1ull << 30, error);
        CHECK(store != nullptr);   // 核心断言：删/坏索引都不得让 Open 失败
        if (!store) {
            std::cerr << "b7 " << stage << " reopen failed: " << error << "\n";
            return;
        }
        CHECK(store->LiveCheckpoints() == 3);
        for (const auto &item : expected) {
            std::string loadedIdentity;
            std::vector<std::string> loaded;
            const bool ok = store->Load(item.first, loadedIdentity, loaded, error);
            CHECK(ok);
            CHECK(loadedIdentity == identity);
            CHECK(loaded.size() == 1 && loaded[0] == item.second.bytes);
        }
        // 2026-10-01 记账修复：重建后 roots.bytes 必须是**真实占用**（旧实现写死 0）。
        // 3 个对象各 4096 字节、互不相同 → LiveBytes() 必须恰好等于 3×4096。
        CHECK(store->LiveBytes() > 0);
        CHECK(store->LiveBytes() == expectedBytes);
    };

    // 情形 A —— 索引库被删除（连同可能存在的 -wal/-shm）。缺投影必须照日志重建。
    {
        std::error_code ignored;
        fs::remove(catalog, ignored);
        fs::remove(fs::path(catalog.string() + "-wal"), ignored);
        fs::remove(fs::path(catalog.string() + "-shm"), ignored);
    }
    CHECK(!fs::exists(catalog));
    verifyRebuilt("catalog-deleted");

    // 情形 B —— 索引库被损坏：清空后覆盖 4096 字节垃圾（0x5A，不是合法 SQLite 头）。
    // §17.1 B7 要求：Open 仍须成功并**照控制日志重建**，3 个检查点全部读回。
    // 明确断言（不迁就实现）：若这里失败，说明实现把 SQLITE_NOTADB 直接当致命错误
    // （Database 构造/PRAGMA 抛异常 → Open 的 catch 只返回 nullptr），而不是把 catalog
    // 当可丢弃投影重建 —— 这是产品缺陷，不是用例过严。
    {
        std::ofstream out(catalog, std::ios::binary | std::ios::trunc);
        const std::string garbage(4096, '\x5A');
        out.write(garbage.data(), garbage.size());
    }
    CHECK(fs::file_size(catalog) == 4096);
    verifyRebuilt("catalog-corrupt");
}

// §保最新（2026-10-01 用户裁定）：CancelOldestPending 只取消"最老的、尚未开工的"已受理未持久化
// 作业——归还 InFlightBytes 额度、唤醒等待方（该笔结果槽置 v4_cancelled_oldest）、绝不删除任何已
// 持久化数据；流水线里没有可取消的队首时必须 fail-closed 报 v4_no_cancellable_pending。
// 本用例用 SubmitStaged（只受理、不等待落盘）堆出"已受理未持久化"，再走"取消 / 无牺牲者 / 取消后继续"。
static void cancelOldestPendingFreesBudget(const fs::path &root) {
    std::string error;
    const fs::path dataRoot = root / "cancel-oldest";
    const std::string identity = DiskPrefixCache::Digest("cancel-identity");
    const std::string family = DiskPrefixCache::Digest("cancel-family");
    // 三笔互不相同的暂存载荷：取消之外的两笔必须能 Load 回来逐字节比对。
    const std::string payloads[3] = {std::string(1024, '1'), std::string(2048, '2'),
                                     std::string(4096, '3')};
    const std::string keys[3] = {DiskPrefixCache::Digest("cancel-key-0"),
                                 DiskPrefixCache::Digest("cancel-key-1"),
                                 DiskPrefixCache::Digest("cancel-key-2")};
    auto stateOf = [&](int index) {
        return DiskPrefixCache::Json::object{
            {"kind", "prefix"},
            {"family_identity", family},
            {"length", double(64 * (index + 1))},
            {"prefix", DiskPrefixCache::Digest("cancel-prefix-" + std::to_string(index))}};
    };
    auto stagedOf = [&](int index) {
        std::vector<std::pair<std::string, std::string>> staged;
        staged.emplace_back(DiskPrefixCache::Digest(payloads[index]), payloads[index]);
        return staged;
    };
    {
        auto store = DiskPrefixV4Store::Open(dataRoot.string(), 1ull << 30, error);
        CHECK(store != nullptr);
        if (!store) return;

        // ① 连续受理 3 笔、刻意不 Reap：FIFO 里必须留着"已受理未持久化"的额度。
        //    注意 FIFO 有深度上限（impl 的 kPipelineDepth=2）：第 3 笔会先等队首收尾腾槽位再入队，
        //    所以"连续受理 3 笔"不等于"3 笔同时在途"；只要 before > 0 即满足本用例前提。
        for (int i = 0; i < 3; ++i) {
            CHECK(store->SubmitStaged(keys[i], identity, family, stateOf(i), false, stagedOf(i),
                                      error));
        }
        const uint64_t before = store->InFlightBytes();
        CHECK(before > 0);   // 已受理未持久化的字节必须记在账上

        // ② 取消最老的一笔：返回 true、释放量 > 0、在途字节同步下降（同口径归还）。
        //    该窗口内没有别的提交/收尾线程会改 pipelineHeldBytes，故等式必须严格成立。
        uint64_t freed = 0;
        error.clear();
        const bool cancelled = store->CancelOldestPending(&freed, error);
        CHECK(cancelled);
        CHECK(freed > 0);
        const uint64_t after = store->InFlightBytes();
        CHECK(after == before - freed);

        // ③ 被取消那一笔的等待方必须被唤醒并拿到 v4_cancelled_oldest（不许挂死、不许静默）。
        //    公开读侧路径只有 ReapCheckpoint（读侧收尾 = 按受理顺序排空 FIFO 并上报第一个错误）。
        error.clear();
        const bool drained = store->ReapCheckpoint(nullptr, error);
        CHECK(!drained);
        CHECK(error == "v4_cancelled_oldest");

        // ④ 契约断言（**不假设"被取消的必然是 keys[0]"**）：FIFO 深度上限是 2，第 3 笔提交会被
        //    背压挡住、等队首完成——所以最老那笔在调用取消之前**已经持久化**，取消命中的是 FIFO
        //    里最老的**尚未投盘**那一笔。这里断言真正要保证的不变量：
        //      · **最新那笔必须被持久化**（"保最新"的核心）；
        //      · 恰好一笔被取消且**绝不可读**（取消只归还额度，不等于落盘成功）；
        //      · LiveCheckpoints 与实际可读条数一致（账目自洽）。
        {
            std::string identityOut;
            std::vector<std::string> loaded;
            error.clear();
            CHECK(store->Load(keys[2], identityOut, loaded, error));
            CHECK(identityOut == identity);
            CHECK(!loaded.empty() && loaded[0] == payloads[2]);
            int readable = 0, missing = 0;
            for (int i = 0; i < 3; ++i) {
                std::string outIdentity;
                std::vector<std::string> bytes;
                error.clear();
                if (store->Load(keys[i], outIdentity, bytes, error)) ++readable; else ++missing;
            }
            CHECK(missing == 1);
            CHECK(readable == static_cast<int>(store->LiveCheckpoints()));
        }

        // ⑤ 无牺牲者：这段读侧收尾已把流水线排空，再取消必须 fail-closed 且不回填释放量。
        uint64_t none = 12345;
        error.clear();
        CHECK(!store->CancelOldestPending(&none, error));
        CHECK(error == "v4_no_cancellable_pending");
        CHECK(none == 0);

        // ⑥ 取消后仍可继续：新提交必须被受理、最终可 Load；LiveCheckpoints 与实际可读条数一致。
        const std::string extraKey = DiskPrefixCache::Digest("cancel-key-extra");
        const std::string extraPayload = std::string(8192, 'z');
        std::vector<std::pair<std::string, std::string>> extraStaged;
        extraStaged.emplace_back(DiskPrefixCache::Digest(extraPayload), extraPayload);
        error.clear();
        CHECK(store->SubmitStaged(extraKey, identity, family, stateOf(3), false,
                                  std::move(extraStaged), error));
        error.clear();
        CHECK(store->ReapCheckpoint(nullptr, error));
        {
            std::string identityOut;
            std::vector<std::string> loaded;
            error.clear();
            CHECK(store->Load(extraKey, identityOut, loaded, error));
            bool exact = false;
            for (const auto &bytes : loaded) exact = exact || (bytes == extraPayload);
            CHECK(exact);
        }
        const std::string allKeys[4] = {keys[0], keys[1], keys[2], extraKey};
        uint64_t loadable = 0;
        for (const auto &key : allKeys) {
            std::string identityOut;
            std::vector<std::string> loaded;
            std::string loadError;
            if (store->Load(key, identityOut, loaded, loadError)) ++loadable;
        }
        CHECK(store->LiveCheckpoints() == loadable);
    }
}


// 2026-10-01 第二批收尾：**真·两个 OS 进程**争用同一 root（此前只有同进程双实例）。
// 父进程持有 store 并提交 3 笔；通过 /proc/self/exe 再起一个自身进程（环境变量 FASTLLM_TEST_CHILD_APPEND
// 指定同一 root）提交另外 3 笔；父进程再提交 1 笔；最后关闭重开，断言 7 笔全在、RebuildIndex 成功
// （序号若重复会失败），证明 flock 与序号协调在跨进程下成立。
static void twoProcessesShareRoot(const fs::path &root) {
    std::string error;
    const std::string identity = DiskPrefixCache::Digest("mp-identity");
    auto parent = DiskPrefixV4Store::Open(root.string(), 1ull << 30, error);
    CHECK(parent != nullptr);
    if (!parent) { std::cerr << "mp parent open: " << error << "\n"; return; }
    for (int i = 0; i < 3; ++i) {
        const auto object = MakeObject(std::string(size_t(2048 + i), char('p' + i)), 1);
        CHECK(parent->Commit("mp-parent-" + std::to_string(i), identity, {object}, nullptr, error));
    }
    char exe[4096];
    const ssize_t pathLength = readlink("/proc/self/exe", exe, sizeof(exe) - 1);
    CHECK(pathLength > 0);
    if (pathLength > 0) {
        exe[pathLength] = '\0';
        const std::string command = std::string("FASTLLM_TEST_CHILD_APPEND='") + root.string() +
                                    "' '" + exe + "' >/dev/null 2>&1";
        CHECK(std::system(command.c_str()) == 0);
    }
    {
        const auto object = MakeObject(std::string(2048, 'z'), 1);
        CHECK(parent->Commit("mp-parent-last", identity, {object}, nullptr, error));
    }
    CHECK(parent->LiveCheckpoints() == 7);
    parent.reset();
    auto reopened = DiskPrefixV4Store::Open(root.string(), 1ull << 30, error);
    CHECK(reopened != nullptr);
    if (reopened) {
        CHECK(reopened->LiveCheckpoints() == 7);
        for (int i = 0; i < 3; ++i) {
            std::string loadedIdentity;
            std::vector<std::string> loaded;
            error.clear();
            CHECK(reopened->Load("mp-child-" + std::to_string(i), loadedIdentity, loaded, error));
        }
        error.clear();
        CHECK(reopened->RebuildIndex(error));      // 跨进程序号若重复 → 这里会失败
        CHECK(reopened->LiveCheckpoints() == 7);
    }
}


// ============================================================================
// P0 守卫四连（2026-10-02，纯 CPU、无 GPU、无模型）。对应审计确认的四个写路径 P0：
//   ① 撕裂尾截断自愈；② 写入侧对称校验（发布即可读回）；③ 非阻塞收尾；④ 背压双扣守卫。
// 全部只使用本文件既有的公开 API（DiskPrefixV4Store / DiskPrefixCache::Digest / MakeObject）
// 与既有夹具习惯，不引入任何新接口。
// ============================================================================

// ① 撕裂尾截断自愈（对照 src/utils/disk_prefix_cache.cpp:3674-3701 的 S1-1 修复）。
// 构造"control.log 末尾只有一个半个记录头"的掉电残尾，然后重开：
//   · Open 必须成功；残尾必须被截断到最后一个完整记录末尾（日志必须变短）；
//   · append_blocked 必须被清除 —— 修复前该 root 会被 v4_control_uncommitted_tail 永久拒写；
//   · 早先提交的检查点必须仍可读回；随后**再提交一笔必须成功**；再重开后账目一致。
static void tornTailSelfHealsOnReopen(const fs::path &root) {
    std::string error;
    const std::string identity = DiskPrefixCache::Digest("heal-identity");
    const auto first = MakeObject(std::string(2048, 'h'), 1);
    {
        auto store = DiskPrefixV4Store::Open(root.string(), 1ull << 30, error);
        CHECK(store != nullptr);
        if (!store) { std::cerr << "heal open: " << error << "\n"; return; }
        uint64_t sequence = 0;
        CHECK(store->CommitCheckpoint("heal-good", identity, {first},
                                      "{\"state\":\"" + DiskPrefixCache::Digest("heal-state-1") + "\"}",
                                      &sequence, error));
        CHECK(sequence > 0);
    }
    const fs::path log = fs::path(root) / "v4" / "control.log";
    const uint64_t committedBytes = uint64_t(fs::file_size(log));
    CHECK(committedBytes > 0);
    // 残尾：一个"自称还有 1KiB 载荷"的合法记录头 + 72 字节载荷（远小于 physicalBytes）。
    // 构造手法与既有 uncommittedTailBlocksAppend（本文件 1749-1764 行）逐字段一致，
    // 保证 ScanControlLog 判为 UncommittedTail（disk_prefix_format_v4.cpp:648）。
    {
        using namespace fastllm::prefix_v4;
        MetadataRecord record;
        record.sequence = 100;
        record.key = "kv:torn-tail";
        record.value = std::string(1024, 'x');
        const auto payload = EncodeMetadata(record);
        RecordHeader header;
        header.type = kRecordMetadata;
        header.coverageMode = kCoverageFullRecord;
        header.sequence = record.sequence;
        header.payloadBytes = payload.size();
        header.physicalBytes = AlignUp(kRecordHeaderBytes + payload.size(), error);
        header.digest = RecordDigest(kRecordMetadata, std::string(payload.data(), payload.size()));
        const auto headerBytes = EncodeRecordHeader(header);
        std::string tail(headerBytes.data(), headerBytes.size());
        tail.append(payload.data(), 200 - tail.size());
        std::ofstream out(log, std::ios::binary | std::ios::app);
        out.write(tail.data(), std::streamsize(tail.size()));
    }
    CHECK(uint64_t(fs::file_size(log)) == committedBytes + 200);
    // 重开：自愈必须发生。
    {
        auto store = DiskPrefixV4Store::Open(root.string(), 1ull << 30, error);
        CHECK(store != nullptr);
        if (!store) { std::cerr << "torn-tail reopen: " << error << "\n"; return; }
        CHECK(uint64_t(fs::file_size(log)) == committedBytes);   // 残尾已被截掉（自愈动作）
        CHECK(ReadAll(log).size() == committedBytes);
        const std::string profile = store->Profile();
        CHECK(profile.find("\"rebuild_uncommitted_tail\": 1") != std::string::npos);
        std::string loadedIdentity;
        std::vector<std::string> loaded;
        CHECK(store->Load("heal-good", loadedIdentity, loaded, error));
        CHECK(loaded.size() == 1 && loaded[0] == first.bytes);
        // 关键断言：自愈后必须能继续提交（修复前这里恒为 v4_control_uncommitted_tail）。
        uint64_t sequence = 0;
        error.clear();
        const bool committed = store->CommitCheckpoint(
            "heal-new", identity, {MakeObject(std::string(1024, 'n'), 3)},
            "{\"state\":\"" + DiskPrefixCache::Digest("heal-state-2") + "\"}", &sequence, error);
        if (!committed) std::cerr << "torn-tail commit after heal: " << error << "\n";
        CHECK(committed);
        CHECK(sequence > 0);
        CHECK(error.empty());
    }
    // 再重开：残尾已不存在、日志不再被反复裁；两笔都必须可读回（审计一致）。
    {
        auto store = DiskPrefixV4Store::Open(root.string(), 1ull << 30, error);
        CHECK(store != nullptr);
        if (!store) return;
        error.clear();
        const bool rebuilt = store->RebuildIndex(error);
        if (!rebuilt) std::cerr << "heal rebuild: " << error << "\n";
        CHECK(rebuilt);
        const std::string profile = store->Profile();
        CHECK(profile.find("\"rebuild_uncommitted_tail\": 0") != std::string::npos);
        std::string loadedIdentity;
        std::vector<std::string> loaded;
        CHECK(store->Load("heal-good", loadedIdentity, loaded, error));
        CHECK(loaded.size() == 1 && loaded[0] == first.bytes);
        CHECK(store->Load("heal-new", loadedIdentity, loaded, error));
        CHECK(loaded.size() == 1 && loaded[0] == std::string(1024, 'n'));
        CHECK(store->LiveCheckpoints() == 2);
    }
}

// ② 写入侧对称校验：**已发布 == 可读回**（对照 S1-2 修复）。
// 真相：解码侧对"对象 > kMaxObjectBytes(8MiB)"（disk_prefix_format_v4.cpp:234）与
// "清单条目 > kMaxObjectListEntries(4096)"（同文件 463 行）一律硬拒；写入侧若不校验，
// 就会产出"CommitCheckpoint 成功、Load 读不回"的检查点（真机 random-seg r7 实证：
// 28 个 state 对象超过 8MiB，最大 13.2MiB）。本用例做三层断言：
//   A. 一批检查点逐笔发布、逐笔立刻读回并逐字节核对（已发布 ⇒ 可读回）；
//   B. 边界值恰等于上限 → 必须可发布且可读回；
//   C. 超过解码侧上限的状态对象/清单 → 必须在**发布前** fail-closed（给出原因、不可读）。
//   D. 生产路径（staged）状态正文超限 → 必须在发布前失败（v4_state_exceeds_decode_limit）。
static void publishedImpliesRestorable(const fs::path &root) {
    using Cache = DiskPrefixCache;
    using fastllm::prefix_v4::kMaxObjectBytes;
    using fastllm::prefix_v4::kMaxObjectListEntries;
    using fastllm::prefix_v4::kObjectStateNode;
    std::string error;
    const std::string identity = Cache::Digest("publish-identity");
    struct Attempt {
        std::string key;
        std::vector<DiskPrefixV4Store::Object> objects;
        std::string descriptor;
        bool overLimit = false;   // 按解码侧口径必须在发布前拒绝
        bool published = false;
    };
    std::vector<Attempt> attempts;
    for (int i = 0; i < 6; ++i) {
        Attempt a;
        a.key = "publish-key-" + std::to_string(i);
        const size_t bytes = size_t(1024) << (i % 4);
        a.objects.push_back(MakeObject(std::string(bytes, char('A' + i)), 1));
        a.objects.push_back(MakeObject(std::string(bytes / 2 + 1, char('a' + i)), 3));
        a.descriptor = "{\"state\":\"" + Cache::Digest("publish-state-" + std::to_string(i)) +
                       "\",\"length\":" + std::to_string(256 * (i + 1)) + "}";
        attempts.push_back(std::move(a));
    }
    {   // 边界：恰好等于解码侧上限 → 必须可发布且可读回
        Attempt a;
        a.key = "publish-key-at-limit";
        a.objects.push_back(MakeObject(std::string(size_t(kMaxObjectBytes), 'L'), 1));
        a.descriptor = "{\"state\":\"" + Cache::Digest("publish-state-limit") + "\"}";
        attempts.push_back(std::move(a));
    }
    {   // 超限状态对象（kind=状态节点）：解码侧 v4_object_bytes 会硬拒
        Attempt a;
        a.key = "publish-key-state-over-limit";
        a.overLimit = true;
        a.objects.push_back(MakeObject(std::string(size_t(kMaxObjectBytes) + 1, 'O'),
                                       kObjectStateNode));
        a.descriptor = "{\"state\":\"" + Cache::Digest("publish-state-over") + "\"}";
        attempts.push_back(std::move(a));
    }
    {   // 超限清单条目数（4097 条 > 4096）：解码侧 v4_object_list_count 会硬拒
        Attempt a;
        a.key = "publish-key-manifest-over-limit";
        a.overLimit = true;
        a.objects.reserve(size_t(kMaxObjectListEntries) + 1);
        for (uint32_t i = 0; i <= kMaxObjectListEntries; ++i) {
            a.objects.push_back(MakeObject(std::string(64, 'm') + std::to_string(i), 1));
        }
        a.descriptor = "{\"state\":\"" + Cache::Digest("publish-state-manifest") + "\"}";
        attempts.push_back(std::move(a));
    }
    size_t publishedCount = 0;
    {
        auto store = DiskPrefixV4Store::Open(root.string(), 1ull << 30, error);
        CHECK(store != nullptr);
        if (!store) { std::cerr << "publish open: " << error << "\n"; return; }
        for (auto &a : attempts) {
            error.clear();
            uint64_t sequence = 0;
            a.published = store->CommitCheckpoint(a.key, identity, a.objects, a.descriptor,
                                                  &sequence, error);
            if (a.published) {
                ++publishedCount;
                CHECK(sequence > 0);
                CHECK(error.empty());
            } else {
                CHECK(!error.empty());   // fail-closed 必须给出原因，绝不静默丢点
            }
            if (a.overLimit) {
                if (a.published) {
                    std::cerr << "[publish] " << a.key
                              << " 超过解码侧上限却被发布（读回必然失败）\n";
                }
                CHECK(!a.published);
            }
        }
        // A：已发布 == 可读回。逐笔立刻读回、逐字节比对并重算摘要。
        for (const auto &a : attempts) {
            std::string loadedIdentity;
            std::vector<std::string> loaded;
            std::string loadError;
            const bool readable = store->Load(a.key, loadedIdentity, loaded, loadError);
            if (a.published) {
                if (!readable) {
                    std::cerr << "[publish] 已发布却读不回: " << a.key << " " << loadError << "\n";
                }
                CHECK(readable);
                CHECK(loadedIdentity == identity);
                CHECK(loaded.size() == a.objects.size());
                if (loaded.size() == a.objects.size()) {
                    bool exact = true;
                    for (size_t k = 0; k < loaded.size(); ++k) {
                        exact = exact && (loaded[k] == a.objects[k].bytes) &&
                                (DiskPrefixCache::Digest(loaded[k]) == a.objects[k].hash);
                    }
                    CHECK(exact);
                }
            } else {
                CHECK(!readable);                                // 未发布绝不可读
                CHECK(loadError == "v4_root_missing");
            }
        }
        CHECK(store->LiveCheckpoints() == uint64_t(publishedCount));
        CHECK(store->Checkpoints().size() == publishedCount);
    }
    // 重开 + 显式重建：已发布的必须仍然逐字节可读回（读回路径不被超限残渣污染）。
    {
        auto store = DiskPrefixV4Store::Open(root.string(), 1ull << 30, error);
        CHECK(store != nullptr);
        if (!store) return;
        error.clear();
        const bool rebuilt = store->RebuildIndex(error);
        if (!rebuilt) std::cerr << "[publish] rebuild: " << error << "\n";
        CHECK(rebuilt);
        CHECK(store->LiveCheckpoints() == uint64_t(publishedCount));
        for (const auto &a : attempts) {
            if (!a.published) continue;
            std::string loadedIdentity;
            std::vector<std::string> loaded;
            std::string loadError;
            const bool readable = store->Load(a.key, loadedIdentity, loaded, loadError);
            if (!readable) {
                std::cerr << "[publish] 重开后读不回: " << a.key << " " << loadError << "\n";
            }
            CHECK(readable);
            CHECK(loaded.size() == a.objects.size());
            if (loaded.size() == a.objects.size()) {
                bool exact = true;
                for (size_t k = 0; k < loaded.size(); ++k) {
                    exact = exact && (loaded[k] == a.objects[k].bytes);
                }
                CHECK(exact);
            }
        }
    }
    // D：生产路径（staged）对称校验。9 MiB 状态正文 > kMaxObjectBytes(8 MiB) 且
    // < DiskPrefixCache::MaxMetadataBytes(64 MiB)，必然走到状态对象上限判定
    // （src/utils/disk_prefix_cache.cpp:2643 的 v4_state_exceeds_decode_limit）。
    {
        const fs::path stagedRoot = root / "staged-state";
        auto store = DiskPrefixV4Store::Open(stagedRoot.string(), 1ull << 30, error);
        CHECK(store != nullptr);
        if (!store) return;
        const std::string family = Cache::Digest("publish-family");
        const std::string key = Cache::Digest("publish-staged-over-limit");
        const std::string chunk(4096, 'c');
        std::vector<std::pair<std::string, std::string>> staged;
        staged.emplace_back(Cache::Digest(chunk), chunk);
        const std::string huge(9u << 20, 'x');
        Cache::Json state = Cache::Json::object{
            {"kind", "prefix"}, {"family_identity", family}, {"length", double(64)},
            {"prefix", Cache::Digest("publish-staged-prefix")}, {"note", huge}};
        error.clear();
        CHECK(store->SubmitStaged(key, identity, family, state, false, std::move(staged), error));
        // SubmitStaged 的 true 只代表"已受理"；持久化结果必须在收尾时 fail-closed。
        std::string reapError;
        const bool reaped = store->ReapCheckpoint(nullptr, reapError);
        if (reaped) std::cerr << "[publish] 超限状态被发布成功（应发布前拒绝）\n";
        CHECK(!reaped);
        CHECK(reapError == "v4_state_exceeds_decode_limit");
        std::string loadedIdentity;
        std::vector<std::string> loaded;
        std::string loadError;
        CHECK(!store->Load(key, loadedIdentity, loaded, loadError));
        CHECK(loadError == "v4_root_missing");
        CHECK(store->LiveCheckpoints() == 0);
    }
}

// ③ 非阻塞收尾：受理若干笔后**不调用任何读接口**（不 Reap / 不 Load / 不 Checkpoints /
//    不 Profile），只反复问 InFlightBytes()，在途字节必须自行归零。
//    修复前 InFlightBytes() 刻意不做收尾 ⇒ 已完成作业的 heldBytes 一直挂在账上，
//    必须靠"下一次读请求"才能清掉（审计缺口 → PruneFinishedHead，2026-10-02）。
static void pruneFinishesWithoutRead(const fs::path &root) {
    using Cache = DiskPrefixCache;
    std::string error;
    const std::string identity = Cache::Digest("prune-identity");
    const std::string family = Cache::Digest("prune-family");
    auto store = DiskPrefixV4Store::Open(root.string(), 1ull << 30, error);
    CHECK(store != nullptr);
    if (!store) { std::cerr << "prune open: " << error << "\n"; return; }
    const std::string keys[4] = {
        Cache::Digest("prune-key-0"), Cache::Digest("prune-key-1"),
        Cache::Digest("prune-key-2"), Cache::Digest("prune-key-3")};
    // 连续受理 4 笔（只受理、不等待落盘）：FIFO 深度上限 2，后两笔会把前两笔挤出队首。
    for (int i = 0; i < 4; ++i) {
        const std::string payload = std::string(size_t(1024) * size_t(i + 1), char('p' + i));
        std::vector<std::pair<std::string, std::string>> staged;
        staged.emplace_back(Cache::Digest(payload), payload);
        Cache::Json state = Cache::Json::object{
            {"kind", "prefix"}, {"family_identity", family},
            {"length", double(64 * (i + 1))},
            {"prefix", Cache::Digest("prune-prefix-" + std::to_string(i))}};
        error.clear();
        CHECK(store->SubmitStaged(keys[i], identity, family, state, false, std::move(staged),
                                  error));
    }
    // 关键：从这里到断言为止**只有 InFlightBytes()**，没有任何读侧收尾接口。
    // 它自身必须做非阻塞收尾；旧实现下这里会永远停在 >0。
    bool drained = false;
    for (int attempt = 0; attempt < 5000000; ++attempt) {
        if (store->InFlightBytes() == 0) { drained = true; break; }
        std::this_thread::yield();
    }
    if (!drained) {
        std::cerr << "[prune] InFlightBytes 未能自行归零，最后值=" << store->InFlightBytes()
                  << "（旧实现不做读侧收尾就会如此）\n";
    }
    CHECK(drained);
    // 归零后（此时才允许用读接口）：4 笔必须都已持久化且可读回。
    CHECK(store->LiveCheckpoints() == 4);
    for (int i = 0; i < 4; ++i) {
        std::string loadedIdentity;
        std::vector<std::string> loaded;
        error.clear();
        CHECK(store->Load(keys[i], loadedIdentity, loaded, error));
        // staged 路径的 Load 语义（与既有 cancelOldestPendingFreesBudget 一致：它也只断言
        // `!loaded.empty() && loaded[0]==payload`）：返回该检查点清单里的**全部**对象——
        // 本次暂存的 payload 在前，状态 JSON 对象（kind=4）在后，所以这里是 2 个而不是 1 个。
        // 实测证据（临时诊断打印）：i=0/#0 bytes=1024 first=112('p')、#1 bytes=203 first=123('{')。
        const size_t expectedSize = size_t(1024) * size_t(i + 1);
        CHECK(loaded.size() == 2);
        CHECK(loaded[0].size() == expectedSize);
        CHECK(loaded[0] == std::string(expectedSize, char('p' + i)));
        CHECK(loaded[1].find(Cache::Digest("prune-prefix-" + std::to_string(i))) !=
              std::string::npos);
    }
}

// ④ 背压双扣守卫（对照 src/utils/disk_prefix_cache.cpp:2394-2402 的 EnqueuePipeline 修复）。
// 时序：先让队首"被取消"（额度已归还、作业仍留在 FIFO 队首），再让受理方因 FIFO 满触发
// "背压出队队首"——旧代码在背压路径**无条件**再扣一次 heldBytes ⇒ uint64 下溢成
// ~1.8e19 ⇒ storeInflight 恒大于 HostLimit ⇒ 之后所有检查点被拒（服务级失效）。
// 本用例逐轮构造该时序，断言：任何时刻 InFlightBytes() 都必须是正常量级；
// 排空后必须精确为 0；之后的提交仍能成功并读回。
static void backpressureDoubleSubtractGuard(const fs::path &root) {
    using Cache = DiskPrefixCache;
    // 下溢值 = 2^64 - 小额 ≈ 1.8446744e19；任何"正常"在途字节都远小于 2^40（1 TiB）。
    const uint64_t kSaneCeiling = 1ull << 40;
    std::string error;
    const std::string identity = Cache::Digest("bp-identity");
    const std::string family = Cache::Digest("bp-family");
    const std::string bigPayload(256 * 1024, 'B');   // 队首：足够大，保证来不及走到 committing
    const std::string smallPayload(1024, 's');
    auto store = DiskPrefixV4Store::Open(root.string(), 1ull << 30, error);
    CHECK(store != nullptr);
    if (!store) { std::cerr << "backpressure open: " << error << "\n"; return; }
    auto submit = [&](const std::string &keyText, const std::string &payload,
                      const std::string &tag) {
        std::vector<std::pair<std::string, std::string>> staged;
        staged.emplace_back(Cache::Digest(payload), payload);
        Cache::Json state = Cache::Json::object{
            {"kind", "prefix"}, {"family_identity", family}, {"length", double(256)},
            {"prefix", Cache::Digest(tag)}};
        error.clear();
        return store->SubmitStaged(Cache::Digest(keyText), identity, family, state, false,
                                   std::move(staged), error);
    };
    int cancellations = 0;
    for (int round = 0; round < 32; ++round) {
        const std::string tag = std::to_string(round);
        // 复位：排空 FIFO，保证本轮时序确定（本用例允许使用读侧接口）。
        std::string drainError;
        store->ReapCheckpoint(nullptr, drainError);
        if (!drainError.empty()) CHECK(drainError == "v4_cancelled_oldest");
        CHECK(store->InFlightBytes() == 0);

        // ① 队首 = 大作业：CancelOldestPending 只取消 !committing 的作业，受理后它来不及
        //    走到不可逆点（committing 在 actor 认领时才置位），故取消必然命中队列里的作业。
        CHECK(submit("bp-head-" + tag, bigPayload, "bp-head-" + tag));
        // ② 第二笔占住 FIFO 第二格，使队列到达深度上限 2。
        CHECK(submit("bp-second-" + tag, smallPayload, "bp-second-" + tag));
        // ③ 取消：额度已归还，但作业仍留在 FIFO（§保最新会保留它，让丢点读侧可见）。
        uint64_t freed = 0;
        std::string cancelError;
        const bool cancelled = store->CancelOldestPending(&freed, cancelError);
        if (!cancelled) std::cerr << "[bp] round " << round << " cancel: " << cancelError << "\n";
        CHECK(cancelled);
        CHECK(freed > 0);
        if (cancelled) ++cancellations;
        // ④ 背压：FIFO 已满 ⇒ EnqueuePipeline 等队首完成并把它出队（旧代码在此二次扣减）。
        CHECK(submit("bp-third-" + tag, smallPayload, "bp-third-" + tag));
        // ⑤ 核心不变量：账目绝不允许下溢成天文数字。
        const uint64_t inflight = store->InFlightBytes();
        if (inflight >= kSaneCeiling) {
            std::cerr << "[bp] round " << round << " InFlightBytes 下溢: " << inflight << "\n";
        }
        CHECK(inflight < kSaneCeiling);
    }
    std::fprintf(stderr, "[bp] 构造出的取消时序轮数=%d/32\n", cancellations);
    CHECK(cancellations > 0);   // 用例前提：至少一轮真的构造出"取消后再背压出队"
    // 排空 + 终局账目：在途必须精确归零。
    std::string drainError;
    store->ReapCheckpoint(nullptr, drainError);
    if (!drainError.empty()) CHECK(drainError == "v4_cancelled_oldest");
    CHECK(store->InFlightBytes() == 0);
    // 下溢若发生过，预算判据会被永久毒化：后续提交必须仍能成功且可读回。
    const auto finalObject = MakeObject(std::string(2048, 'F'), 1);
    uint64_t sequence = 0;
    error.clear();
    CHECK(store->CommitCheckpoint("bp-final", identity, {finalObject},
                                  "{\"state\":\"" + Cache::Digest("bp-final-state") + "\"}",
                                  &sequence, error));
    CHECK(sequence > 0);
    std::string loadedIdentity;
    std::vector<std::string> loaded;
    CHECK(store->Load("bp-final", loadedIdentity, loaded, error));
    CHECK(loaded.size() == 1 && loaded[0] == finalObject.bytes);
    CHECK(store->LiveCheckpoints() > 0);
}

int main() {
    // 子进程模式（由 twoProcessesShareRoot 经 /proc/self/exe 再次执行本二进制触发）：
    // 打开环境变量指定的同一 root 并提交 3 笔；父进程负责全部断言。
    if (const char *childDir = std::getenv("FASTLLM_TEST_CHILD_APPEND")) {
        std::string childError;
        const std::string childIdentity = DiskPrefixCache::Digest("mp-identity");
        auto childStore = DiskPrefixV4Store::Open(childDir, 1ull << 30, childError);
        if (!childStore) { std::cerr << "mp child open: " << childError << "\n"; return 2; }
        for (int i = 0; i < 3; ++i) {
            const auto object = MakeObject(std::string(size_t(2048 + i), char('c' + i)), 1);
            if (!childStore->Commit("mp-child-" + std::to_string(i), childIdentity, {object},
                                    nullptr, childError)) {
                std::cerr << "mp child commit: " << childError << "\n";
                return 3;
            }
        }
        std::cout << "PASS child\n";
        return 0;
    }
    const fs::path tmp = TempRoot();
    if (std::getenv("FASTLLM_TEST_ONLY_CHUNKDEDUP")) {
        secondCheckpointSharesFirstChunk(tmp / "chunkdedup-only");
        std::cout << (failures ? "FAILED\n" : "PASS chunkdedup-only\n");
        return failures ? 1 : 0;
    }
    if (std::getenv("FASTLLM_TEST_ONLY_CASCADE")) {   // 只跑 cache 级连坐复现
        cacheLevelCascadeAfterInjectedFailure(tmp / "cascade-only");
        std::cout << (failures ? "FAILED\n" : "PASS cascade-only\n");
        return failures ? 1 : 0;
    }
    if (std::getenv("FASTLLM_TEST_ONLY_REPRO")) {   // 精确控制注入时序：只跑复现用例
        sharedObjectAfterInjectedFailure(tmp / "repro-only");
        std::cout << (failures ? "FAILED\n" : "PASS repro-only\n");
        return failures ? 1 : 0;
    }
    if (std::getenv("FASTLLM_TEST_ONLY_FAILPOINTS")) {   // §17.1 记录级逐点注入
        v4FailpointsRecoverWithoutPhantoms(tmp / "failpoints-only");
        std::cout << (failures ? "FAILED\n" : "PASS failpoints-only\n");
        return failures ? 1 : 0;
    }
    if (std::getenv("FASTLLM_TEST_ONLY_CLOSEOUT")) {
        metadataFailureDoesNotPublishRoot(tmp / "metadata-failure");
        uncommittedTailBlocksAppend(tmp / "tail-block");
        v4FailpointsRecoverWithoutPhantoms(tmp / "closeout-failpoints");
        std::cout << (failures ? "FAILED closeout\n" : "PASS closeout\n");
        return failures ? 1 : 0;
    }
    if (std::getenv("FASTLLM_TEST_ONLY_SHARED")) {   // 记账修复 + 同根合并保管员
        liveBytesSurvivesRebuildAndCompact(tmp / "livebytes-only");
        sameRootSharesOneStore(tmp / "shared-root-only");
        cacheNamespacesShareOneStore(tmp / "ns-shared-only");
        std::cout << (failures ? "FAILED shared\n" : "PASS shared\n");
        return failures ? 1 : 0;
    }
    if (std::getenv("FASTLLM_TEST_ONLY_B7")) {   // §17.1 B7：索引库删除/损坏后照控制日志重建
        sqliteCatalogLossRebuildsFromLog(tmp / "b7-index-loss");
        std::cout << (failures ? "FAILED b7\n" : "PASS b7\n");
        return failures ? 1 : 0;
    }
    if (std::getenv("FASTLLM_TEST_ONLY_CANCEL")) {   // §保最新：取消最老的未开工在途作业
        cancelOldestPendingFreesBudget(tmp / "cancel-oldest-only");
        std::cout << (failures ? "FAILED cancel\n" : "PASS cancel\n");
        return failures ? 1 : 0;
    }
    if (std::getenv("FASTLLM_TEST_ONLY_P0GUARDS")) {   // P0 四连：撕裂尾自愈 / 发布即可读回 / 收尾归零 / 双扣守卫
        tornTailSelfHealsOnReopen(tmp / "p0-torn-tail");
        publishedImpliesRestorable(tmp / "p0-published");
        pruneFinishesWithoutRead(tmp / "p0-prune");
        backpressureDoubleSubtractGuard(tmp / "p0-backpressure");
        std::cout << (failures ? "FAILED p0guards\n" : "PASS p0guards\n");
        return failures ? 1 : 0;
    }
    std::cout << "v4 store test root: " << tmp << "\n";
    try {
        writeReadRecover(tmp / "basic");
        sqliteCatalogLossRebuildsFromLog(tmp / "b7-index-loss");
        unfinishedTailPublishesNothing(tmp / "tail");
        corruptLogFailsClosed(tmp / "corrupt");
        quotaEvictionAndCompaction(tmp / "quota");
        quotaReservationFailsClosed(tmp / "quota-reserve");
        v4CacheInterface(tmp / "cache-v4");
        batchingAndFifo(tmp / "batch-fifo");
        catalogActorSerializes(tmp / "actor");
        crossProcessAppendLease(tmp / "root-lease");
        liveBytesSurvivesRebuildAndCompact(tmp / "livebytes");
        sameRootSharesOneStore(tmp / "shared-root");
        cacheNamespacesShareOneStore(tmp / "ns-shared");
        journalTimingCounters(tmp / "journal-timing");
        profileDiagnostics(tmp / "profile");
        strictVerifyOffStillSafe(tmp / "strict-verify");
        compactJsonMatchesStrip(tmp / "compact-json");
        storeVerifiedUsesHashPool(tmp / "store-verified");
        rebuildRejectsCorruptPayload(tmp / "rebuild-corrupt");
        v4RejectsInvalidState(tmp / "v4-state");
        eraseTombstoneCorruptionFailsClosed(tmp / "erase-corrupt");
        selfCheckManifestDetectsMissingEntries(tmp / "selfcheck-manifest");
        missingCommitIsNotPublished(tmp / "truncate-commit");
        legacyV3ReaderReadsAndVerifies(tmp / "legacy-read");
        migrateLegacyToV4(tmp / "legacy-migrate");
        asyncCommitPipeline(tmp / "async-commit");
        cancelOldestPendingFreesBudget(tmp / "cancel-oldest");
        writeRestartReadBackExact(tmp / "readback-exact");
        oddSizedObjectsStayReadable(tmp / "odd-objects");
        referenceOnlyObjectsAppearInListing(tmp / "ref-list");
        metadataFailureDoesNotPublishRoot(tmp / "metadata-failure");
        uncommittedTailBlocksAppend(tmp / "uncommitted-tail-block");
        twoProcessesShareRoot(tmp / "mp-share-root");
        v4FailpointsRecoverWithoutPhantoms(tmp / "failpoints");
        // P0 守卫四连（2026-10-02）：撕裂尾自愈 / 发布即可读回 / 收尾归零 / 背压双扣守卫
        tornTailSelfHealsOnReopen(tmp / "p0-torn-tail");
        publishedImpliesRestorable(tmp / "p0-published");
        pruneFinishesWithoutRead(tmp / "p0-prune");
        backpressureDoubleSubtractGuard(tmp / "p0-backpressure");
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
