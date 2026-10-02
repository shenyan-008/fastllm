// 写入吞吐探针（真实形状，非产品代码，仅验收用）：
// 每个检查点 ≈179 MB = 79 个 2.27 MB 对象（模拟线性/循环状态分片，每步内容都变 ⇒ 无法去重）
//                    + 1 个 46 KB 小块对象（模拟 Route B 每检查点新增块）。
// 目的：量"当前 store 单写者吸收速率"到底多少 MB/s，据此判断是否还需要 R4（状态增量）。
// 对比：写侧逐对象复核开(默认)/关 两档，量化复核的成本。
// 用法： write_shape_probe <dir> [checkpoints] [0|1 strictVerify]
#include "utils/disk_prefix_cache.h"

#include <algorithm>
#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>

using fastllm::DiskPrefixCache;
using fastllm::DiskPrefixV4Store;

int main(int argc, char **argv) {
    if (argc < 2) {
        std::fprintf(stderr, "usage: %s <dir> [checkpoints] [0|1 strictVerify]\n", argv[0]);
        return 64;
    }
    const std::string dir = argv[1];
    const int total = argc > 2 ? std::atoi(argv[2]) : 12;
    const int strict = argc > 3 ? std::atoi(argv[3]) : 1;
    setenv("FASTLLM_PREFIX_CACHE_STRICT_VERIFY", strict ? "1" : "0", 1);

    std::string error;
    auto store = DiskPrefixV4Store::Open(dir, 64ull << 30, error);
    if (!store) { std::fprintf(stdout, "open_failed error=%s\n", error.c_str()); return 3; }
    const std::string identity = DiskPrefixCache::Digest("shape-identity");

    const size_t bigBytes = size_t(2.27 * 1024 * 1024);
    const int bigCount = 79;
    const size_t chunkBytes = 46 * 1024;

    double firstDurable = -1.0, lastDurable = -1.0;
    uint64_t written = 0;
    std::vector<double> perCheckpointMs;
    const auto t0 = std::chrono::steady_clock::now();
    const auto secs = [&]() {
        return std::chrono::duration<double>(std::chrono::steady_clock::now() - t0).count();
    };

    int committed = 0;
    for (int cp = 0; cp < total; ++cp) {
        std::vector<DiskPrefixV4Store::Object> objects;
        objects.reserve(size_t(bigCount) + 1);
        for (int i = 0; i < bigCount; ++i) {
            std::string payload(bigBytes, 'L');
            std::memcpy(payload.data(), &cp, sizeof(cp));
            std::memcpy(payload.data() + 16, &i, sizeof(i));
            DiskPrefixV4Store::Object object;
            object.bytes = std::move(payload);
            object.kind = 1;
            object.hash = DiskPrefixCache::Digest(object.bytes);
            objects.push_back(std::move(object));
        }
        {
            std::string payload(chunkBytes, 'K');
            std::memcpy(payload.data(), &cp, sizeof(cp));
            DiskPrefixV4Store::Object object;
            object.bytes = std::move(payload);
            object.kind = 5;
            object.hash = DiskPrefixCache::Digest(object.bytes);
            objects.push_back(std::move(object));
        }
        uint64_t bytes = 0;
        for (const auto &object : objects) bytes += object.bytes.size();
        const std::string key = DiskPrefixCache::Digest("shape-key-" + std::to_string(cp));
        const std::string metadata =
            "{\"state\":\"" + DiskPrefixCache::Digest("shape-state-" + std::to_string(cp)) + "\"}";

        const auto c0 = std::chrono::steady_clock::now();
        uint64_t sequence = 0;
        std::string commitError;
        const bool ok = store->CommitCheckpoint(key, identity, std::move(objects), metadata,
                                                &sequence, commitError);
        const auto c1 = std::chrono::steady_clock::now();
        if (!ok) {
            std::fprintf(stdout, "commit_failed cp=%d error=%s\n", cp, commitError.c_str());
            break;
        }
        perCheckpointMs.push_back(std::chrono::duration<double, std::milli>(c1 - c0).count());
        const double now = secs();
        if (firstDurable < 0) firstDurable = now;
        lastDurable = now;
        written += bytes;
        ++committed;
    }

    const double elapsed = secs();
    const double window = (firstDurable >= 0 && lastDurable > firstDurable) ? (lastDurable - firstDurable) : elapsed;
    std::vector<double> sorted = perCheckpointMs;
    std::sort(sorted.begin(), sorted.end());
    const double p50 = sorted.empty() ? 0.0 : sorted[sorted.size() / 2];
    const double pmax = sorted.empty() ? 0.0 : sorted.back();
    const double perCpBytes = committed > 0 ? double(written) / committed : 0.0;
    std::fprintf(stdout,
                 "shape_probe strict=%d checkpoints=%d bytes=%llu per_cp=%.1fMB elapsed=%.3fs window=%.3fs "
                 "rate_total=%.1fMB/s rate_window=%.1fMB/s cp_ms_p50=%.1f cp_ms_max=%.1f "
                 "capacity_at_0.70s=%.1fMB/s\n",
                 strict, committed, (unsigned long long)written, perCpBytes / 1e6, elapsed, window,
                 written / 1e6 / (elapsed > 0 ? elapsed : 1e-9),
                 written / 1e6 / (window > 0 ? window : 1e-9), p50, pmax,
                 (p50 > 0 ? perCpBytes / 1e6 / (p50 / 1000.0) : 0.0));
    std::fprintf(stdout, "store_profile=%s\n", store->Profile(true).c_str());
    return 0;
}
