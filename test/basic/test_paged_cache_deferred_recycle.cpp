#include "fastllm.h"

#include <iostream>
#include <stdexcept>
#include <vector>

using namespace fastllm;

static void Require(bool value, const char *message) {
    if (!value) throw std::runtime_error(message);
}

static void FillTrie(PagedCacheManager &manager, int pages,
                     const std::vector<std::string> &extra) {
    std::vector<int> ids;
    for (int i = 0; i < pages; ++i) {
        const int page = manager.GetUnusedPageIndex(true);
        Require(page >= 0, "initial page allocation failed");
        ids.push_back(page);
    }
    std::vector<int> tokens(pages * manager.pageLen);
    for (int i = 0; i < (int)tokens.size(); ++i) tokens[i] = i + 1;
    manager.Record(tokens, ids, &extra);
    manager.ReleasePageIndices(ids);
}

int main() {
    // A batched preflight must dispatch more than one migration while the
    // producer tickets remain outstanding.  No pending victim may be reused.
    PagedCacheManager manager;
    manager.type = PagedCacheManager::PAGED_CACHE_MANAGER_TYPE_KV_CACHE;
    manager.pageLen = 2;
    manager.SetMaxPages(5);
    std::vector<std::shared_ptr<PagedCacheManager::RecycleTicket>> pending;
    manager.onRecyclePage = [&](int page, uint64_t hash,
        const std::shared_ptr<PagedCacheManager::RecycleTicket> &ticket) {
        Require(page == ticket->pageIndex && hash == ticket->pageHash,
                "recycle callback metadata mismatch");
        pending.push_back(ticket); // simulated producer promise: not completed yet
    };
    manager.EnableDeferredRecycle();
    const auto producer = std::make_shared<int>(17);
    manager.recordProducerEvent = producer;
    FillTrie(manager, 4, {"rank0", "rank0", "rank0", "rank0"});
    // A later scheduling event must never replace a recorded victim's event.
    manager.recordProducerEvent = std::make_shared<int>(99);
    Require(manager.ReadyFreePageCount() == 1,
            "deferred ready count included trie pages");
    Require(!manager.PrepareFreePages(3),
            "preflight claimed pages before migration ownership completed");
    Require(pending.size() == 2, "batch preflight did not issue two tickets");
    const int firstPending = pending[0]->pageIndex;
    const int secondPending = pending[1]->pageIndex;
    Require(firstPending != secondPending, "two recycle tickets share a victim page");
    Require(pending[0]->generation > 0 && !pending[0]->extraKey.empty(),
            "ticket did not retain immutable node identity");
    Require(pending[0]->producerEvent == producer && pending[1]->producerEvent == producer,
            "recycle ticket used a later scheduling event");
    const int replacement = manager.GetUnusedPageIndex(true);
    Require(replacement >= 0 && replacement != firstPending && replacement != secondPending,
            "allocator reused an outstanding migration victim");
    bool capacityThrown = false;
    try {
        (void)manager.GetUnusedPageIndex(true);
    } catch (const std::runtime_error &) {
        capacityThrown = true;
    }
    Require(capacityThrown, "deferred shortage did not report capacity_unavailable");
    manager.CompleteRecyclePage(pending[0], true);
    manager.CompleteRecyclePage(pending[1], true);
    Require(pending[0]->terminal && pending[0]->success &&
            pending[1]->terminal && pending[1]->success,
            "successful recycle was not terminal");
    Require(manager.ReadyFreePageCount() >= 2,
            "successful migrations did not return pages to the ready pool");
    manager.CompleteRecyclePage(pending[0], true); // idempotent duplicate
    Require(manager.GetUnusedPageIndex(true) >= 0,
            "ready migrated page was not allocatable");

    // Tensor-parallel ranks own independent reserves.  A ticket on one rank
    // must never consume or satisfy the other rank's replacement page.
    PagedCacheManager rankA, rankB;
    std::shared_ptr<PagedCacheManager::RecycleTicket> rankTicketA, rankTicketB;
    auto prepareRank = [&](PagedCacheManager &rank, int tag,
                           std::shared_ptr<PagedCacheManager::RecycleTicket> &ticket) {
        rank.type = PagedCacheManager::PAGED_CACHE_MANAGER_TYPE_KV_CACHE;
        rank.pageLen = 2;
        rank.SetMaxPages(3);
        auto *ticketSlot = &ticket;
        rank.onRecyclePage = [ticketSlot](int, uint64_t,
            const std::shared_ptr<PagedCacheManager::RecycleTicket> &value) {
            *ticketSlot = value;
        };
        rank.EnableDeferredRecycle();
        FillTrie(rank, 2, {"rank" + std::to_string(tag), "rank" + std::to_string(tag)});
        Require(!rank.PrepareFreePages(2) && ticket,
                "rank preflight did not retain its own outstanding ticket");
    };
    prepareRank(rankA, 0, rankTicketA);
    prepareRank(rankB, 1, rankTicketB);
    Require(rankA.recycleReservePage >= 0 && rankB.recycleReservePage >= 0,
            "rank reserves were not kept independent");
    (void)rankA.GetUnusedPageIndex(true);
    (void)rankB.GetUnusedPageIndex(true);
    rankA.CompleteRecyclePage(rankTicketA, true);
    rankB.CompleteRecyclePage(rankTicketB, true);

    // A failed D2H must quarantine and retain the victim lease.  A duplicate
    // completion cannot turn the failed page into a reusable page.
    PagedCacheManager failed;
    failed.type = PagedCacheManager::PAGED_CACHE_MANAGER_TYPE_KV_CACHE;
    failed.pageLen = 2;
    failed.SetMaxPages(3);
    std::shared_ptr<PagedCacheManager::RecycleTicket> failedTicket;
    failed.onRecyclePage = [&](int page, uint64_t hash,
        const std::shared_ptr<PagedCacheManager::RecycleTicket> &ticket) {
        Require(page == ticket->pageIndex && hash == ticket->pageHash,
                "failed callback metadata mismatch");
        failedTicket = ticket;
    };
    failed.EnableDeferredRecycle();
    FillTrie(failed, 2, {"rank1", "rank1"});
    Require(!failed.PrepareFreePages(2) && failedTicket,
            "failed preflight did not issue a ticket");
    (void)failed.GetUnusedPageIndex(true); // consume the only reserve
    const int quarantined = failedTicket->pageIndex;
    failed.CompleteRecyclePage(failedTicket, false, "producer_not_ready");
    Require(failedTicket->terminal && !failedTicket->success &&
            failedTicket->failureReason == "producer_not_ready",
            "failed recycle terminal state was not retained");
    Require(failed.quarantinedRecyclePages.count(quarantined) != 0 &&
            failed.pageRefCount[quarantined] == 1,
            "failed victim was not quarantined with its lease");
    failed.CompleteRecyclePage(failedTicket, true);
    Require(failed.quarantinedRecyclePages.count(quarantined) != 0 &&
            failed.pageRefCount[quarantined] == 1,
            "duplicate completion resurrected a failed victim");

    std::cout << "Paged deferred recycle protocol: PASS\n";
    return 0;
}
