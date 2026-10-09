#include "utils/prefix_cache_page_ledger.h"

#include <cassert>
#include <stdexcept>
#include <memory>
#include <thread>
#include <vector>

#ifdef assert
#undef assert
#endif
#define assert(condition) \
    do { if (!(condition)) throw std::runtime_error("page ledger assertion failed: " #condition); } while (0)

using namespace fastllm;

namespace {
PrefixCachePageIdentity Page(const char *stream, uint64_t ordinal, const char *parent,
                             const char *hash) {
    PrefixCachePageIdentity id;
    id.model = "qwen3.5";
    id.family = "qwen3.5";
    id.provenance = "input-prefix";
    id.dtype = "bf16";
    id.layout = "paged-kv-v4";
    id.media = stream;
    id.parentHash = parent;
    id.pageHash = hash;
    id.layer = 4;
    id.side = "kv";
    id.rank = 0;
    id.pageOrdinal = ordinal;
    return id;
}

void TestReclaimAndPromotion() {
    PrefixCachePageLedger ledger;
    const auto page = Page("text", 1, "", "page-1");
    int manager = 0;
    assert(ledger.ObserveL1(page, &manager, 7, 3));

    auto held = ledger.AcquireRuntime(page);
    assert(held.Valid());
    assert(!ledger.BeginReclaim(page, 1).Valid());
    assert(ledger.ReleaseRuntime(held));

    auto reclaim = ledger.BeginReclaim(page, 1);
    assert(reclaim.Valid());
    auto stale = reclaim;
    stale.serial++;
    assert(!ledger.CommitL2(stale, 0x101));
    assert(ledger.CommitL2(reclaim, 0x101));

    PrefixCachePageSnapshot snapshot;
    assert(ledger.Snapshot(page, snapshot));
    assert(snapshot.runtimeTier == PrefixCacheRuntimeTier::L2);
    assert(snapshot.l1Page == -1);
    assert(snapshot.l2HostAllocation == 0x101);

    auto promotion = ledger.BeginPromotion(page);
    assert(promotion.Valid());
    assert(!ledger.BeginPromotion(page).Valid());
    assert(ledger.CommitL1(promotion, &manager, 9, 4));
    assert(ledger.Snapshot(page, snapshot));
    assert(snapshot.runtimeTier == PrefixCacheRuntimeTier::L1);
    assert(snapshot.l2HostAllocation == 0);
}

void TestFailedMigrationIsQuarantined() {
    PrefixCachePageLedger ledger;
    const auto page = Page("failure", 1, "", "failed-page");
    int manager = 0;
    assert(ledger.ObserveL1(page, &manager, 1, 1));
    auto reclaim = ledger.BeginReclaim(page, 17);
    assert(reclaim.Valid());
    assert(ledger.FailMigration(reclaim, "D2H event failed"));
    assert(!ledger.BeginReclaim(page, 18).Valid());
    PrefixCachePageSnapshot snapshot;
    assert(ledger.Snapshot(page, snapshot));
    assert(snapshot.failureQuarantined);
    assert(snapshot.runtimeTier == PrefixCacheRuntimeTier::MIGRATING);
    assert(snapshot.l1Page == 1); // failed migration retains the source owner
}

void TestDurableRootsAndFifo() {
    PrefixCachePageLedger ledger;
    int manager = 0;
    const auto page = Page("shared", 1, "", "shared-page");
    assert(ledger.ObserveL1(page, &manager, 3, 1));
    auto reclaim = ledger.BeginReclaim(page, 1);
    assert(reclaim.Valid() && ledger.CommitL2(reclaim, 11));

    assert(ledger.RegisterCheckpoint("root-old", "identity", {page}, 10) != 0);
    PrefixCachePageLedger::CheckpointSnapshot root;
    assert(ledger.Checkpoint("root-old", root));
    assert(ledger.FinishCheckpoint("root-old", "identity", root.generation, true));
    assert(ledger.RegisterCheckpoint("root-new", "identity", {page}, 20) != 0);
    assert(ledger.Checkpoint("root-new", root));
    assert(ledger.FinishCheckpoint("root-new", "identity", root.generation, true));

    assert(ledger.CanEvictL2(page));
    assert(ledger.OldestEvictableCheckpoint() == "root-old");
    assert(ledger.EraseCheckpoint("root-old", "identity"));
    assert(ledger.CanEvictL2(page)); // root-new still makes the page durable
    assert(ledger.EraseCheckpoint("root-new", "identity"));
    assert(!ledger.CanEvictL2(page));

    // A failed write must be observable and must not masquerade as durable.
    const auto failed = Page("failed-root", 1, "", "failed-root-page");
    assert(ledger.RegisterCheckpoint("root-failed", "identity", {failed}, 30) != 0);
    assert(ledger.Checkpoint("root-failed", root));
    assert(ledger.FinishCheckpoint("root-failed", "identity", root.generation, false, "disk error"));
    PrefixCachePageSnapshot failedSnapshot;
    assert(ledger.Snapshot(failed, failedSnapshot));
    assert(failedSnapshot.durableState == PrefixCacheDurableState::FAILED);
}

void TestLongestCandidateDirectRestore() {
    const auto first = Page("candidate", 1, "", "candidate-1");
    const auto second = Page("candidate", 2, "candidate-1", "candidate-2");
    PrefixCacheCandidate l2;
    l2.tier = PrefixCacheCandidateTier::L2;
    l2.tokens = 131072;
    l2.complete = l2.contiguous = l2.identityValid = true;
    l2.pages = {first};
    PrefixCacheCandidate l3 = l2;
    l3.tier = PrefixCacheCandidateTier::L3;
    l3.tokens = 157696;
    l3.pages = {first, second};
    PrefixCacheSelection selection;
    assert(SelectLongestPrefix({l2, l3}, selection));
    assert(selection.valid && selection.tokens == 157696);
    assert(selection.directToL1 && !selection.promoteL2);
    assert(selection.tier == PrefixCacheCandidateTier::L3);
}

void TestConcurrentReadLease() {
    PrefixCachePageLedger ledger;
    const auto page = Page("concurrent", 1, "", "concurrent-page");
    int manager = 0;
    assert(ledger.ObserveL1(page, &manager, 1, 1));
    std::vector<std::thread> workers;
    for (int i = 0; i < 8; ++i) {
        workers.emplace_back([&ledger, &page]() {
            for (int n = 0; n < 100; ++n) {
                auto token = ledger.AcquireRuntime(page);
                assert(token.Valid());
                assert(ledger.ReleaseRuntime(token));
            }
        });
    }
    for (auto &worker : workers) worker.join();
    assert(ledger.BeginReclaim(page, 1).Valid());
}

void TestAtomicMultiPoolAdoption() {
    PrefixCachePageLedger ledger;
    int managerA = 0, managerB = 0;
    auto first = Page("batch", 0, "", "batch-0");
    auto second = Page("batch", 1, "batch-0", "batch-1");
    second.layer = 5;
    second.side = "value";
    second.rank = 1;
    assert(ledger.ObserveL1(first, &managerA, 1, 1));
    assert(ledger.ObserveL1(second, &managerB, 2, 1));
    auto reclaimA = ledger.BeginReclaim(first, 10);
    auto reclaimB = ledger.BeginReclaim(second, 11);
    assert(reclaimA.Valid() && reclaimB.Valid());
    assert(ledger.CommitL2(reclaimA, 101));
    assert(ledger.CommitL2(reclaimB, 102));
    auto promoteA = ledger.BeginPromotion(first);
    auto promoteB = ledger.BeginPromotion(second);
    assert(promoteA.Valid() && promoteB.Valid());

    auto staleB = promoteB;
    ++staleB.serial;
    std::vector<PrefixCachePageLedger::L1Adoption> failed = {
        {first, promoteA, &managerA, 21, 2, {}, {}},
        {second, staleB, &managerB, 22, 2, {}, {}}};
    assert(!ledger.CommitL1Batch(failed));
    PrefixCachePageSnapshot snapshot;
    assert(ledger.Snapshot(first, snapshot));
    assert(snapshot.runtimeTier == PrefixCacheRuntimeTier::MIGRATING);
    assert(ledger.Snapshot(second, snapshot));
    assert(snapshot.runtimeTier == PrefixCacheRuntimeTier::MIGRATING);

    std::vector<PrefixCachePageLedger::L1Adoption> committed = {
        {first, promoteA, &managerA, 21, 2, {}, {}},
        {second, promoteB, &managerB, 22, 2, {}, {}}};
    assert(ledger.CommitL1Batch(committed));
    assert(ledger.Snapshot(first, snapshot));
    assert(snapshot.runtimeTier == PrefixCacheRuntimeTier::L1 && snapshot.l1Page == 21);
    assert(ledger.Snapshot(second, snapshot));
    assert(snapshot.runtimeTier == PrefixCacheRuntimeTier::L1 && snapshot.l1Page == 22);

    // Two logical pages must never claim the same physical manager/page pair.
    std::vector<PrefixCachePageLedger::L1Adoption> duplicateOwner = {
        {first, {}, &managerA, 21, 3, {}, {}},
        {second, {}, &managerA, 21, 3, {}, {}}};
    assert(!ledger.CommitL1Batch(duplicateOwner));
}
} // namespace

int main() {
    TestReclaimAndPromotion();
    TestFailedMigrationIsQuarantined();
    TestDurableRootsAndFifo();
    TestLongestCandidateDirectRestore();
    TestConcurrentReadLease();
    TestAtomicMultiPoolAdoption();
    return 0;
}
