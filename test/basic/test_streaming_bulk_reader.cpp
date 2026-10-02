// 大块顺序预读数据源的字节正确性回归。
//
// 验证目标（对应加载提速步骤 1a 的"读错会立刻崩或校验失败，不会静默算错"）：
//   1. 顺序推进时，大块读返回的字节与直接按偏移读完全一致（逐字节比对）；
//   2. 同一缓冲窗口内的重复读（freshSeek=false）不重读，字节仍一致；
//   3. 回退读（freshSeek=true）必须丢弃缓冲重读，字节仍一致；
//   4. 窗口跨越多个块时（读的字节远多于块大小）仍逐字节一致；
//   5. 单张量大于一块时必须拒绝（返回 nullptr），由调用方回落到原有读法；
//   6. 两个文件交错读（权重/scale 分属不同文件）互不串扰；
//   7. 块大小解析：未设置/过小 → 64 MiB。

#include "utils/streaming_bulk_reader.h"

#include <cstdint>
#include <cstring>
#include <cstdlib>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <stdexcept>
#include <string>
#include <vector>

namespace {

void Check(bool ok, const char *message) {
    if (!ok) throw std::runtime_error(message);
}

std::vector<uint8_t> MakeFixture(size_t bytes, uint32_t seed) {
    std::vector<uint8_t> data(bytes);
    uint32_t state = seed;
    for (size_t i = 0; i < bytes; ++i) {
        state = state * 1664525u + 1013904223u;   // 确定性伪随机，便于复现
        data[i] = static_cast<uint8_t>(state >> 24);
    }
    return data;
}

void WriteFile(const std::filesystem::path &path, const std::vector<uint8_t> &data) {
    std::ofstream out(path, std::ios::binary | std::ios::trunc);
    out.write(reinterpret_cast<const char *>(data.data()),
              static_cast<std::streamsize>(data.size()));
}

// 用大块读读出 [offset, offset+bytes) 并与真值比对。
void ExpectRange(fastllm::StreamingBulkReader &reader,
                 const std::vector<uint8_t> &truth,
                 uint64_t offset, uint64_t bytes,
                 const char *what) {
    const uint8_t *got = reader.ReadRange(offset, bytes);
    Check(got != nullptr, what);
    Check(std::memcmp(got, truth.data() + offset, static_cast<size_t>(bytes)) == 0, what);
}

}  // namespace

