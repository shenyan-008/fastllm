// 方案核对（离线，不需要显卡）：验证 WeightMap::GetWeightType 的通配匹配是不是那 84 秒的原因，
// 以及换成"零分配线性匹配"后能快多少、结果是否逐名完全一致。
//
// 旧比法 = 原样照抄 src/fastllm.cpp:3887 WeightMap::GetWeightType 里的 DP 实现
//（每次调用都为每条模式 new 一个 (n+1)x(m+1) 的 vector<vector<bool>>）。
// 新比法 = 教科书式带回溯的单指针通配（只用两个 size_t，不分配内存），
//         对 '*' = 任意长度（含空）的语义与 DP 等价。
//
// 用法：weighttype_probe <patterns.txt> <model_dir>

#include <algorithm>
#include <chrono>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <string>
#include <vector>

#include <json11.hpp>

namespace {

const std::string kLanguagePrefix = "model.language_model.";
const std::string kEmbeddingName = kLanguagePrefix + "embed_tokens.weight";

enum class Kind { NONE = 0, EMBEDDING = 1, LINEAR = 2 };

// ---- 旧实现：与 src/fastllm.cpp 的 WeightMap::GetWeightType 完全一致 ----
Kind OldWeightType(const std::string &key,
                   const std::vector<std::string> &linearNames,
                   bool isEmbedding) {
    if (isEmbedding) return Kind::EMBEDDING;
    for (auto &linearName : linearNames) {
        int n = (int)key.size(), m = (int)linearName.size();
        std::vector<std::vector<bool>> f(n + 1, std::vector<bool>(m + 1, 0));
        f[0][0] = 1;
        for (int i = 0; i <= n; i++) {
            for (int j = 0; j <= m; j++) {
                if (f[i][j]) {
                    if (i + 1 <= n && key[i] == '*') {
                        for (int l = j; l <= m; l++) f[i + 1][l] = 1;
                    }
                    if (j + 1 <= m && linearName[j] == '*') {
                        for (int l = i; l <= n; l++) f[l][j + 1] = 1;
                    }
                    if (i + 1 <= n && j + 1 <= m && key[i] == linearName[j]) {
                        f[i + 1][j + 1] = 1;
                    }
                }
            }
        }
        if (f[n][m]) return Kind::LINEAR;
    }
    return Kind::NONE;
}

// ---- 新实现：零分配、线性时间的通配匹配 ----
bool FastGlobMatch(const char *s, const char *p) {
    const size_t n = std::strlen(s), m = std::strlen(p);
    size_t si = 0, pi = 0, star = SIZE_MAX, retry = 0;
    while (si < n) {
        if (pi < m && p[pi] == '*') {
            star = pi++;
            retry = si;
        } else if (pi < m && p[pi] == s[si]) {
            ++pi;
            ++si;
        } else if (star != SIZE_MAX) {
            pi = star + 1;
            si = ++retry;
        } else {
            return false;
        }
    }
    while (pi < m && p[pi] == '*') ++pi;
    return pi == m;
}

Kind NewWeightType(const std::string &key,
                   const std::vector<std::string> &linearNames,
                   bool isEmbedding) {
    if (isEmbedding) return Kind::EMBEDDING;
    bool hasStar = false;
    for (auto &pat : linearNames) {
        if (pat.find('*') == std::string::npos) {
            if (pat == key) return Kind::LINEAR;                  // 无通配：直接比，最快
        } else {
            hasStar = true;
            if (FastGlobMatch(key.c_str(), pat.c_str())) return Kind::LINEAR;
        }
    }
    (void)hasStar;
    return Kind::NONE;
}

// 读所有 safetensors 头，收集"参与加载"的张量名（排除标量，与 GetSortedItemNames 一致）
bool CollectNames(const std::string &modelDir, std::vector<std::string> &names,
                  std::string &error) {
    namespace fs = std::filesystem;
    std::vector<fs::path> files;
    for (const auto &e : fs::directory_iterator(modelDir)) {
        if (e.path().extension() == ".safetensors") files.push_back(e.path());
    }
    std::sort(files.begin(), files.end());
    if (files.empty()) { error = "no safetensors found"; return false; }
    for (const auto &path : files) {
        std::ifstream in(path, std::ios::binary);
        if (!in) { error = "cannot open " + path.string(); return false; }
        uint64_t headerBytes = 0;
        in.read(reinterpret_cast<char *>(&headerBytes), sizeof(headerBytes));
        std::string header(headerBytes, '\0');
        in.read(&header[0], (std::streamsize)headerBytes);
        std::string parseError;
        auto json = json11::Json::parse(header, parseError);
        if (!parseError.empty()) { error = path.string() + ": " + parseError; return false; }
        for (const auto &item : json.object_items()) {
            if (item.first == "__metadata__") continue;
            if (item.second["shape"].array_items().empty()) continue;   // 标量不参与加载
            names.push_back(item.first);
        }
    }
    return true;
}

}  // namespace

