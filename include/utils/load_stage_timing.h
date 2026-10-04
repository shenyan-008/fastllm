#pragma once

// 加载阶段的默认关闭分段计时（用于定位耗时大头，不改变任何行为）。
//
// 开关：FASTLLM_LOAD_TIMING=1 才启用；未设置 / "0" → 全部为无副作用的空操作。
// 计时只在加载结束时打印一行摘要，便于与既有基线对比。

#include <atomic>
#include <chrono>
#include <cstdint>
#include <cstdio>
#include <cstdlib>

namespace fastllm {

struct LoadStageTiming {
    // 各阶段内部的"数据面"耗时（累加、跨线程原子）
    std::atomic<uint64_t> bufferTotalUs{0};   // 5 个 CreateBuffer* 方法的总耗时
    std::atomic<uint64_t> fileIoUs{0};        // 其中 fopen/fseek/fread/fclose 的耗时
    std::atomic<uint64_t> bufferConvertUs{0}; // 其中数值格式转换（ConvertDataType）的耗时
    std::atomic<uint64_t> bufferPackUs{0};    // 其中 NVFP4 逐元素打包循环的耗时
    std::atomic<uint64_t> uploadUs{0};        // 权重上传到显卡（PrepareThreadTpWeights）总耗时
    std::atomic<uint64_t> uploadCpuUs{0};     // 其中 CPU 侧切分/复制（CopyFrom）的耗时
    std::atomic<uint64_t> uploadH2dUs{0};     // 其中真正往显卡搬（ToDevice CUDA）的耗时
    std::atomic<uint64_t> uploadSplitUs{0};   // 其中 TP 切分（SplitMultiCudaWeight）的耗时
    std::atomic<uint64_t> uploadRepackUs{0};  // 其中 NVFP4 专家重排（PrepareNVFP4E4M3Moe）的耗时
    std::atomic<uint64_t> bufferAllocUs{0};   // CreateBuffer* 里"申请/释放内存"的耗时
    std::atomic<uint64_t> splitCalls{0};      // SplitMultiCudaWeight 被调用次数
    std::atomic<uint64_t> splitSegments{0};   // 其中一共发起多少段拷贝
    std::atomic<uint64_t> splitBytes{0};      // 其中一共搬多少字节（各 rank 分片之和）
    std::atomic<uint64_t> splitAllocUs{0};    // 其中"给每个 rank 分配显存"的耗时
    std::atomic<uint64_t> splitPeerUs{0};     // 其中"跨卡互访使能"的耗时
    std::atomic<uint64_t> bufferCalls{0};
    // 五个 CreateBuffer* 方法各自被调用次数与耗时（用于定位 91 秒到底在哪个方法里）
    std::atomic<uint64_t> callsCreateBuffer{0},   usCreateBuffer{0};
    std::atomic<uint64_t> callsWithScale{0},      usWithScale{0};
    std::atomic<uint64_t> callsAwq{0},            usAwq{0};
    std::atomic<uint64_t> callsInt4Group{0},      usInt4Group{0};
    std::atomic<uint64_t> callsAffineInt4{0},     usAffineInt4{0};
    std::atomic<uint64_t> uploadCalls{0};

