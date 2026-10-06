// cancel_publish_probe.cpp —— T0 store 级回归探针（无 GPU、无模型、秒级）。
//
// 目的：在**不跑模型**的前提下，检验 v4 存储的一条硬不变量：
//     **「可见 ⇒ 必可读」**——任何被发布（出现在 catalog 的 checkpoints 表里）的检查点，
//     其块对象引用的 kv 分片对象必须已经存在（objects 表可查）。
//     违反这条不变量 = r13/r16-a1/r17-a1/r19-a1/r21-a1 五轮真机同点丢弃的根因。
//
// 本文件**不是产品代码**，不参与任何产品构建目标；编译见同目录
// cancel_publish_probe.build.sh。
//
// 关键约束（首版踩坑记录）：
//   1) v4 的块网格是 256 token：**单个 bundle 不得跨块**（`begin % 256 + tokens > 256`
//      ⇒ 报 `v4_block_aligned`）。故 bundle 一律 128 token、begin 按 128 递增。
//   2) `WriteSession::Commit` 返回 true 只代表"已受理"；持久化/失败结果在**下一次读侧收尾**
//      才上报。首版探针不读 ⇒ 全部提交静默失败、catalog 里 0 个检查点（假通过）。
//      现在每个用例提交后都真的 Load 一次并打印 load_error。
//
// 用例：
//   [C0] 对照：正常提交一个检查点 → 必须可见且分片可读（证明探针本身工作正常）。
//   [A]  不变量门：构造一个引用了**从未写过的对象**的检查点 → 允许的结果只有两种：
//          (a) 拒绝发布（catalog 里查不到该 key）；或 (b) 发布且分片全部可读。
//        若"发布了但分片查不到" ⇒ 复现缺陷（FAIL）。
//   [B]  真实丢弃路径：模仿模型侧"累计 state.kv + 取消最旧作业"的形态——
//        提交 C1（分片随作业入队）→ 立刻 CancelOldestPending → 再提交 C2（C2 的 kv 累计了
//        C1 的分片）→ 检查 C1/C2 是否"可见但不可读"。取消未命中时如实报 SKIP。
//
// 用法：./cancel_publish_probe <全新工作目录>       （**绝不删除任何已存在目录**）
#include "utils/disk_prefix_cache.h"
#include "utils/disk_prefix_format_v4.h"
#include "json11.hpp"
#include <sqlite3.h>

#include <chrono>
#include <cstdio>
#include <cstring>
#include <filesystem>
#include <string>
#include <thread>
#include <vector>

using fastllm::DiskPrefixCache;
using Json = DiskPrefixCache::Json;

