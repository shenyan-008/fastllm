#include "fastllm.h"

#include <iostream>
#include <stdexcept>
#include <vector>

using namespace fastllm;

static void Require(bool value, const char *message) {
    if (!value) throw std::runtime_error(message);
}

int main() {
    // No CUDA allocations: exercise the real page allocator/trie only.
    PagedCacheManager manager;
    manager.type = PagedCacheManager::PAGED_CACHE_MANAGER_TYPE_KV_CACHE;
    manager.pageLen = 4;
    manager.SetMaxPages(3);
    const std::vector<int> prefix{1, 2, 3, 4};
    int source = manager.GetUnusedPageIndex(true);
    int callbacks = 0;
    manager.onRecordPage = [&](int id, uint64_t hash) {
        Require(id == source, "record callback did not identify its physical page");
        Require(hash == PagedCacheManager::HashTokenPrefixPage(0, prefix.data(), 4),
                "record callback identity differs from lookup identity");
        ++callbacks;
        // Record owns the mutex. PickLocked is the prepare_store lease.
        manager.PickLocked(std::vector<int>{id});
    };
    manager.Record(prefix, {source});
    manager.onRecordPage = {};
    manager.ReleasePageIndex(source); // Request ends; copy still owns the page.
    Require(callbacks == 1 && manager.pageRefCount[source] == 1,
            "request release also released the in-flight backup");
    int a = manager.GetUnusedPageIndex(true);
    int b = manager.GetUnusedPageIndex(true);
    Require(a != source && b != source, "allocator overwrote an in-flight source");
    manager.Record({5, 6, 7, 8}, {a});
    manager.Record({9, 10, 11, 12}, {b});
    manager.ReleasePageIndex(a);
    manager.ReleasePageIndex(b);
    int reclaimed = manager.GetUnusedPageIndex(true);
    Require(reclaimed != source, "eviction reclaimed a pinned source");
    std::vector<int> found;
    manager.Query(prefix, found);
    Require(found == std::vector<int>{source}, "eviction removed the leased prefix");
    manager.ReleasePageIndex(reclaimed);
    manager.ReleasePageIndex(source); // Worker complete_store.
    Require(manager.pageRefCount[source] == 0 && manager.triePagesSet.count(source),
            "completed backup did not return its source to eviction eligibility");
    manager.Query(prefix, found, nullptr, nullptr, true);
    Require(found == std::vector<int>{source} && manager.pageRefCount[source] == 1,
            "lookup did not atomically acquire its read protection");
    const auto epoch = manager.evictionEpoch;
    std::vector<int> spare;
    for (;;) {
        int id = manager.GetUnusedPageIndex(true, true);
        if (id < 0) break;
        spare.push_back(id);
    }
    Require(manager.evictionEpoch == epoch && manager.pageRefCount[source] == 1,
            "background allocation displaced the primary prefix cache");
    manager.ReleasePageIndices(spare);
    manager.ReleasePageIndices(found);

    const int page[]{17, 18, 19, 20};
    const int left[]{1, 1, 1, 1}, right[]{2, 2, 2, 2};
    auto leftHash = PagedCacheManager::HashTokenPrefixPage(0, left, 4);
    auto rightHash = PagedCacheManager::HashTokenPrefixPage(0, right, 4);
    Require(PagedCacheManager::HashTokenPrefixPage(leftHash, page, 4) !=
            PagedCacheManager::HashTokenPrefixPage(rightHash, page, 4),
            "same token page under different context collided");
    auto mediaHash = PagedCacheManager::HashTokenPrefixPage(0, left, 4, "image-A");
    Require(PagedCacheManager::HashTokenPrefixPage(leftHash, page, 4) !=
            PagedCacheManager::HashTokenPrefixPage(mediaHash, page, 4),
            "preceding media identity was lost");
    const int zero[]{0, 0, 0, 0};
    auto zeroHash = PagedCacheManager::HashTokenPrefixPage(0, zero, 4);
    Require(zeroHash != PagedCacheManager::HashTokenPrefixPage(zeroHash, zero, 4),
            "different prefix lengths shared an identity");
    std::cout << "T0 page backup ownership/context/media identity: PASS\n";
}