    // 顶层阶段时间戳（从 CreateLLMModelFromHF 进入算起，毫秒）
    std::atomic<uint64_t> tHeadersMs{0};      // 206 个文件头解析完毕 + SafeTensors 构造完成
    std::atomic<uint64_t> tSortedNamesMs{0};  // GetSortedItemNames 完成
    std::atomic<uint64_t> tTensorMapMs{0};    // GetTensorMap 完成
    std::atomic<uint64_t> tFilterMs{0};       // tensorMap 过滤完成
    std::atomic<uint64_t> tPrepareMs{0};      // 类型解析（weights_prepare 循环）完成
    std::atomic<uint64_t> tLoadMs{0};         // 主加载循环（线程 join）完成
    std::atomic<uint64_t> tStartMs{0};        // 函数入口
};

// 单一全局实例：定义在 src/model.cpp。放在头文件里用 inline+static 会导致
// "同一份代码被编进两个构建目标时各有一份实例"（本项目 fastllm 与 fastllm_tools
// 都编了 fastllm-multicuda.cu），计数会写进另一份实例，读数变 0。
LoadStageTiming &GetLoadStageTiming();

inline bool LoadStageTimingEnabled() {
    static const bool enabled = [] {
        const char *env = std::getenv("FASTLLM_LOAD_TIMING");
        return env != nullptr && env[0] != '\0' && env[0] != '0';
    }();
    return enabled;
}

inline uint64_t LoadNowMs() {
    using namespace std::chrono;
    return static_cast<uint64_t>(
        duration_cast<milliseconds>(steady_clock::now().time_since_epoch()).count());
}

inline void MarkLoadStage(std::atomic<uint64_t> &slot) {
    if (!LoadStageTimingEnabled()) return;
    slot.store(LoadNowMs(), std::memory_order_relaxed);
}

// 把一个作用域的耗时累加到指定计数器（仅在启用时计时）。
class ScopedLoadTimer {
public:
    explicit ScopedLoadTimer(std::atomic<uint64_t> &sinkUs)
        : sink_(sinkUs), active_(LoadStageTimingEnabled()) {
        if (active_) {
            start_ = std::chrono::steady_clock::now();
        }
    }
    ~ScopedLoadTimer() {
        if (!active_) return;
        const auto end = std::chrono::steady_clock::now();
        sink_.fetch_add(
            static_cast<uint64_t>(
                std::chrono::duration_cast<std::chrono::microseconds>(end - start_).count()),
            std::memory_order_relaxed);
    }
    ScopedLoadTimer(const ScopedLoadTimer &) = delete;
    ScopedLoadTimer &operator=(const ScopedLoadTimer &) = delete;

private:
    std::atomic<uint64_t> &sink_;
    bool active_;
    std::chrono::steady_clock::time_point start_{};
};

inline void PrintLoadStageTiming() {
    auto &t = GetLoadStageTiming();
    const uint64_t start = t.tStartMs.load(std::memory_order_relaxed);
    auto rel = [&](std::atomic<uint64_t> &slot) -> long long {
        const uint64_t v = slot.load(std::memory_order_relaxed);
        return v == 0 ? -1 : static_cast<long long>(v - start);
    };
    std::printf(
        "[Fastllm] load stage timing (enabled=%d): headers=%lldms sorted=%lldms tensorMap=%lldms "
        "filter=%lldms prepare=%lldms load=%lldms | "
        "buffer_calls=%llu buffer_total=%llu us file_io=%llu us convert=%llu us "
        "pack=%llu us alloc_other=%lld us | "
        "upload_calls=%llu upload=%llu us upload_cpu_split=%llu us upload_h2d=%llu us "
        "upload_split=%llu us upload_repack=%llu us buffer_alloc=%llu us | "
        "split_calls=%llu split_segments=%llu split_bytes=%llu avg_seg_bytes=%llu "
        "split_alloc=%llu us split_peer=%llu us "
        "split_copy_other=%lld us | "
        "CB=%llu/%llu us WS=%llu/%llu us AWQ=%llu/%llu us I4=%llu/%llu us AI4=%llu/%llu us.\n",
        LoadStageTimingEnabled() ? 1 : 0,
        rel(t.tHeadersMs), rel(t.tSortedNamesMs), rel(t.tTensorMapMs), rel(t.tFilterMs),
        rel(t.tPrepareMs), rel(t.tLoadMs),
        (unsigned long long)t.bufferCalls.load(std::memory_order_relaxed),
        (unsigned long long)t.bufferTotalUs.load(std::memory_order_relaxed),
        (unsigned long long)t.fileIoUs.load(std::memory_order_relaxed),
        (unsigned long long)t.bufferConvertUs.load(std::memory_order_relaxed),
        (unsigned long long)t.bufferPackUs.load(std::memory_order_relaxed),
        (long long)(t.bufferTotalUs.load(std::memory_order_relaxed) -
                    t.fileIoUs.load(std::memory_order_relaxed) -
                    t.bufferConvertUs.load(std::memory_order_relaxed) -
                    t.bufferPackUs.load(std::memory_order_relaxed)),
        (unsigned long long)t.uploadCalls.load(std::memory_order_relaxed),
        (unsigned long long)t.uploadUs.load(std::memory_order_relaxed),
        (unsigned long long)t.uploadCpuUs.load(std::memory_order_relaxed),
        (unsigned long long)t.uploadH2dUs.load(std::memory_order_relaxed),
        (unsigned long long)t.uploadSplitUs.load(std::memory_order_relaxed),
        (unsigned long long)t.uploadRepackUs.load(std::memory_order_relaxed),
        (unsigned long long)t.bufferAllocUs.load(std::memory_order_relaxed),
        (unsigned long long)t.splitCalls.load(std::memory_order_relaxed),
        (unsigned long long)t.splitSegments.load(std::memory_order_relaxed),
        (unsigned long long)t.splitBytes.load(std::memory_order_relaxed),
        (unsigned long long)(t.splitSegments.load(std::memory_order_relaxed) == 0 ? 0 :
            t.splitBytes.load(std::memory_order_relaxed) / t.splitSegments.load(std::memory_order_relaxed)),
        (unsigned long long)t.splitAllocUs.load(std::memory_order_relaxed),
        (unsigned long long)t.splitPeerUs.load(std::memory_order_relaxed),
        (long long)(t.uploadSplitUs.load(std::memory_order_relaxed) -
                    t.splitAllocUs.load(std::memory_order_relaxed) -
                    t.splitPeerUs.load(std::memory_order_relaxed)),
        (unsigned long long)t.callsCreateBuffer.load(std::memory_order_relaxed),
        (unsigned long long)t.usCreateBuffer.load(std::memory_order_relaxed),
        (unsigned long long)t.callsWithScale.load(std::memory_order_relaxed),
        (unsigned long long)t.usWithScale.load(std::memory_order_relaxed),
        (unsigned long long)t.callsAwq.load(std::memory_order_relaxed),
        (unsigned long long)t.usAwq.load(std::memory_order_relaxed),
        (unsigned long long)t.callsInt4Group.load(std::memory_order_relaxed),
        (unsigned long long)t.usInt4Group.load(std::memory_order_relaxed),
        (unsigned long long)t.callsAffineInt4.load(std::memory_order_relaxed),
        (unsigned long long)t.usAffineInt4.load(std::memory_order_relaxed));
    std::fflush(stdout);
}

}  // namespace fastllm
