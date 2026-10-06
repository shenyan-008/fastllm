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

    // A hot hit must survive even when it was released after the cold leaf.
    // Release order is not use order (background copies finish independently).
    {
        PagedCacheManager lru;
        lru.type = PagedCacheManager::PAGED_CACHE_MANAGER_TYPE_KV_CACHE;
        lru.pageLen = 4;
        lru.SetMaxPages(2);
        const int hot = lru.GetUnusedPageIndex(true);
        const int cold = lru.GetUnusedPageIndex(true);
        const std::vector<int> hotTokens{1, 2, 3, 4};
        lru.Record(hotTokens, {hot});
        lru.Record({5, 6, 7, 8}, {cold});
        lru.ReleasePageIndex(cold);
        lru.ReleasePageIndex(hot);
        std::vector<int> hit;
        lru.Query(hotTokens, hit, nullptr, nullptr, true);
        lru.ReleasePageIndices(hit);
        const int victim = lru.GetUnusedPageIndex(true);
        Require(victim == cold, "eviction discarded the recently used GPU prefix");
        lru.ReleasePageIndex(victim);
    }
    // An unpinned ancestor cannot invalidate a pinned descendant's mapping.
    {
        PagedCacheManager pinned;
        pinned.type = PagedCacheManager::PAGED_CACHE_MANAGER_TYPE_KV_CACHE;
        pinned.pageLen = 4;
        pinned.SetMaxPages(2);
        const int parent = pinned.GetUnusedPageIndex(true);
        const int child = pinned.GetUnusedPageIndex(true);
        const std::vector<int> tokens{1, 2, 3, 4, 5, 6, 7, 8};
        pinned.Record(tokens, {parent, child});
        pinned.ReleasePageIndex(parent);
        const int victim = pinned.GetUnusedPageIndex(true);
        Require(victim == parent && pinned.pageRefCount[child] == 1 &&
                    pinned.pageToTrieNode.count(child) == 1,
                "ancestor eviction invalidated an active descendant");
        pinned.Record(tokens, {victim, child});
        std::vector<int> restored;
        pinned.Query(tokens, restored);
        Require(restored == std::vector<int>({victim, child}),
                "reinserted ancestor lost the protected descendant");
        pinned.ReleasePageIndex(victim);
        pinned.ReleasePageIndex(child);
    }
    std::cout << "T0 GPU hot-prefix LRU/pinned-descendant ownership: PASS\n";
    std::cout << "T0 page backup ownership/context/media identity: PASS\n";
}
