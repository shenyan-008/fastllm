// ssd_load_split_probe.cpp —— T0 只读探针（2026-10-05，用户批准"写只读探针 + 编译 + 跑一次"）
//
// 目的（依 EXPERIENCE.md:419 的正确做法："贴打卡点，一次量出"，而不是继续推理）：
//   在**不改生产代码**的前提下，对同一个检查点量出此前只有"复算值"的数字。
//
//   模式一（不给 family）：只量 store 层 —— DiskPrefixV4Store::Load（= LoadWithIdentity）
//     ① Load 墙钟耗时
//     ② Load 期间真实读字节：/proc/self/io 的 rchar（用户态口径）/ read_bytes（块设备口径）
//        ★ 判定"5.92× 读放大"的直接证据
//     ③ 返回对象数 / 对象总字节
//     ④ 复刻 ReadSession::Load:1860 的重复 SHA256 + 装载进容器的耗时
//   模式二（给 family）：量**生产同款入口** —— DiskPrefixCache + ReadSession::Load
//     （= 服务日志 import-profile 的 tLoad / import-split 的 load_ms 量的那一段）
//     ⇒ 用来关掉"探针 store 层 4.2 s vs 生产 load_ms 8.0 s"这 2.6 s 的缺口
//
// 安全性：
//   * 只调读接口：Open + Load + Digest + stat + /proc/self/io。绝不调 Commit / RebuildIndex /
//     Compact / CancelOldestPending / SubmitStaged 等写接口。
//   * 但 Open() 本身会写 SQLite 的 -wal/-shm（disk_prefix_cache.cpp:3886-3935），
//     所以**必须对 store 的副本运行**，不得对项目外真 store 运行。
//   * 每次进程只建一个 store 实例（DiskPrefixCache 走 OpenShared，与直接 Open 同根会冲突），
//     故两种模式分两次进程调用。
//
// 编译：见同目录 ssd_load_split_probe.build.sh（make -j36）
// 用法：ssd_load_split_probe <prefix_cache_dir> <key> <identity> [iterations] [cold|warm] [family]

#include "utils/disk_prefix_cache.h"

#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>

#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <map>
#include <string>
#include <vector>

using fastllm::DiskPrefixCache;
using fastllm::DiskPrefixV4Store;

namespace {

using Clock = std::chrono::steady_clock;
double MsSince(const Clock::time_point &start) {
    return std::chrono::duration<double, std::milli>(Clock::now() - start).count();
}

struct IoCounters {
    unsigned long long rchar = 0;       // 所有 read 系列系统调用返回的字节（含页缓存命中）
    unsigned long long readBytes = 0;   // 真正落到块设备的字节
    bool ok = false;
};

IoCounters ReadSelfIo() {
    IoCounters counters;
    FILE *file = std::fopen("/proc/self/io", "r");
    if (file == nullptr) return counters;
    char line[256];
    while (std::fgets(line, sizeof(line), file) != nullptr) {
        unsigned long long value = 0;
        if (std::sscanf(line, "rchar: %llu", &value) == 1) { counters.rchar = value; }
        else if (std::sscanf(line, "read_bytes: %llu", &value) == 1) { counters.readBytes = value; }
    }
    std::fclose(file);
    counters.ok = true;
    return counters;
}

// 丢弃该文件的干净页缓存（只读建议，不改数据）。用于制造"冷跑"。
void DropPageCache(const std::string &path) {
    const int fd = ::open(path.c_str(), O_RDONLY | O_CLOEXEC);
    if (fd < 0) { std::printf("[load-split] fadvise path=%s open_failed=1\n", path.c_str()); return; }
    const int rc = ::posix_fadvise(fd, 0, 0, POSIX_FADV_DONTNEED);
    ::close(fd);
    std::printf("[load-split] fadvise path=%s rc=%d\n", path.c_str(), rc);
}

long long FileSize(const std::string &path) {
    struct stat info {};
    return ::stat(path.c_str(), &info) == 0 ? (long long)info.st_size : -1;
}

}  // namespace

