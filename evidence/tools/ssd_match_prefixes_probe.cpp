// ssd_match_prefixes_probe.cpp —— T0 对拍探针（2026-10-05，用户批准「业界式 L3 实时问一次」）
//
// 目的：证明**新接口 `DiskPrefixCache::MatchPrefixes` 与旧的「逐长度 ListCheckpoints」逐条等价**。
//   旧路径（模型侧现在这么用，`src/models/qwen3_5_persistent.inc:2714` + `:2727`）：
//       1 次 CheckpointLengths + N 次 ListCheckpoints（每个长度一条 SQL）
//   新路径（业界 SGLang HiCache 的“一次问后端”）：
//       1 次 MatchPrefixes
//   **判据：两条路径返回的 (key,identity,length,prefix) 多重集必须逐条相同。**
//
// 怎么做（不需要模型、不需要 GPU）：
//   1. 用公开接口把库里该 family 的所有行读出来（ListCheckpoints("",family,maxLen,"prefix","")）；
//   2. 从每行的 metadata 里取 `prefix`（描述符 JSON 的权威字段，见 disk_prefix_cache.cpp:3608）；
//      ⇒ 得到候选对 {(length, prefix)}；
//   3. 旧路径 = 对每个对，调 ListCheckpoints("",family,length,"prefix",prefix) 取并集；
//   4. 新路径 = 一次 MatchPrefixes(family, 对集)；
//   5. 排序后逐条比对。
//
// 安全性：只调读接口。但 Open() 本身会写 SQLite 的 -wal/-shm
//   （disk_prefix_cache.cpp:3886-3935），所以**只能对 store 的副本运行**，绝不能对项目外真 store 运行。
//
// 编译：见同目录 ssd_match_prefixes_probe.build.sh（make -j36）
// 用法：ssd_match_prefixes_probe <prefix_cache_dir> <family> [maxLength] [key] [identity]

#include "utils/disk_prefix_cache.h"

#include <algorithm>
#include <cstdio>
#include <cstdlib>
#include <string>
#include <tuple>
#include <vector>

using fastllm::DiskPrefixCache;

namespace {

std::string RowKey(const DiskPrefixCache::Checkpoint &row, const std::string &prefix) {
    return row.key + "|" + row.identity + "|" + std::to_string(row.length) + "|" + prefix;
}

}  // namespace

int main(int argc, char **argv) {
    if (argc < 3) {
        std::printf("usage: %s <prefix_cache_dir> <family> [maxLength] [key] [identity]\n", argv[0]);
        return 2;
    }
    const std::string dir = argv[1];
    const std::string family = argv[2];
    const int maxLength = argc > 3 ? std::atoi(argv[3]) : (1 << 20);
    const std::string key = argc > 4 ? argv[4]
        : "bbe51e48212c7be4419da3c666150bdbce649f22a29082fafbb17a5054f679d9";
    const std::string identity = argc > 5 ? argv[5]
        : "efeae2631b7e6dd54c4cda59a14632b567783cc913eb610aee2155104066091e";
    const uint64_t quota = 128ull << 30;   // 生产值 --prefix_cache_disk_gb 128

    std::printf("[match-prefixes] dir=%s family=%s maxLength=%d\n", dir.c_str(), family.c_str(), maxLength);
    std::fflush(stdout);
    try {
        // v4 模式：与生产一致（--prefix_cache_storage_version 4）
        DiskPrefixCache cache(dir, identity, quota, family,
                              DiskPrefixCache::DefaultContainerBytes, 8, true);

        // ---- 0) 枚举该 family 的所有行，取 (length, prefix) 候选对 ----
        const auto all = cache.ListCheckpoints("", family, maxLength, "prefix", "");
        std::vector<std::pair<int, std::string> > pairs;
        std::vector<std::string> rowPrefix;   // 与 all 同行序，供比对用
        for (const auto &row : all) {
            const std::string prefix = row.metadata.is_object()
                ? row.metadata["prefix"].string_value() : std::string();
            rowPrefix.push_back(prefix);
            if (!prefix.empty() && row.length > 0) pairs.push_back({row.length, prefix});
        }
        std::sort(pairs.begin(), pairs.end());
        pairs.erase(std::unique(pairs.begin(), pairs.end()), pairs.end());
        std::printf("[match-prefixes] all_rows=%zu unique_pairs=%zu\n", all.size(), pairs.size());
        std::fflush(stdout);

        // ---- 1) 旧路径：逐长度 ListCheckpoints，取并集 ----
        std::vector<std::string> oldRows;
        for (const auto &pair : pairs) {
            const auto rows = cache.ListCheckpoints("", family, pair.first, "prefix", pair.second);
            for (const auto &row : rows) oldRows.push_back(RowKey(row, pair.second));
        }
        std::sort(oldRows.begin(), oldRows.end());

        // ---- 2) 新路径：一次 MatchPrefixes ----
        const auto matched = cache.MatchPrefixes(family, pairs, "prefix");
        std::vector<std::string> newRows;
        for (const auto &row : matched) {
            newRows.push_back(RowKey(row, row.metadata.is_object()
                ? row.metadata["prefix"].string_value() : std::string()));
        }
        std::sort(newRows.begin(), newRows.end());

        // ---- 3) 逐条比对 ----
        std::printf("[match-prefixes] old_path_rows=%zu new_path_rows=%zu\n", oldRows.size(), newRows.size());
        bool equal = (oldRows.size() == newRows.size());
        size_t firstDiff = 0;
        if (equal) {
            for (size_t i = 0; i < oldRows.size(); ++i)
                if (oldRows[i] != newRows[i]) { equal = false; firstDiff = i; break; }
        }
        if (!equal) {
            const size_t n = std::min(oldRows.size(), newRows.size());
            for (size_t i = 0; i < n && i < firstDiff + 5; ++i) {
                if (oldRows[i] != newRows[i])
                    std::printf("[match-prefixes] DIFF[%zu] old=%s new=%s\n",
                                i, oldRows[i].c_str(), newRows[i].c_str());
            }
            std::printf("[match-prefixes] VERDICT=FAIL  (旧路径 %zu 条 vs 新路径 %zu 条)\n",
                        oldRows.size(), newRows.size());
            return 1;
        }
        std::printf("[match-prefixes] VERDICT=PASS  两条路径逐条相同（%zu 条）\n", oldRows.size());
        return 0;
    } catch (const std::exception &exception) {
        std::printf("[match-prefixes] EXCEPTION %s\n", exception.what());
        return 1;
    }
}
