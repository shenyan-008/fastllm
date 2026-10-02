// 用真实模型文件验证"大块顺序预读"与"逐张量直接读"的字节完全一致。
//
// 复刻加载器的真实用法：按 (文件内偏移) 递增顺序，对每个张量的
// [data_offsets[0], +bytes) 调用 StreamingBulkReader::ReadRange，
// 再与独立的 pread 真值逐字节比对。
//
// 这是步骤 1a 的"读错会立刻崩或校验失败，不会静默算错"验证的
// 真实文件版本（合成文件版本见 test/basic/test_streaming_bulk_reader.cpp）。

#include "utils/streaming_bulk_reader.h"

#include <algorithm>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <fcntl.h>
#include <json11.hpp>
#include <string>
#include <sys/stat.h>
#include <unistd.h>
#include <vector>

namespace {

uint64_t FileSize(const std::string &path) {
    struct stat st {};
    if (::stat(path.c_str(), &st) != 0) return 0;
    return static_cast<uint64_t>(st.st_size);
}

// 只读文件头，拿到 (名字, 绝对偏移, 字节数)，按偏移递增排序。
bool LoadHeader(const std::string &path,
                std::vector<std::pair<uint64_t, uint64_t>> &ranges,
                std::string &error) {
    const int fd = ::open(path.c_str(), O_RDONLY | O_CLOEXEC);
    if (fd < 0) { error = "cannot open"; return false; }
    uint64_t headerBytes = 0;
    if (::pread(fd, &headerBytes, sizeof(headerBytes), 0) != (ssize_t)sizeof(headerBytes)) {
        ::close(fd); error = "cannot read header size"; return false;
    }
    std::vector<char> json(headerBytes + 1, '\0');
    if (::pread(fd, json.data(), headerBytes, sizeof(headerBytes)) != (ssize_t)headerBytes) {
        ::close(fd); error = "cannot read header"; return false;
    }
    ::close(fd);
    std::string parseError;
    auto parsed = json11::Json::parse(std::string(json.data(), headerBytes), parseError);
    if (!parseError.empty()) { error = "header json: " + parseError; return false; }
    const uint64_t base = sizeof(headerBytes) + headerBytes;
    for (const auto &item : parsed.object_items()) {
        if (item.first == "__metadata__") continue;
        const auto &offsets = item.second["data_offsets"].array_items();
        if (offsets.size() != 2) continue;
        const uint64_t begin = base + static_cast<uint64_t>(offsets[0].ll_value());
        const uint64_t end = base + static_cast<uint64_t>(offsets[1].ll_value());
        if (end > begin) ranges.emplace_back(begin, end - begin);
    }
    std::sort(ranges.begin(), ranges.end());
    return true;
}

bool TruthRead(const std::string &path, uint64_t offset, uint64_t bytes,
               std::vector<uint8_t> &out) {
    const int fd = ::open(path.c_str(), O_RDONLY | O_CLOEXEC);
    if (fd < 0) return false;
    out.assign(static_cast<size_t>(bytes), 0);
    uint64_t done = 0;
    while (done < bytes) {
        const ssize_t got = ::pread(fd, out.data() + done,
                                    static_cast<size_t>(bytes - done),
                                    static_cast<off_t>(offset + done));
        if (got <= 0) { ::close(fd); return false; }
        done += static_cast<uint64_t>(got);
    }
    ::close(fd);
    return true;
}

}  // namespace

int main(int argc, char **argv) {
    if (argc < 2) {
        std::fprintf(stderr, "usage: %s <file.safetensors> [block_bytes]\n", argv[0]);
        return 2;
    }
    const std::string path = argv[1];
    const uint64_t block = argc >= 3 ? std::strtoull(argv[2], nullptr, 10)
                                     : 64ULL * 1024ULL * 1024ULL;
    std::vector<std::pair<uint64_t, uint64_t>> ranges;
    std::string error;
    if (!LoadHeader(path, ranges, error)) {
        std::fprintf(stderr, "header failed: %s\n", error.c_str());
        return 1;
    }
    const uint64_t fileBytes = FileSize(path);
    std::printf("file=%s size=%llu tensors=%zu block=%llu\n",
                path.c_str(), (unsigned long long)fileBytes,
                ranges.size(), (unsigned long long)block);

    // 用加载器完全相同的用法：一个 reader 对应一个文件，按偏移递增顺序读。
    fastllm::StreamingBulkReader reader(block);
    reader.SetFileName(path);

    uint64_t checked = 0, checkedBytes = 0, skipped = 0, maxSeen = 0;
    std::vector<uint8_t> truth;
    for (const auto &range : ranges) {
        const uint64_t offset = range.first;
        const uint64_t bytes = range.second;
        if (bytes > block) { ++skipped; continue; }        // 真实张量均 ≤ 64 MiB
        const uint8_t *got = reader.ReadRange(offset, bytes);
        if (got == nullptr) {
            std::fprintf(stderr, "FAIL ReadRange returned null at offset=%llu bytes=%llu\n",
                         (unsigned long long)offset, (unsigned long long)bytes);
            return 1;
        }
        if (!TruthRead(path, offset, bytes, truth)) {
            std::fprintf(stderr, "FAIL truth read at offset=%llu\n",
                         (unsigned long long)offset);
            return 1;
        }
        if (std::memcmp(got, truth.data(), static_cast<size_t>(bytes)) != 0) {
            size_t first = 0;
            while (first < bytes && got[first] == truth[first]) ++first;
            std::fprintf(stderr,
                         "FAIL byte mismatch at offset=%llu bytes=%llu first_diff=%zu\n",
                         (unsigned long long)offset, (unsigned long long)bytes, first);
            return 1;
        }
        ++checked;
        checkedBytes += bytes;
        if (offset + bytes > maxSeen) maxSeen = offset + bytes;
    }

    auto &metrics = fastllm::GetBulkReadMetrics();
    std::printf("checked_tensors=%llu checked_bytes=%llu skipped(>block)=%llu "
                "max_end=%llu file_bytes=%llu\n",
                (unsigned long long)checked, (unsigned long long)checkedBytes,
                (unsigned long long)skipped, (unsigned long long)maxSeen,
                (unsigned long long)fileBytes);
    std::printf("refills=%llu hits=%llu read_bytes=%llu fallback_reads=%llu "
                "fallback_reasons=%llu\n",
                (unsigned long long)metrics.refills.load(),
                (unsigned long long)metrics.bulkHits.load(),
                (unsigned long long)metrics.bulkBytes.load(),
                (unsigned long long)metrics.fallbackReads.load(),
                (unsigned long long)metrics.fallbackReasons.load());
    if (checkedBytes < fileBytes * 9 / 10) {
        std::fprintf(stderr, "FAIL coverage too low: %llu of %llu bytes\n",
                     (unsigned long long)checkedBytes, (unsigned long long)fileBytes);
        return 1;
    }
    std::printf("PASS real-file bulk read is byte-identical to direct pread\n");
    return 0;
}