int main(int argc, char **argv) {
    if (argc < 4) {
        std::printf("usage: %s <prefix_cache_dir> <key> <identity> [iterations] [cold|warm] [family] [plain|manifest|both]\n",
                    argv[0]);
        return 2;
    }
    const std::string prefixCacheDir = argv[1];
    const std::string key = argv[2];
    // ★ 声明为 const 左值：与生产一致（ReadSession::Load:1849 的 `const auto id`），
    //   从而绑定"带 identity 过滤"的那个 Load 重载，而不是旧的非 const 重载。
    const std::string identity = argv[3];
    const int iterations = argc > 4 ? std::atoi(argv[4]) : 2;
    const bool cold = argc > 5 && std::strcmp(argv[5], "cold") == 0;
    const std::string family = argc > 6 ? argv[6] : "";
    // B1（2026-10-05，用户批准）：第三个维度 —— 加载口径。
    //   plain    = 旧行为（全量：状态对象 + 块对象 + 全部 KV 分片载荷）
    //   manifest = 清单-only（只取状态对象 + 块对象；跳过载荷）
    //   both     = 同一进程、同一 store 上先 plain 后 manifest，直接比对两者结果
    const std::string loadMode = argc > 7 ? argv[7] : "plain";

    const std::string logPath = prefixCacheDir + "/v4/control.log";
    const std::string dbPath = prefixCacheDir + "/v4/catalog.sqlite3";
    // quota 取生产值：--prefix_cache_disk_gb 128
    const uint64_t quota = 128ull << 30;

    std::printf("[load-split] store=%s key=%s identity=%s iterations=%d cold=%d mode=%s load=%s\n",
                prefixCacheDir.c_str(), key.c_str(), identity.c_str(), iterations, int(cold),
                family.empty() ? "store" : "full(ReadSession)", loadMode.c_str());
    std::printf("[load-split] control_log_bytes=%lld catalog_bytes=%lld\n",
                FileSize(logPath), FileSize(dbPath));
    std::fflush(stdout);

    // ───────────────────────── 模式二：生产的完整入口 ─────────────────────────
    if (!family.empty()) {
        try {
            DiskPrefixCache cache(prefixCacheDir, identity, quota, family,
                                  DiskPrefixCache::DefaultContainerBytes, 8, true);
            // B1（2026-10-05，用户批准）：把 plain / manifest 两种口径写成同一个 lambda，
            // 从而能在**同一进程、同一 store** 上背靠背跑，直接比对返回的 state JSON。
            // ★ 正确性判据（硬）：两种口径返回的 `state.dump()` 指纹必须**逐字符相同**
            //   —— 清单-only 只是少取载荷字节，绝不能改变交给调用方的元数据。
            auto runOne = [&](int iteration, bool manifestOnly) -> std::string {
                if (cold) DropPageCache(logPath);
                auto reader = cache.BeginRead();
                const IoCounters before = ReadSelfIo();
                const auto loadStart = Clock::now();
                const auto state = manifestOnly ? reader.LoadManifest(key, identity)
                                                : reader.Load(key, identity);
                const double loadMs = MsSince(loadStart);
                const IoCounters after = ReadSelfIo();
                size_t chunkRefs = 0;
                for (const auto &bundle : state["kv"].array_items()) {
                    chunkRefs += bundle["chunks"].array_items().size();
                }
                const std::string fingerprint = DiskPrefixCache::Digest(state.dump());
                std::printf("[load-split] iter=%d phase=read_session_load load=%s ms=%.1f "
                            "rchar_delta=%llu read_bytes_delta=%llu kv_bundles=%zu chunk_refs=%zu "
                            "read_bytes_count=%llu blocks=%d state_fingerprint=%s\n",
                            iteration, manifestOnly ? "manifest" : "plain", loadMs,
                            after.rchar - before.rchar, after.readBytes - before.readBytes,
                            state["kv"].array_items().size(), chunkRefs,
                            (unsigned long long)reader.ReadBytesCount(),
                            state["block_count"].int_value(), fingerprint.c_str());
                std::fflush(stdout);
                return fingerprint;
            };
            for (int iteration = 1; iteration <= iterations; ++iteration) {
                if (loadMode == "manifest") {
                    runOne(iteration, true);
                } else if (loadMode == "both") {
                    const std::string plain = runOne(iteration, false);
                    const std::string manifest = runOne(iteration, true);
                    std::printf("[load-split] iter=%d phase=compare load=both "
                                "state_fingerprint_equal=%d plain=%s manifest=%s\n",
                                iteration, int(plain == manifest), plain.c_str(), manifest.c_str());
                    std::fflush(stdout);
                } else {
                    runOne(iteration, false);
                }
            }
        } catch (const std::exception &exception) {
            std::printf("[load-split] mode=full EXCEPTION %s\n", exception.what());
            return 1;
        }
        return 0;
    }

    // ───────────────────────── 模式一：store 层 ─────────────────────────
    std::string error;
    const auto openStart = Clock::now();
    auto store = DiskPrefixV4Store::Open(prefixCacheDir, quota, error);
    const double openMs = MsSince(openStart);
    if (store == nullptr) {
        std::printf("[load-split] open_ok=0 ms=%.1f error=%s\n", openMs, error.c_str());
        return 1;
    }
    std::printf("[load-split] open_ok=1 ms=%.1f\n", openMs);
    std::fflush(stdout);

    // B1（2026-10-05，用户批准）：plain / manifest 两种口径的 store 层对拍。
    // 结构判据：manifest 回传的 hash **序列**必须是 plain 序列的**子序列**
    // （顺序不变、只少了被跳过的载荷），否则就是取对象的逻辑被动过 ⇒ 红。
    std::vector<std::string> plainHashes;
    std::vector<std::string> manifestHashes;
    auto runStore = [&](int iteration, bool manifestOnly) {
        if (cold) DropPageCache(logPath);
        std::vector<std::string> objects;
        std::vector<std::string> hashes;
        const IoCounters before = ReadSelfIo();
        const auto loadStart = Clock::now();
        // A2（2026-10-05，用户批准）：改用多回传摘要的重载。下面用两个独立指纹交叉验证：
        //   ① ordered_set_fingerprint  = 对**重算**的 Digest(object) 按序拼接再取摘要（与 A1 基线同源）
        //   ② hashes_set_fingerprint   = 对 **Load 回传的 hashes** 按序拼接再取摘要
        // 两者必须逐字符相同 ⇒ A2 回传的摘要与字节一一对应且同序。
        const bool ok = store->Load(key, identity, objects, hashes, error, manifestOnly);
        const double loadMs = MsSince(loadStart);
        const IoCounters after = ReadSelfIo();

        uint64_t objectBytes = 0;
        for (const auto &object : objects) objectBytes += object.size();

        std::printf("[load-split] iter=%d phase=load load=%s ok=%d ms=%.1f objects=%zu hashes=%zu "
                    "object_bytes=%llu rchar_delta=%llu read_bytes_delta=%llu error=%s\n",
                    iteration, manifestOnly ? "manifest" : "plain", int(ok), loadMs,
                    objects.size(), hashes.size(),
                    (unsigned long long)objectBytes,
                    after.rchar - before.rchar, after.readBytes - before.readBytes,
                    error.c_str());

        if (!ok) { std::fflush(stdout); return; }
        if (manifestOnly) manifestHashes = hashes; else plainHashes = hashes;

        // ★ A1 正确性基线（2026-10-05，用户批准 C）：按顺序拼接所有对象摘要再取一次摘要，
        //   得到"顺序敏感的集合指纹"。A1（按记录分组读）改完后这一行必须**逐字符相同**——
        //   对象集合或顺序变了就是红的，而 T0 的耗时判据抓不到这种错。
        std::map<std::string, std::string> v4Objects;
        std::string orderedDigests;
        orderedDigests.reserve(objects.size() * 65);
        const auto shaStart = Clock::now();
        for (const auto &object : objects) {
            const std::string digest = DiskPrefixCache::Digest(object);
            v4Objects[digest] = object;
            orderedDigests += digest;
            orderedDigests += '\n';
        }
        const double rehashMs = MsSince(shaStart);
        const std::string setFingerprint = DiskPrefixCache::Digest(orderedDigests);
        // ② 用 Load 回传的摘要算同一个指纹 + 逐条比对（交叉验证 A2）
        std::string returnedDigests;
        returnedDigests.reserve(hashes.size() * 65);
        size_t hashMismatches = 0;
        for (size_t index = 0; index < hashes.size(); ++index) {
            returnedDigests += hashes[index];
            returnedDigests += '\n';
            if (index >= objects.size() || DiskPrefixCache::Digest(objects[index]) != hashes[index]) {
                ++hashMismatches;
            }
        }
        const std::string hashesFingerprint = DiskPrefixCache::Digest(returnedDigests);
        std::printf("[load-split] iter=%d phase=rehash_and_store load=%s ms=%.1f sha_bytes=%llu map_size=%zu "
                    "object_count=%zu ordered_set_fingerprint=%s hashes_set_fingerprint=%s "
                    "hash_mismatches=%zu\n",
                    iteration, manifestOnly ? "manifest" : "plain", rehashMs,
                    (unsigned long long)objectBytes, v4Objects.size(),
                    objects.size(), setFingerprint.c_str(), hashesFingerprint.c_str(), hashMismatches);
        std::fflush(stdout);
    };

    for (int iteration = 1; iteration <= iterations; ++iteration) {
        if (loadMode == "manifest") {
            runStore(iteration, true);
        } else if (loadMode == "both") {
            runStore(iteration, false);
            runStore(iteration, true);
            // 结构判据（B1 硬判据）：manifest 的 hash 序列必须是 plain 的**子序列**
            // —— 顺序不变、只少了被跳过的载荷。任何"取对象逻辑被改动"都会在这里变红。
            size_t position = 0;
            bool subsequence = true;
            for (const auto &hash : manifestHashes) {
                bool found = false;
                while (position < plainHashes.size()) {
                    if (plainHashes[position++] == hash) { found = true; break; }
                }
                if (!found) { subsequence = false; break; }
            }
            std::printf("[load-split] iter=%d phase=compare load=both plain_objects=%zu "
                        "manifest_objects=%zu skipped=%zu manifest_is_subsequence=%d\n",
                        iteration, plainHashes.size(), manifestHashes.size(),
                        plainHashes.size() - manifestHashes.size(), int(subsequence));
            std::fflush(stdout);
        } else {
            runStore(iteration, false);
        }
    }
    return 0;
}
