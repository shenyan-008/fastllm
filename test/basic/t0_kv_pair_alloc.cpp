// KVPAIR unit test: K/V paged-cache managers must hand out equal page ids while another thread releases
// K then V pages with a gap (the SSD D2H lease release pattern). Links against libfastllm_tools.so.
// Run without FASTLLM_PAGED_KV_PAIR_ALLOC (expect mismatches > 0: the race exists) and with
// FASTLLM_PAGED_KV_PAIR_ALLOC=1 (expect mismatches == 0 and pools equal at the end).
#include "fastllm.h"

#include <atomic>
#include <cstdio>
#include <cstdlib>
#include <thread>
#include <vector>

using namespace fastllm;

int main(int argc, char **argv) {
    const int iterations = argc > 1 ? std::atoi(argv[1]) : 200000;
    PagedCacheManager k, v;
    k.pageLen = v.pageLen = 16;
    k.SetMaxPages(64);
    v.SetMaxPages(64);
    PairPagedCacheManagers(&k, &v);
    const bool paired = k.pairPartner == &v;

    // Thread B holds a few pages like an SSD lease and releases K before V with a gap.
    std::atomic<bool> stop{false};
    std::atomic<long> leaseCycles{0};
    std::thread releaser([&] {
        while (!stop.load()) {
            int kp = k.GetUnusedPageIndex(true);
            int vp = v.GetUnusedPageIndex(true);
            std::this_thread::yield();
            k.ReleasePageIndex(kp);
            for (volatile int spin = 0; spin < 200; spin = spin + 1) {}
            v.ReleasePageIndex(vp);
            ++leaseCycles;
        }
    });

    long mismatches = 0, previewMismatches = 0;
    for (int i = 0; i < iterations; ++i) {
        int kp = k.GetUnusedPageIndex(true);
        int vp = v.GetUnusedPageIndex(true);
        if (kp != vp) ++mismatches;
        k.ReleasePageIndex(kp);
        v.ReleasePageIndex(vp);
        // Append-preview pattern (cudadevice CudaGenerateAppendPagedCacheBatchParamsOp): preview two ids on K,
        // let the releaser run, then allocate K,V,K,V; with pairing the handed-out ids must equal the preview.
        if (paired && (i % 4) == 0) {
            std::vector<int> preview;
            k.PairReserveForThread(2, preview);
            std::this_thread::yield();
            int k1 = k.GetUnusedPageIndex(true), v1 = v.GetUnusedPageIndex(true);
            int k2 = k.GetUnusedPageIndex(true), v2 = v.GetUnusedPageIndex(true);
            if (preview.size() != 2 || k1 != preview[0] || v1 != preview[0] || k2 != preview[1] || v2 != preview[1]) ++previewMismatches;
            k.ReleasePageIndex(k1); v.ReleasePageIndex(v1); k.ReleasePageIndex(k2); v.ReleasePageIndex(v2);
        }
    }
    stop = true;
    releaser.join();

    const std::string diff = k.PairDiff(v);
    std::printf("preview_mismatches=%ld\n", previewMismatches);
    std::printf("paired=%d iterations=%d lease_cycles=%ld mismatches=%ld pair_allocs=%llu consumed=%llu cancelled=%llu "
                "fallbacks=%llu reserved_left=%zu/%zu final_diff='%s'\n",
                paired ? 1 : 0, iterations, leaseCycles.load(), mismatches, k.pairAllocs + v.pairAllocs,
                k.pairConsumed + v.pairConsumed, k.pairCancelled + v.pairCancelled, k.pairFallbacks + v.pairFallbacks,
                k.pairReserved.size(), v.pairReserved.size(), diff.c_str());
    if (paired) {
        // free-list ORDER may differ under pairing (allocation searches a common page); sets must be equal
        const bool ok = mismatches == 0 && previewMismatches == 0 && (diff.empty() || diff == "free_order") && k.pairReserved.empty() && v.pairReserved.empty();
        std::printf("%s\n", ok ? "PASS" : "FAIL");
        return ok ? 0 : 1;
    }
    std::printf("%s (flag off: race %s)\n", "INFO", mismatches > 0 ? "reproduced" : "not hit");
    return 0;
}
