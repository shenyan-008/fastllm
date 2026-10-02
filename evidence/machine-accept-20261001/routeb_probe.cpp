// routeb_probe.cpp —— Route B（块链式 KV 布局）临时验证程序。
//
// 本文件**不是产品代码**，也不参与任何构建目标；它只用于自证 Route B 的写/读/合成链路：
//   1) 写 >= 8 个块（2048 token = 8 × 256）→ 关闭重开 → 按链恢复并逐块逐字节核对；
//   2) 继续写到 16 个块（4096 token），证明"单对象大小不随上下文增长"（状态对象 O(1)）；
//   3) 父块缺失（kv 从 token 256 开始、没有可解析父链）⇒ 必须明确报 v4_block_parent_missing。
//
// 编译：见同目录 routeb_probe.build.sh；必须定义 FASTLLM_DISK_PREFIX_CACHE。
#include "utils/disk_prefix_cache.h"
#include "utils/disk_prefix_format_v4.h"
#include "json11.hpp"
#include <sqlite3.h>

#include <cstdio>
#include <cstring>
#include <filesystem>
#include <string>
#include <vector>

using fastllm::DiskPrefixCache;
using fastllm::DiskPrefixV4Store;
using Json = DiskPrefixCache::Json;

static int g_failures = 0;
#define PROBE_CHECK(expr)                                                        \
    do {                                                                         \
        if (!(expr)) {                                                           \
            std::printf("PROBE-CHECK-FAILED %s:%d: %s\n", __FILE__, __LINE__, #expr); \
            ++g_failures;                                                        \
        }                                                                        \
    } while (0)

namespace {

constexpr int kTokensPerBundle = 128;
constexpr size_t kBundleBytes = 4096;

// 造一条 bundle：真实写一个数据对象拿 chunks，segments 与 Import 口径一致。
Json MakeBundle(DiskPrefixCache::WriteSession &writer, int begin) {
    const std::string payload(kBundleBytes, char('A' + (begin / kTokensPerBundle) % 26));
    auto chunks = writer.StoreBytes(payload.size(), [&](size_t offset, char *out, size_t count) {
        std::memcpy(out, payload.data() + offset, count);
    });
    Json segment = Json::object{
        {"layer", 0}, {"side", 0}, {"rank", 0},
        {"begin", begin}, {"tokens", kTokensPerBundle},
        {"page", kTokensPerBundle}, {"heads", 1}, {"dim", 8}, {"dtype", 1},
        {"ranges", Json::array{Json::array{0, 1}}},
        {"bytes", double(payload.size())}, {"offset", 0.0},
    };
    return Json::object{
        {"bytes", double(payload.size())},
        {"segments", Json::array{segment}},
        {"chunks", chunks},
        // 让块对象文本有可观体积，便于验证"同一份 kv 再提交时块对象不被重写"。
        {"pad", std::string(2048, 'p')},
    };
}

Json MakeState(const std::string &family, int length, const std::string &prefixSeed,
               const Json::array &kv, const Json::array &linearChunks = Json::array(),
               double linearBytes = 0.0, const Json::array &specChunks = Json::array(),
               double specBytes = 0.0) {
    return Json::object{
        {"kind", "prefix"},
        {"length", double(length)},
        {"family_identity", family},
        {"kv_dtype", "fp8_e4m3"},
        {"provenance", "native"},
        {"source", Json::object{}},
        {"prefix", DiskPrefixCache::Digest(prefixSeed)},
        {"layout", Json::object{{"routeb_probe", 1}}},
        {"kv", kv},
        {"linear", Json::object{{"probe", 1}}},
        {"linear_bytes", linearBytes},
        {"linear_chunks", linearChunks},
        {"speculative", Json::object{{"probe", 1}}},
        {"speculative_bytes", specBytes},
        {"speculative_chunks", specChunks},
    };
}

// 从 store 的 Load 结果里找回状态对象本体（descriptor["state"] 指向它）及其字节数。
size_t StateObjectBytes(const std::string &storeRoot, const std::string &identity,
                        const std::string &key, std::string *chainTip, int *blockCount) {
    std::string error;
    auto store = DiskPrefixV4Store::Open(storeRoot, 1ull << 30, error);
    if (!store) { std::printf("PROBE open failed: %s\n", error.c_str()); return 0; }
    std::string metadata;
    if (!store->Descriptor(identity, key, metadata, error)) {
        std::printf("PROBE descriptor failed: %s\n", error.c_str());
        return 0;
    }
    std::string parseError;
    const Json descriptor = Json::parse(metadata, parseError);
    if (!parseError.empty()) { std::printf("PROBE descriptor json: %s\n", parseError.c_str()); return 0; }
    const std::string stateHash = descriptor["state"].string_value();
    std::vector<std::string> objects;
    std::string loadedIdentity;
    if (!store->Load(key, loadedIdentity, objects, error)) {
        std::printf("PROBE load failed: %s\n", error.c_str());
        return 0;
    }
    size_t bytes = 0;
    for (const auto &object : objects) {
        if (DiskPrefixCache::Digest(object) != stateHash) continue;
        bytes = object.size();
        const Json state = Json::parse(object, parseError);
        if (chainTip != nullptr) *chainTip = state["chain_tip"].string_value();
        if (blockCount != nullptr) *blockCount = state["block_count"].int_value();
    }
    return bytes;
}

// 直接读 catalog 投影，数 blocks 行数（证明块级共享：8+16 块只应存在 16 行）。
size_t CountBlockRows(const std::string &dbPath) {
    sqlite3 *db = nullptr;
    if (sqlite3_open_v2(dbPath.c_str(), &db, SQLITE_OPEN_READONLY, nullptr) != SQLITE_OK) {
        if (db != nullptr) sqlite3_close(db);
        return 0;
    }
    sqlite3_stmt *stmt = nullptr;
    size_t rows = 0;
    if (sqlite3_prepare_v2(db, "SELECT COUNT(*) FROM blocks", -1, &stmt, nullptr) == SQLITE_OK &&
        sqlite3_step(stmt) == SQLITE_ROW) {
        rows = size_t(sqlite3_column_int64(stmt, 0));
    }
    if (stmt != nullptr) sqlite3_finalize(stmt);
    sqlite3_close(db);
    return rows;
}

}  // namespace

int main() {
    namespace fs = std::filesystem;
    const fs::path base = fs::current_path() / "routeb-probe-data";
    std::error_code ignored;
    fs::remove_all(base, ignored);

    const std::string identity = DiskPrefixCache::Digest("probe-identity");
    const std::string family = DiskPrefixCache::Digest("probe-family");
    const std::string key2048 = DiskPrefixCache::Digest("probe-key-2048");
    const std::string key4096 = DiskPrefixCache::Digest("probe-key-4096");
    const uint64_t quota = 1ull << 30;

    Json::array kv2048;
    Json::array kv4096;
    // ── 写 2048 token（8 个 256-token 块）+ 4096 token（16 块）────────────────
    // linear/spec 是**独立小对象**（512 MiB 状态正文之外的 recurrent state），由 O(1) 的
    // 检查点记录指向——这里用真实对象验证它们在 Route B 下仍能被 Load/ReadBytes 取回。
    const std::string linearPayload(1024, 'L');
    const std::string specPayload(512, 'S');
    {
        DiskPrefixCache cache(base.string(), identity, quota, family,
                              DiskPrefixCache::DefaultContainerBytes, 4, true);
        {
            auto writer = cache.BeginWrite(8u << 20);
            for (int i = 0; i < 16; ++i) kv2048.push_back(MakeBundle(writer, i * kTokensPerBundle));
            auto linearChunks = writer.StoreBytes(linearPayload.size(),
                [&](size_t off, char *out, size_t n) { std::memcpy(out, linearPayload.data() + off, n); });
            auto specChunks = writer.StoreBytes(specPayload.size(),
                [&](size_t off, char *out, size_t n) { std::memcpy(out, specPayload.data() + off, n); });
            PROBE_CHECK(writer.Commit(key2048, MakeState(family, 2048, "probe-prefix-2048", kv2048,
                                                         linearChunks, double(linearPayload.size()),
                                                         specChunks, double(specPayload.size())), true));
        }
        kv4096 = kv2048;
        {
            auto writer = cache.BeginWrite(16u << 20);
            // 后 16 个 bundle 复用已存在的分片对象（只引用），块对象与数据对象都应命中去重。
            for (int i = 16; i < 32; ++i) kv4096.push_back(MakeBundle(writer, i * kTokensPerBundle));
            auto linearChunks = writer.StoreBytes(linearPayload.size(),
                [&](size_t off, char *out, size_t n) { std::memcpy(out, linearPayload.data() + off, n); });
            auto specChunks = writer.StoreBytes(specPayload.size(),
                [&](size_t off, char *out, size_t n) { std::memcpy(out, specPayload.data() + off, n); });
            PROBE_CHECK(writer.Commit(key4096, MakeState(family, 4096, "probe-prefix-4096", kv4096,
                                                         linearChunks, double(linearPayload.size()),
                                                         specChunks, double(specPayload.size())), true));
        }
    }
    std::printf("PROBE wrote: key2048 blocks=8 tokens=2048; key4096 blocks=16 tokens=4096\n");

    // ── 关闭重开 → 按链恢复 → 逐块逐字节核对 ────────────────────────────────
    {
        DiskPrefixCache cache(base.string(), identity, quota, family,
                              DiskPrefixCache::DefaultContainerBytes, 4, true);
        auto reader = cache.BeginRead();
        const Json restored = reader.Load(key2048, identity);
        const Json::array restoredKv = restored["kv"].array_items();
        const std::string tip = restored["chain_tip"].string_value();
        std::printf("PROBE restore(2048): chain_tip=%.16s block_count=%d chained_tokens=%d "
                    "kv_bundles=%zu (expect 16)\n",
                    tip.c_str(), restored["block_count"].int_value(),
                    restored["chained_tokens"].int_value(), restoredKv.size());
        PROBE_CHECK(restored["chain_tip"].is_string());
        PROBE_CHECK(tip.size() == 64);
        PROBE_CHECK(restored["block_count"].int_value() == 8);
        PROBE_CHECK(restored["chained_tokens"].int_value() == 2048);
        PROBE_CHECK(restoredKv.size() == kv2048.size());
        bool identical = restoredKv.size() == kv2048.size();
        for (size_t i = 0; i < restoredKv.size() && i < kv2048.size(); ++i) {
            if (restoredKv[i].dump_compact() != kv2048[i].dump_compact()) {
                identical = false;
                std::printf("PROBE kv mismatch at bundle %zu\n", i);
            }
        }
        PROBE_CHECK(identical);
        std::printf("PROBE restore(2048): kv_byte_identical=%d\n", int(identical));
        // linear/spec 是独立对象、由 O(1) 记录指向：必须能原样读回。
        PROBE_CHECK(restored["linear_chunks"].array_items().size() == 1);
        PROBE_CHECK(restored["linear_bytes"].number_value() == double(linearPayload.size()));
        PROBE_CHECK(restored["speculative_chunks"].array_items().size() == 1);
        std::vector<char> linearOut(linearPayload.size());
        reader.ReadBytes(restored["linear_chunks"], linearOut.size(),
                         [&](size_t off, const char *p, size_t n) {
                             std::memcpy(linearOut.data() + off, p, n);
                         });
        const bool linearOk = std::string(linearOut.begin(), linearOut.end()) == linearPayload;
        std::printf("PROBE restore(2048): linear_bytes=%d linear_object_bytes=%zu linear_ok=%d\n",
                    restored["linear_bytes"].int_value(), linearOut.size(), int(linearOk));
        PROBE_CHECK(linearOk);
    }
    {
        DiskPrefixCache cache(base.string(), identity, quota, family,
                              DiskPrefixCache::DefaultContainerBytes, 4, true);
        auto reader = cache.BeginRead();
        const Json restored = reader.Load(key4096, identity);
        const Json::array restoredKv = restored["kv"].array_items();
        bool identical = restoredKv.size() == kv4096.size();
        for (size_t i = 0; i < restoredKv.size() && i < kv4096.size(); ++i)
            if (restoredKv[i].dump_compact() != kv4096[i].dump_compact()) identical = false;
        std::printf("PROBE restore(4096): block_count=%d kv_bundles=%zu (expect 32) identical=%d\n",
                    restored["block_count"].int_value(), restoredKv.size(), int(identical));
        PROBE_CHECK(restored["block_count"].int_value() == 16);
        PROBE_CHECK(restoredKv.size() == kv4096.size());
        PROBE_CHECK(identical);
    }

    // ── 状态对象大小 O(1)：8 块与 16 块的状态对象字节数应几乎相同 ──────────────
    {
        const std::string root = base.string();   // DiskPrefixV4Store::Open 会自己拼 <dir>/v4
        int blocksA = 0, blocksB = 0;
        const size_t bytesA = StateObjectBytes(root, identity, key2048, nullptr, &blocksA);
        const size_t bytesB = StateObjectBytes(root, identity, key4096, nullptr, &blocksB);
        std::printf("PROBE state-object bytes: 8blocks=%zu 16blocks=%zu (delta=%zd) "
                    "→ 不随上下文增长\n",
                    bytesA, bytesB, std::ptrdiff_t(bytesB) - std::ptrdiff_t(bytesA));
        PROBE_CHECK(bytesA > 0 && bytesB > 0);
        PROBE_CHECK(bytesA < 4096 && bytesB < 4096);          // 远低于 8 MiB 单对象上限
        PROBE_CHECK(bytesB <= bytesA + 64);                   // O(1)：块数翻倍不改变单对象大小
    }

    // ── 块级共享：两个检查点共享前 8 块的 chain_key / object_hash ──────────────
    std::string tip2048, tip4096;
    int blocks2048 = 0, blocks4096 = 0;
    {
        const std::string root = base.string();
        StateObjectBytes(root, identity, key2048, &tip2048, &blocks2048);
        StateObjectBytes(root, identity, key4096, &tip4096, &blocks4096);
        std::string error;
        auto store = DiskPrefixV4Store::Open(root, 1ull << 30, error);
        PROBE_CHECK(store != nullptr);
        if (store) {
            std::vector<DiskPrefixV4Store::BlockRow> rowsA, rowsB;
            PROBE_CHECK(store->ChainBlocks(tip2048, uint64_t(blocks2048), rowsA, error));
            PROBE_CHECK(store->ChainBlocks(tip4096, uint64_t(blocks4096), rowsB, error));
            bool shared = rowsA.size() == 8 && rowsB.size() == 16;
            for (size_t i = 0; i < rowsA.size() && i < rowsB.size(); ++i) {
                shared = shared && rowsA[i].chainKey == rowsB[i].chainKey &&
                         rowsA[i].objectHash == rowsB[i].objectHash;
            }
            const size_t rows = CountBlockRows((base / "v4" / "catalog.sqlite3").string());
            std::printf("PROBE shared-blocks: first8_chain_and_object_equal=%d blocks_table_rows=%zu "
                        "(expect 16 = 8 shared + 8 new)\n",
                        int(shared), rows);
            PROBE_CHECK(shared);
            PROBE_CHECK(rows == 16);
        }
    }

    // ── 投影重建（blocks 从控制日志的块对象复原）+ 自检 ──────────────────────
    {
        std::string error;
        auto store = DiskPrefixV4Store::Open(base.string(), 1ull << 30, error);
        PROBE_CHECK(store->RebuildIndex(error));
        std::string details;
        const size_t missing = store->SelfCheckManifest(details);
        std::printf("PROBE after rebuild: selfcheck_missing=%zu details=%s blocks_rows=%zu\n",
                    missing, details.c_str(), CountBlockRows((base / "v4" / "catalog.sqlite3").string()));
        PROBE_CHECK(missing == 0);
    }
    {
        DiskPrefixCache cache(base.string(), identity, quota, family,
                              DiskPrefixCache::DefaultContainerBytes, 4, true);
        auto reader = cache.BeginRead();
        const Json restored = reader.Load(key4096, identity);
        std::printf("PROBE after rebuild: restore(4096) kv_bundles=%zu\n",
                    restored["kv"].array_items().size());
        PROBE_CHECK(restored["kv"].array_items().size() == kv4096.size());
    }

    // ── 压缩（Compact）的 keep 集必须覆盖块对象；压缩后两个检查点仍可恢复 ────────
    {
        std::string error;
        auto store = DiskPrefixV4Store::Open(base.string(), 1ull << 30, error);
        PROBE_CHECK(store->Compact(error));
        std::string details;
        PROBE_CHECK(store->SelfCheckManifest(details) == 0);
    }
    {
        DiskPrefixCache cache(base.string(), identity, quota, family,
                              DiskPrefixCache::DefaultContainerBytes, 4, true);
        auto reader = cache.BeginRead();
        const Json a = reader.Load(key2048, identity);
        const Json b = reader.Load(key4096, identity);
        const bool okA = a["kv"].array_items().size() == kv2048.size();
        const bool okB = b["kv"].array_items().size() == kv4096.size();
        std::printf("PROBE after compact: restore(2048)=%zu restore(4096)=%zu both_ok=%d blocks_rows=%zu\n",
                    a["kv"].array_items().size(), b["kv"].array_items().size(), int(okA && okB),
                    CountBlockRows((base / "v4" / "catalog.sqlite3").string()));
        PROBE_CHECK(okA && okB);
    }

    // ── 块对象一次写、永不重写：同一份 kv 换 key 再提交，日志增量必须远小于块对象总字节 ──
    {
        const fs::path rewriteBase = base / "rewrite-check";
        fs::remove_all(rewriteBase, ignored);
        const std::string keyC1 = DiskPrefixCache::Digest("probe-rewrite-c1");
        const std::string keyC2 = DiskPrefixCache::Digest("probe-rewrite-c2");
        Json::array kvRewrite;
        {
            DiskPrefixCache cache(rewriteBase.string(), identity, quota, family,
                                  DiskPrefixCache::DefaultContainerBytes, 4, true);
            auto writer = cache.BeginWrite(4u << 20);
            for (int i = 0; i < 16; ++i) kvRewrite.push_back(MakeBundle(writer, i * kTokensPerBundle));
            PROBE_CHECK(writer.Commit(keyC1, MakeState(family, 2048, "probe-rewrite-p1", kvRewrite), true));
        }
        const auto size1 = fs::file_size(rewriteBase / "v4" / "control.log");
        {
            DiskPrefixCache cache(rewriteBase.string(), identity, quota, family,
                                  DiskPrefixCache::DefaultContainerBytes, 4, true);
            auto writer = cache.BeginWrite(4u << 20);
            PROBE_CHECK(writer.Commit(keyC2, MakeState(family, 2048, "probe-rewrite-p2", kvRewrite), true));
        }
        const auto size2 = fs::file_size(rewriteBase / "v4" / "control.log");
        std::string error;
        auto store = DiskPrefixV4Store::Open(rewriteBase.string(), quota, error);
        PROBE_CHECK(store != nullptr);
        size_t blockObjectBytes = 0;
        if (store) {
            std::vector<std::string> objects;
            std::string identityOut;
            PROBE_CHECK(store->Load(keyC2, identityOut, objects, error));
            for (const auto &object : objects) {
                std::string parseError;
                const Json json = Json::parse(object, parseError);
                if (parseError.empty() && json["chain_key"].is_string()) blockObjectBytes += object.size();
            }
        }
        const uint64_t growth = uint64_t(size2 - size1);
        std::printf("PROBE write-once: second_commit_log_growth=%llu block_object_bytes=%zu "
                    "(growth 必须 < 块总字节)\n",
                    (unsigned long long)growth, blockObjectBytes);
        PROBE_CHECK(blockObjectBytes > 0);
        PROBE_CHECK(growth < blockObjectBytes);
    }

    // ── 父块缺失 ⇒ 明确报 v4_block_parent_missing ───────────────────────────
    {
        const fs::path badRoot = base / "parent-missing";
        std::string error;
        auto store = DiskPrefixV4Store::Open(badRoot.string(), quota, error);
        PROBE_CHECK(store != nullptr);
        if (store) {
            Json::array suffix;   // 从 token 256 开始：缺第 0 块的父链
            for (size_t i = 2; i < kv2048.size(); ++i) suffix.push_back(kv2048[i]);
            const Json badState = MakeState(family, 2048, "probe-prefix-suffix", suffix);
            std::vector<std::pair<std::string, std::string>> staged;
            const bool accepted = store->SubmitStaged(DiskPrefixCache::Digest("probe-key-suffix"),
                                                      identity, family, badState, true,
                                                      std::move(staged), error);
            uint64_t sequence = 0;
            std::string reapError;
            const bool reaped = store->ReapCheckpoint(&sequence, reapError);
            std::printf("PROBE parent-missing: accepted=%d reaped_ok=%d error=%s\n",
                        int(accepted), int(reaped), reapError.c_str());
            PROBE_CHECK(accepted);                       // 异步流水线：受理成功
            PROBE_CHECK(!reaped);                        // 但持久化必须失败
            PROBE_CHECK(reapError == "v4_block_parent_missing");
        }
    }

    std::printf("PROBE %s failures=%d\n", g_failures == 0 ? "PASS" : "FAIL", g_failures);
    return g_failures == 0 ? 0 : 1;
}