int main(int argc, char **argv) {
    if (argc < 3) {
        std::fprintf(stderr, "usage: %s <patterns.txt> <model_dir>\n", argv[0]);
        return 2;
    }
    std::vector<std::string> patterns;
    {
        std::ifstream in(argv[1]);
        std::string line;
        while (std::getline(in, line)) {
            while (!line.empty() && (line.back() == '\r' || line.back() == ' ')) line.pop_back();
            if (!line.empty()) patterns.push_back(line);
        }
    }
    std::vector<std::string> names;
    std::string error;
    if (!CollectNames(argv[2], names, error)) {
        std::fprintf(stderr, "collect names failed: %s\n", error.c_str());
        return 1;
    }
    std::printf("模式 %zu 条；参与加载的张量名 %zu 个\n", patterns.size(), names.size());

    // 统计专家名字命中的模式序号（说明"要白扫多少条"）
    size_t expertCount = 0;
    long long firstMatchSum = 0;
    for (const auto &n : names) {
        for (size_t i = 0; i < patterns.size(); ++i) {
            if (FastGlobMatch(n.c_str(), patterns[i].c_str())) {
                if (n.find(".mlp.experts.") != std::string::npos) {
                    ++expertCount;
                    firstMatchSum += (long long)(i + 1);
                }
                break;
            }
        }
    }
    if (expertCount > 0) {
        std::printf("专家名 %zu 个，平均在第 %.1f 条模式才命中（之前都在白扫）\n",
                    expertCount, (double)firstMatchSum / (double)expertCount);
    }

    // 逐名比对：新旧结果必须完全一致
    size_t mismatch = 0;
    for (const auto &n : names) {
        const bool isEmb = (n == kEmbeddingName);
        const Kind a = OldWeightType(n, patterns, isEmb);
        const Kind b = NewWeightType(n, patterns, isEmb);
        if (a != b) {
            if (mismatch < 5) {
                std::printf("  不一致: %s 旧=%d 新=%d\n", n.c_str(), (int)a, (int)b);
            }
            ++mismatch;
        }
    }
    std::printf("逐名比对：不一致 %zu 个（必须为 0）\n", mismatch);

    auto run = [&](bool useOld, const char *label) {
        const auto t0 = std::chrono::steady_clock::now();
        volatile int sink = 0;
        for (const auto &n : names) {
            const bool isEmb = (n == kEmbeddingName);
            sink += (int)(useOld ? OldWeightType(n, patterns, isEmb)
                                 : NewWeightType(n, patterns, isEmb));
        }
        const auto t1 = std::chrono::steady_clock::now();
        const double sec = std::chrono::duration<double>(t1 - t0).count();
        std::printf("  %-14s %8.3f s   (%.1f us/名字)\n", label, sec, sec * 1e6 / names.size());
        (void)sink;
    };
    std::printf("耗时对比：\n");
    run(true, "旧(DP+分配)");
    run(false, "新(零分配)");
    return mismatch == 0 ? 0 : 1;
}