int main() {
    try {
        const std::filesystem::path fileA = "p2-bulk-reader-fixture-a-20261002.bin";
        const std::filesystem::path fileB = "p2-bulk-reader-fixture-b-20261002.bin";
        const size_t fixtureBytes = 4u * 1024u * 1024u;   // 4 MiB
        const std::vector<uint8_t> dataA = MakeFixture(fixtureBytes, 0x12345678u);
        const std::vector<uint8_t> dataB = MakeFixture(fixtureBytes, 0x9abcdef0u);
        WriteFile(fileA, dataA);
        WriteFile(fileB, dataB);

        // 块大小 64 KiB，远小于 fixture，用于逼出多次"预读-切片"循环。
        const uint64_t block = 64u * 1024u;
        fastllm::StreamingBulkReader readerA(block);
        fastllm::StreamingBulkReader readerB(block);
        readerA.SetFileName(fileA.string());
        readerB.SetFileName(fileB.string());
        Check(readerA.Capacity() == block, "reader did not accept the requested block size");

        // (1)+(4) 顺序推进，累计远超一块（每次请求都 ≤ 一块，符合"单张量 ≤ 缓冲"的现实）。
        uint64_t offset = 0;
        const uint64_t stepSizes[] = {1, 7, 4096, 60000, 33, 1024, 32768, 65536,
                                      12345, 5, 40000, 20000};
        for (uint64_t step : stepSizes) {
            if (offset + step > fixtureBytes) break;
            ExpectRange(readerA, dataA, offset, step, "sequential bulk read changed bytes");
            offset += step;
        }
        Check(offset > block * 3, "fixture was not large enough to span several windows");
        Check(fastllm::GetBulkReadMetrics().refills.load() > 4,
              "sequential reads did not produce several window refills");

        // (2) 命中缓冲：窗口内的小段读不得再读盘（用 refills 计数证明）。
        {
            const uint64_t refillsBefore = fastllm::GetBulkReadMetrics().refills.load();
            ExpectRange(readerA, dataA, 1u << 20, 60000, "window-filling bulk read changed bytes");
            const uint64_t refillsAfterFill = fastllm::GetBulkReadMetrics().refills.load();
            Check(refillsAfterFill > refillsBefore, "window-filling read did not refill the buffer");
            ExpectRange(readerA, dataA, (1u << 20) + 1, 4096, "cached bulk read changed bytes");
            ExpectRange(readerA, dataA, (1u << 20) + 60000 - 1024, 1024, "cached tail read changed bytes");
            Check(fastllm::GetBulkReadMetrics().refills.load() == refillsAfterFill,
                  "a read inside the cached window re-read the file");
        }

        // (3) 回退读（窗口起点之前的区间）必须重读，字节仍一致。
        ExpectRange(readerA, dataA, 4096, 8192, "backward bulk read changed bytes");

        // (5) 单张量大于一块 → 必须拒绝，交由调用方回落（真实张量都 ≤ 64 MiB）。
        Check(readerA.ReadRange(0, block + 1) == nullptr,
              "reader accepted a tensor larger than its block");

        // (5b) 回归防线：真实文件的形态是"一块里塞很多个小张量"。
        // 若重读时只读"恰好够用"而不是读满一块，就会退化成每张量一次读
        // （实测过 refills=1536/hits=0，完全失去预读收益）。这里必须看到命中。
        {
            const uint64_t refillsBefore = fastllm::GetBulkReadMetrics().refills.load();
            const uint64_t hitsBefore = fastllm::GetBulkReadMetrics().bulkHits.load();
            uint64_t probe = 2u << 20;                     // 2 MiB 处，距上一窗口起点很远 → 触发一次重读
            const uint64_t small = 512;
            ExpectRange(readerA, dataA, probe, small, "many-small-tensors first read changed bytes");
            for (int i = 1; i <= 20; ++i) {
                ExpectRange(readerA, dataA, probe + static_cast<uint64_t>(i) * small, small,
                            "many-small-tensors cached read changed bytes");
            }
            const uint64_t hitsAfter = fastllm::GetBulkReadMetrics().bulkHits.load();
            const uint64_t refillsAfter = fastllm::GetBulkReadMetrics().refills.load();
            Check(hitsAfter - hitsBefore >= 20,
                  "reads of many small tensors did not hit the cached window");
            Check(refillsAfter - refillsBefore <= 1,
                  "reads of many small tensors caused more than one refill");
        }

        // (6) 两个文件交错读：A/B 各自推进，互不串扰（第二条是纯命中路径）。
        ExpectRange(readerA, dataA, 200000, 60000, "interleaved A read changed bytes");
        ExpectRange(readerB, dataB, 200000, 60000, "interleaved B read changed bytes");
        ExpectRange(readerA, dataA, 201000, 4096, "interleaved A cached read changed bytes");
        ExpectRange(readerB, dataB, 201000, 4096, "interleaved B cached read changed bytes");

        // 缺文件 → 拒绝而不是崩溃。
        fastllm::StreamingBulkReader missing(block);
        missing.SetFileName(fileA.string() + ".missing");
        Check(missing.ReadRange(0, 1024) == nullptr, "missing file was accepted");

        // (7) 块大小解析。
        Check(fastllm::StreamingBulkReader::ResolveBulkBytes() == 64ULL * 1024ULL * 1024ULL,
              "default bulk block is not 64 MiB");
        ::setenv("FASTLLM_LOAD_BULK_BYTES", "1048576", 1);
        Check(fastllm::StreamingBulkReader::ResolveBulkBytes() == 1048576ULL,
              "explicit bulk block was ignored");
        ::setenv("FASTLLM_LOAD_BULK_BYTES", "1024", 1);       // 过小 → 回落默认
        Check(fastllm::StreamingBulkReader::ResolveBulkBytes() == 64ULL * 1024ULL * 1024ULL,
              "too-small bulk block did not fall back");
        ::unsetenv("FASTLLM_LOAD_BULK_BYTES");

        // 默认构造必须是"关闭"状态下的安全值，且启用开关默认关闭。
        fastllm::StreamingBulkReader defaultReader;
        Check(defaultReader.Capacity() == 64ULL * 1024ULL * 1024ULL,
              "default reader block is not 64 MiB");
        Check(!fastllm::BulkReadEnabled(), "bulk read must be disabled by default");

        std::error_code ignored;
        std::filesystem::remove(fileA, ignored);
        std::filesystem::remove(fileB, ignored);
        std::cout << "PASS bulk sequential read returns byte-identical data and falls back safely\n";
        return 0;
    } catch (const std::exception &error) {
        std::cerr << error.what() << '\n';
        return 1;
    }
}