static int g_failures = 0;
#define PROBE_CHECK(expr)                                                              \
    do {                                                                               \
        if (!(expr)) {                                                                 \
            std::printf("PROBE-CHECK-FAILED %s:%d: %s\n", __FILE__, __LINE__, #expr);   \
            ++g_failures;                                                              \
        }                                                                              \
    } while (0)

namespace {

constexpr int kBlockTokens = 256;      // v4 块网格（SplitBlocks 的硬约束）
constexpr int kTokensPerBundle = 128;  // ≤ 块网格，且 256 % 128 == 0（不跨块）
constexpr size_t kBundlePayload = 1u << 20;      // 1 MiB/bundle（小用例）
constexpr size_t kBigBundlePayload = 8u << 20;   // 8 MiB/bundle（取消用例，共 128 MiB，贴近真机 200MB 级作业）
constexpr int kBigBundles = 16;                  // 16 × 128 = 2048 token

// ── catalog 只读查询（读路径的权威投影）─────────────────────────────────────────
bool CatalogScalar(const std::string &dbPath, const std::string &sql,
                   const std::vector<std::string> &args, long long *out) {
    sqlite3 *db = nullptr;
    if (sqlite3_open_v2(dbPath.c_str(), &db, SQLITE_OPEN_READONLY, nullptr) != SQLITE_OK) {
        if (db != nullptr) sqlite3_close(db);
        return false;
    }
    sqlite3_stmt *stmt = nullptr;
    bool ok = false;
    if (sqlite3_prepare_v2(db, sql.c_str(), -1, &stmt, nullptr) == SQLITE_OK) {
        for (size_t i = 0; i < args.size(); ++i)
            sqlite3_bind_text(stmt, int(i + 1), args[i].c_str(), -1, SQLITE_TRANSIENT);
        if (sqlite3_step(stmt) == SQLITE_ROW) {
            *out = sqlite3_column_int64(stmt, 0);
            ok = true;
        }
    }
    if (stmt != nullptr) sqlite3_finalize(stmt);
    sqlite3_close(db);
    return ok;
}

// 检查点是否"可见"（已发布到 catalog）。
bool CheckpointPublished(const std::string &dbPath, const std::string &identity,
                         const std::string &key) {
    long long n = -1;
    if (!CatalogScalar(dbPath, "SELECT COUNT(*) FROM checkpoints WHERE identity=? AND key=?",
                       {identity, key}, &n))
        return false;
    return n > 0;
}

// 对象是否可读（在 objects 表里）。
bool ObjectPresent(const std::string &dbPath, const std::string &hash) {
    long long n = -1;
    if (!CatalogScalar(dbPath, "SELECT COUNT(*) FROM objects WHERE hash=?", {hash}, &n))
        return false;
    return n > 0;
}

// ── 造 bundle / state（形状对齐 SplitBlocks 的硬约束）────────────────────────────
Json MakeBundleFromChunks(const Json::array &chunks, size_t payloadBytes, int begin, int tokens) {
    Json segment = Json::object{
        {"layer", 0}, {"side", 0}, {"rank", 0},
        {"begin", begin}, {"tokens", tokens},
        {"page", tokens}, {"heads", 1}, {"dim", 8}, {"dtype", 1},
        {"ranges", Json::array{Json::array{0, 1}}},
        {"bytes", double(payloadBytes)}, {"offset", 0.0},
    };
    return Json::object{{"bytes", double(payloadBytes)}, {"segments", Json::array{segment}},
                        {"chunks", chunks}};
}

Json MakeState(const std::string &family, int length, const std::string &prefixSeed,
               const Json::array &kv) {
    return Json::object{
        {"kind", "prefix"},
        {"length", double(length)},
        {"family_identity", family},
        {"kv_dtype", "fp8_e4m3"},
        {"provenance", "native"},
        {"source", Json::object{}},
        {"prefix", DiskPrefixCache::Digest(prefixSeed)},
        {"layout", Json::object{{"cancel_publish_probe", 1}}},
        {"kv", kv},
        {"linear", Json::object{{"probe", 1}}},
        {"linear_bytes", 0.0},
        {"linear_chunks", Json::array()},
        {"speculative", Json::object{{"probe", 1}}},
        {"speculative_bytes", 0.0},
        {"speculative_chunks", Json::array()},
    };
}

// 提交是异步的：true 只代表"已受理"，持久化/失败结果在下一次 reap（读侧收尾）时原样上报。
// 因此必须真的读一次（读路径会排空流水线并把失败抛出来），否则失败会被静默吞掉。
struct LoadOutcome {
    bool loaded = false;
    std::string error;
};

LoadOutcome LoadCheckpoint(DiskPrefixCache &cache, const std::string &key,
                           const std::string &identity) {
    LoadOutcome outcome;
    try {
        auto reader = cache.BeginRead();
        const Json restored = reader.Load(key, identity);
        outcome.loaded = restored.is_object();
    } catch (const std::exception &e) {
        outcome.error = e.what();
    } catch (...) {
        outcome.error = "unknown_exception";
    }
    return outcome;
}

bool DrainInflight(DiskPrefixCache &cache, int maxMs) {
    for (int waited = 0; waited < maxMs; waited += 20) {
        if (cache.InFlightBytes() == 0) return true;
        std::this_thread::sleep_for(std::chrono::milliseconds(20));
    }
    return cache.InFlightBytes() == 0;
}

Json::array StoreBundles(DiskPrefixCache::WriteSession &writer, int bundles, size_t bytesPerBundle,
                         char fill, int *outTokens) {
    Json::array kv;
    for (int i = 0; i < bundles; ++i) {
        // 每个 bundle 的载荷必须**唯一**：否则同一作业内的分片内容相同 ⇒ 内容寻址去重成一个对象，
        // 断言"丢了多少分片"就变得没有意义（首版探针踩过：16 个 bundle 只对应 1 个对象）。
        std::string payload(bytesPerBundle, fill);
        const std::string tagText = std::to_string(i) + "/" + std::to_string(int(fill));
        payload.replace(0, std::min(tagText.size(), payload.size()), tagText);
        auto chunks = writer.StoreBytes(payload.size(), [&](size_t off, char *out, size_t n) {
            std::memcpy(out, payload.data() + off, n);
        });
        kv.push_back(MakeBundleFromChunks(chunks, payload.size(), i * kTokensPerBundle,
                                          kTokensPerBundle));
    }
    if (outTokens != nullptr) *outTokens = bundles * kTokensPerBundle;
    return kv;
}

// 汇总一个检查点：可见？分片全可读？
struct Verdict {
    bool published = false;
    size_t missing = 0;
    size_t chunks = 0;
};

std::vector<std::string> CollectKvChunkHashes(const Json::array &kv) {
    std::vector<std::string> hashes;
    for (const auto &bundle : kv) {
        for (const auto &chunk : bundle["chunks"].array_items()) {
            const std::string hash = chunk["sha256"].string_value();
            if (!hash.empty()) hashes.push_back(hash);
        }
    }
    return hashes;
}

Verdict InspectCheckpoint(const std::string &dbPath, const std::string &identity,
                          const std::string &key, const std::vector<std::string> &chunkHashes) {
    Verdict verdict;
    verdict.published = CheckpointPublished(dbPath, identity, key);
    verdict.chunks = chunkHashes.size();
    for (const auto &hash : chunkHashes) {
        if (!ObjectPresent(dbPath, hash)) ++verdict.missing;
    }
    return verdict;
}

// 硬不变量：不可见 或 全可读 ⇒ 通过。
bool InvariantHolds(const Verdict &verdict) { return !verdict.published || verdict.missing == 0; }

}  // namespace

int main(int argc, char **argv) {
    namespace fs = std::filesystem;
    if (argc < 2) {
        std::printf("用法: %s <全新工作目录>（本探针不删除任何已存在目录）\n", argv[0]);
        return 2;
    }
    const fs::path base = fs::absolute(fs::path(argv[1]));
    std::error_code ec;
    if (fs::exists(base, ec)) {
        std::printf("PROBE 中止：目录已存在，拒绝复用/删除：%s\n", base.string().c_str());
        return 2;
    }
    fs::create_directories(base, ec);

    const std::string dbPath = (base / "v4" / "catalog.sqlite3").string();
    const std::string identity = DiskPrefixCache::Digest("cancel-publish-probe-identity");
    const std::string family = DiskPrefixCache::Digest("cancel-publish-probe-family");
    const uint64_t quota = 1ull << 30;

    // ── [C0] 对照：正常提交必须可见且可读 ───────────────────────────────────────
    {
        const std::string key = DiskPrefixCache::Digest("probe-key-control");
        Json::array kv;
        LoadOutcome load;
        int tokens = 0;
        {
            DiskPrefixCache cache(base.string(), identity, quota, family,
                                  DiskPrefixCache::DefaultContainerBytes, 4, true);
            auto writer = cache.BeginWrite(4u << 20);
            kv = StoreBundles(writer, 2, kBundlePayload, 'C', &tokens);   // 256 token = 1 个完整块
            PROBE_CHECK(writer.Commit(key, MakeState(family, tokens, "probe-prefix-control", kv), true));
            load = LoadCheckpoint(cache, key, identity);
            DrainInflight(cache, 60000);
        }
        const Verdict verdict = InspectCheckpoint(dbPath, identity, key, CollectKvChunkHashes(kv));
        std::printf("[C0] 对照检查点: published=%d chunks=%zu missing=%zu load=%d load_error=%s\n",
                    int(verdict.published), verdict.chunks, verdict.missing, int(load.loaded),
                    load.error.c_str());
        PROBE_CHECK(verdict.published);
        PROBE_CHECK(verdict.missing == 0);
    }

    // ── [A] 不变量门：引用"从未写过的对象"的检查点 ──────────────────────────────
    {
        const std::string key = DiskPrefixCache::Digest("probe-key-absent-ref");
        const std::string absentHash = DiskPrefixCache::Digest("probe-object-never-stored");
        const size_t absentBytes = 4096;
        Json::array kv;
        kv.push_back(MakeBundleFromChunks(
            Json::array{Json::object{{"sha256", absentHash}, {"bytes", double(absentBytes)}}},
            absentBytes, 0, kTokensPerBundle));
        LoadOutcome load;
        {
            DiskPrefixCache cache(base.string(), identity, quota, family,
                                  DiskPrefixCache::DefaultContainerBytes, 4, true);
            auto writer = cache.BeginWrite(4u << 20);
            // 第二块是正常分片，保证"只有第一块有毒"这一形态，贴近真机。
            const std::string payload(kBundlePayload, 'A');
            auto chunks = writer.StoreBytes(payload.size(), [&](size_t off, char *out, size_t n) {
                std::memcpy(out, payload.data() + off, n);
            });
            kv.push_back(MakeBundleFromChunks(chunks, payload.size(), kTokensPerBundle,
                                              kTokensPerBundle));
            const bool accepted = writer.Commit(
                key, MakeState(family, 2 * kTokensPerBundle, "probe-prefix-absent-ref", kv), true);
            std::printf("[A] 提交(引用不存在对象) accepted=%d\n", int(accepted));
            load = LoadCheckpoint(cache, key, identity);
            DrainInflight(cache, 60000);
        }
        const Verdict verdict = InspectCheckpoint(dbPath, identity, key, CollectKvChunkHashes(kv));
        std::printf("[A] 不变量门: published=%d chunks=%zu missing=%zu load=%d load_error=%s ⇒ %s\n",
                    int(verdict.published), verdict.chunks, verdict.missing, int(load.loaded),
                    load.error.c_str(),
                    InvariantHolds(verdict) ? "PASS" : "FAIL(可见但不可读=毒检查点)");
        PROBE_CHECK(InvariantHolds(verdict));
    }

    // ── [C] 提交"写盘前早返回"不得丢已记账的字节（2026-10-03 批1 新增）─────────────
    // 机理：把 MakeState 的 linear_chunks 塞一个"不存在的 sha256" ⇒ PrepareStagedJob 会把它
    //   登记成**顶层"只引用"条目**（disk_prefix_cache.cpp:3158-3174）⇒ CommitCheckpointLocked
    //   的批量存在性校验（:4159-4181）在**写任何字节之前** return false（v4_object_missing）。
    //   此时 actor 已把字节 move 进局部 `owned`（:3263）⇒ 该笔的 kv 新分片必须仍然落盘
    //   （模型侧早已把它们计入累计 state.kv，且 issued 已前移、该区间永不重导）。
    // 判别力：加固前这些新分片会随 `owned` 作用域一起销毁 ⇒ 本用例 FAIL；加固后应 PASS。
    {
        const std::string key = DiskPrefixCache::Digest("probe-key-owned-tail");
        Json::array kv;
        LoadOutcome load;
        bool accepted = false;
        std::string commitError;
        {
            DiskPrefixCache cache(base.string(), identity, quota, family,
                                  DiskPrefixCache::DefaultContainerBytes, 4, true);
            auto writer = cache.BeginWrite(4u << 20);
            int tokens = 0;
            kv = StoreBundles(writer, 2, kBundlePayload, 'T', &tokens);
            // 注意：本仓库 json11 的 operator[] 是 const，不能就地改字段
            // （既有写法：先 object_items() 取出可变 map，插完再构造 Json）。
            Json::object stateFields =
                MakeState(family, tokens, "probe-prefix-owned-tail", kv).object_items();
            stateFields["linear_chunks"] = Json::array{Json::object{
                {"sha256", DiskPrefixCache::Digest("probe-linear-never-stored")},
                {"bytes", 4096.0}}};
            stateFields["linear_bytes"] = 4096.0;
            const Json state(stateFields);
            try { accepted = writer.Commit(key, state, true); }
            catch (const std::exception &e) { commitError = e.what(); }
            load = LoadCheckpoint(cache, key, identity);
            DrainInflight(cache, 60000);
        }
        const Verdict verdict = InspectCheckpoint(dbPath, identity, key, CollectKvChunkHashes(kv));
        std::printf("[C] 早返回保字节: accepted=%d error=%s published=%d chunks=%zu missing=%zu "
                    "load=%d load_error=%s ⇒ %s\n",
                    int(accepted), commitError.c_str(), int(verdict.published), verdict.chunks,
                    verdict.missing, int(load.loaded), load.error.c_str(),
                    verdict.missing == 0 ? "PASS(早返回未丢字节)"
                                         : "FAIL(提交早返回把已记账的字节丢了)");
        PROBE_CHECK(verdict.missing == 0);
        PROBE_CHECK(InvariantHolds(verdict));   // 不得"可见却不可读"
    }

    // ── [B] 真实丢弃路径：取消"排队中的作业" + 背压出队 + 累计 state.kv ──────────
    // 目标（2026-10-03 t1b 实证）：取消会把"尚未开工"的作业直接标成 finished；若出队路径
    // （EnqueuePipeline 的背压出队 / ReapPending 的收尾出队）**不做"交 actor 保字节"就 pop**，
    // 该作业 staged 里的分片字节就永久丢失。本用例先让 actor 忙于提交一个大作业，从而保证取消
    // 命中"排队中的作业"，再触发背压出队，最后断言：
    //   **被取消作业引用的分片必须已经写入（objects 表可查）**，且每个检查点必须满足"可见 ⇒ 可读"。
    {
        const std::string key0 = DiskPrefixCache::Digest("probe-key-cancel-0");
        const std::string key1 = DiskPrefixCache::Digest("probe-key-cancel-1");
        const std::string key2 = DiskPrefixCache::Digest("probe-key-cancel-2");
        Json::array kv0, kv1, kv2;
        bool cancelCalled = false, cancelHit = false;
        {
            DiskPrefixCache cache(base.string(), identity, quota, family,
                                  DiskPrefixCache::DefaultContainerBytes, 4, true);
            // ① 大作业占住 actor（使取消命中的是"排队中"的作业，而不是提交中的）。
            {
                auto writer = cache.BeginWrite((32u << 20) + (4u << 20));
                int tokens = 0;
                kv0 = StoreBundles(writer, kBigBundles, kBigBundlePayload, '0', &tokens);
                PROBE_CHECK(writer.Commit(key0, MakeState(family, tokens, "probe-prefix-cancel-0", kv0), true));
            }
            // ② 第二个大作业（多半仍在排队）⇒ 立刻取消它。
            {
                auto writer = cache.BeginWrite((32u << 20) + (4u << 20));
                int tokens = 0;
                kv1 = StoreBundles(writer, kBigBundles, kBigBundlePayload, '1', &tokens);
                PROBE_CHECK(writer.Commit(key1, MakeState(family, tokens, "probe-prefix-cancel-1", kv1), true));
            }
            uint64_t freed = 0;
            std::string cancelError;
            cancelCalled = true;
            cancelHit = cache.CancelOldestPending(&freed, cancelError);
            std::printf("[B] CancelOldestPending hit=%d freed=%llu error=%s\n", int(cancelHit),
                        (unsigned long long)freed, cancelError.c_str());
            // ③ 再提交一个作业 ⇒ 触发 EnqueuePipeline 的**背压出队**（FIFO 深度 2）：
            //    被取消且未开工的作业很可能就在这里被 pop 掉。
            {
                auto writer = cache.BeginWrite((32u << 20) + (4u << 20));
                int tokens = 0;
                kv2 = StoreBundles(writer, kBigBundles, kBigBundlePayload, '2', &tokens);
                PROBE_CHECK(writer.Commit(key2, MakeState(family, tokens, "probe-prefix-cancel-2", kv2), true));
            }
            // ④ 累计 state.kv 语义：把一个请求里"前面的分片"继续引用（模型侧正是这种累计形态）。
            kv2.push_back(kv1.empty() ? Json() : kv1[0]);
            DrainInflight(cache, 180000);
            const Json profile = cache.StorageProfile(true);
            std::printf("[B] 计数: cancelled_jobs=%d cancelled_preserved_bytes=%lld "
                        "publish_dangling_refs=%d publish_refused_checkpoints=%d\n",
                        profile["cancelled_jobs"].int_value(),
                        (long long)profile["cancelled_preserved_bytes"].number_value(),
                        profile["publish_dangling_refs"].int_value(),
                        profile["publish_refused_checkpoints"].int_value());
        }
        if (!cancelCalled) std::printf("[B] SKIP：未调用取消\n");
        else if (!cancelHit) std::printf("[B] SKIP：取消未命中（无牺牲者）⇒ 本用例不判定\n");
        // ⑤ 关键断言：三个作业引用的分片**全部**必须已写入（取消 ≠ 丢字节）。
        size_t missingAny = 0, totalAny = 0;
        for (const Json::array *kv : {&kv0, &kv1, &kv2}) {
            for (const auto &hash : CollectKvChunkHashes(*kv)) {
                ++totalAny;
                if (!ObjectPresent(dbPath, hash)) ++missingAny;
            }
        }
        std::printf("[B] 保字节断言: 引用分片=%zu 其中未写入=%zu ⇒ %s\n", totalAny, missingAny,
                    missingAny == 0 ? "PASS(取消未丢字节)" : "FAIL(被取消作业的分片永久丢失)");
        PROBE_CHECK(missingAny == 0);
        const Verdict v0 = InspectCheckpoint(dbPath, identity, key0, CollectKvChunkHashes(kv0));
        const Verdict v1 = InspectCheckpoint(dbPath, identity, key1, CollectKvChunkHashes(kv1));
        const Verdict v2 = InspectCheckpoint(dbPath, identity, key2, CollectKvChunkHashes(kv2));
        std::printf("[B] 可见性: key0 published=%d missing=%zu / key1 published=%d missing=%zu / "
                    "key2 published=%d missing=%zu\n",
                    int(v0.published), v0.missing, int(v1.published), v1.missing,
                    int(v2.published), v2.missing);
        PROBE_CHECK(InvariantHolds(v0) && InvariantHolds(v1) && InvariantHolds(v2));
        // 1d（2026-10-03）：**取消只做额度会计、不再丢弃作业** ⇒ 被"取消"的检查点必须照样发布，
        // 否则块链会被挖洞（T1c 实证：parent-adopt failed reason=v4_block_parent_missing ⇒ write_skipped）。
        if (cancelHit) {
            std::printf("[B] 取消后仍发布断言: key1 published=%d ⇒ %s\n", int(v1.published),
                        v1.published ? "PASS(链条不断)" : "FAIL(取消把检查点丢了=挖洞)");
            PROBE_CHECK(v1.published);
        }
    }

    std::printf("PROBE 结果: failures=%d ⇒ %s\n", g_failures,
                g_failures == 0 ? "ALL-PASS" : "HAS-FAILURE");
    return g_failures == 0 ? 0 : 1;
}
