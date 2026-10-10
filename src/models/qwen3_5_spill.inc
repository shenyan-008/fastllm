// Local KV tiering adapter. Reuses PagedCacheManager for allocation/pinning.
// References: vLLM v1/kv_offload/base.py:252-334 (load/store protection),
// SGLang unified_radix_cache.py:880-899 (backup before demotion),
// LMCache storage_manager.py:437-461 (promote a lower-tier hit into the hot tier).
using Qwen35SpillKey = std::tuple<uint64_t, int, int, int>;

struct Qwen35SpilledPage {
    PrefixCachePageIdentity ledgerIdentity;
    uint64_t ledgerAllocation = 0;
    uint64_t lastUse = 0;
    DataType dataType = DataType::FLOAT16;
    int pageLen = 0, heads = 0, dim = 0;
    std::vector<uint8_t> hostBytes;
    std::list<Qwen35SpillKey>::iterator lruPosition;
    std::shared_ptr<Qwen35PrefixWriteStatus> writeStatus;
    // A promotion borrows this host owner until the GPU trie has adopted the
    // page.  L2 eviction must not reclaim an in-flight promotion.
    std::atomic<uint32_t> promotionRefs{0};
    // The host object is inserted before the ledger commit so the commit can
    // be performed without holding poolMutex. Keep it invisible to lookup
    // and eviction until that commit succeeds.
    std::atomic<bool> ledgerPublished{false};
    bool fromSSD = false;
};

struct Qwen35SpillTask {
    PagedCacheManager *manager = nullptr;
    Qwen35SpillKey key;
    int pageId = -1;
    int device = -1;
    std::shared_ptr<void> producerReady;
    std::shared_ptr<PagedCacheManager::RecycleTicket> recycleTicket;
    bool completeOnly = false;
    bool reject = false;
    std::shared_ptr<Qwen35PrefixWriteStatus> writeStatus;
    PrefixCachePageLedger::Lease ledgerLease;
    uint64_t ledgerAllocation = 0;
    PrefixCachePageIdentity ledgerIdentity;
};

struct Qwen35SpillState {
    Qwen3_5Model *ownerModel = nullptr;
    std::mutex poolMutex, queueMutex;
    std::condition_variable poolChanged;
    std::condition_variable queueCond;
    std::map<Qwen35SpillKey, std::shared_ptr<Qwen35SpilledPage>> pool;
    std::set<Qwen35SpillKey> pending;
    std::deque<Qwen35SpillTask> queue;
    std::set<PagedCacheManager*> managers;
    std::list<Qwen35SpillKey> lru;
    std::map<uint64_t, std::shared_ptr<Qwen35PrefixWriteStatus>> writeStatuses;
    std::vector<std::shared_ptr<void>> failedWriteOwners;
    std::mutex promoteMutex;
    std::map<int, void*> storeStreams, loadStreams;
    void *storeHost = nullptr, *loadHost = nullptr;
    size_t stagingBytes = 0;
    uint64_t bytes = 0, clock = 0;
    std::atomic<bool> stopping{false};
    std::atomic<bool> prefetchStopping{false};
    std::atomic<bool> directPublishActive{false};
    std::thread worker;
    std::map<uint64_t, PrefixCachePageLedger::Lease> ledgerReclaims;
    std::atomic<uint64_t> nextLedgerAllocation{1};
};

static PrefixCachePageIdentity Qwen35LedgerPageIdentity(
        Qwen3_5Model *model, PagedCacheManager *manager, int layer, int side, int rank,
        uint64_t pageHash, uint64_t parentHash, uint64_t ordinal,
        const std::string &extraKey = std::string()) {
    PrefixCachePageIdentity identity;
    const std::string runtimeNamespace = model ?
        (std::string("qwen3.5@") + std::to_string(reinterpret_cast<uintptr_t>(model))) :
        std::string("qwen3.5@unknown");
    identity.model = model && !model->pagedCacheModelIdentity.empty() ?
        model->pagedCacheModelIdentity : runtimeNamespace;
    identity.family = model && !model->pagedCacheFamilyIdentity.empty() ?
        model->pagedCacheFamilyIdentity : runtimeNamespace;
    // Preserve the complete media/provenance key.  A node key is semantic
    // identity metadata, not payload; collapsing it to a node/base bit would
    // allow two multimodal spans to alias the same runtime page.
    identity.provenance = extraKey.empty() ?
        "runtime-paged-kv:base" : std::string("runtime-paged-kv:") + extraKey;
    identity.dtype = manager ? GetDataTypeName(manager->dataType) : "unknown";
    if (model && !model->pagedCacheLayout.empty()) {
        identity.layout = model->pagedCacheLayout;
    } else if (manager && manager->dims.size() == 4) {
        identity.layout = "paged-kv-v4:" + std::to_string(manager->pageLen) + ":" +
            std::to_string(manager->dims[2]) + ":" + std::to_string(manager->dims[3]);
    } else {
        identity.layout = "paged-kv-v4:unknown";
    }
    // Empty extraKey is a real base/text namespace, not a missing identity.
    identity.media = extraKey.empty() ? "__base__" : extraKey;
    identity.parentHash = std::to_string(parentHash);
    identity.pageHash = std::to_string(pageHash);
    identity.layer = layer;
    identity.side = side == 0 ? "key" : "value";
    identity.rank = rank;
    identity.pageOrdinal = ordinal;
    (void)model;
    return identity;
}

static bool Qwen35SpillPageMatches(const Qwen35SpilledPage &page, PagedCacheManager *manager) {
    return manager != nullptr && manager->maxPages > 0 && manager->dims.size() == 4 &&
        page.dataType == manager->dataType && page.pageLen == manager->pageLen &&
        page.heads == manager->dims[2] && page.dim == manager->dims[3] &&
        page.hostBytes.size() == manager->GetBytes() / (size_t)manager->maxPages;
}

static bool Qwen35SpillPageUsable(const Qwen35SpilledPage &page,
                                   PagedCacheManager *manager) {
    // L2 is a runtime owner even while its durable write is pending; only
    // eviction requires a durable acknowledgement.  SSD read staging never
    // enters this pool, and legacy/import-tagged entries are rejected.
    return !page.fromSSD && page.ledgerPublished.load(std::memory_order_acquire) &&
        Qwen35SpillPageMatches(page, manager);
}

std::vector<PrefixCachePageIdentity> Qwen3_5Model::DescribePagedPrefixPages(
        const std::vector<int> &tokens, const std::vector<std::string> &keys,
        int length) const {
    std::vector<PrefixCachePageIdentity> result;
    const int pageLen = fastllm::GetPageLen();
    if (pageLen <= 0 || length <= 0 || length > (int)tokens.size() ||
        length % pageLen != 0) return result;
    const int pageCount = length / pageLen;
    if (!keys.empty() && (int)keys.size() < pageCount) return result;
    uint64_t hash = 0;
    for (int page = 0; page < pageCount; ++page) {
        const uint64_t parent = hash;
        hash = PagedCacheManager::HashTokenPrefixPage(
            hash, tokens.data() + page * pageLen, pageLen,
            keys.empty() ? std::string() : keys[page]);
        for (int layer = 0; layer < block_cnt; ++layer) {
            for (int side = 0; side < 2; ++side) {
                const auto refs = GetPagedKVCacheManagers(layer, side == 0);
                for (const auto &ref : refs) {
                    if (!ref.second) continue;
                    result.push_back(Qwen35LedgerPageIdentity(
                        const_cast<Qwen3_5Model *>(this), ref.second, layer, side,
                        ref.first, hash, parent, (uint64_t)page,
                        keys.empty() ? std::string() : keys[page]));
                }
            }
        }
    }
    return result;
}

// Caller holds poolMutex.  The expected pointer check prevents a late
// promotion from deleting a newer page with the same canonical key.
static bool Qwen35RemoveSpilledPageLocked(
        Qwen35SpillState &state, const Qwen35SpillKey &key,
        const std::shared_ptr<Qwen35SpilledPage> &expected = nullptr) {
    auto it = state.pool.find(key);
    if (it == state.pool.end() || (expected && it->second != expected)) return false;
    auto page = it->second;
    if (page->promotionRefs.load(std::memory_order_acquire) != 0) return false;
    const uint64_t removed = page->hostBytes.size();
    state.bytes = state.bytes >= removed ? state.bytes - removed : 0;
    state.lru.erase(page->lruPosition);
    state.pool.erase(it);
    if (Qwen35SpillStatsEnabled())
        Qwen35SpillStatsRef().poolBytes.fetch_sub(removed, std::memory_order_relaxed);
    state.poolChanged.notify_all();
    return true;
}

// Caller holds poolMutex. Payloads borrowed by a promotion remain alive via
// shared_ptr even if the LRU index drops them (vLLM prepare_load protection).
static bool Qwen35SpillEvictFor(Qwen35SpillState &state, uint64_t bytes) {
    const uint64_t limit = Qwen35L2HostKVPoolLimitBytes();
    if (limit == 0) return true;
    while (state.bytes + bytes > limit && !state.pool.empty()) {
        auto victim = std::find_if(state.lru.begin(), state.lru.end(), [&](const auto &key) {
            const auto &page = state.pool.at(key);
            // SGLang backup-before-demotion: an admitted write is not an ack.
            // Keep the recoverable prefix until its existing SSD COMMIT succeeds.
            return page->promotionRefs.load(std::memory_order_acquire) == 0 &&
                state.ownerModel && state.ownerModel->pagedPageLedger &&
                state.ownerModel->pagedPageLedger->CanEvictL2(page->ledgerIdentity);
        });
        if (victim == state.lru.end()) return false;
        auto oldest = state.pool.find(*victim);
        const auto eviction = state.ownerModel->pagedPageLedger->BeginEviction(
            oldest->second->ledgerIdentity);
        if (!eviction.Valid()) return false;
        if (!state.ownerModel->pagedPageLedger->CommitEviction(eviction)) return false;
        const uint64_t removed = oldest->second->hostBytes.size();
        state.bytes -= removed;
        state.pool.erase(oldest);
        state.lru.erase(victim);
        if (Qwen35SpillStatsEnabled()) {
            auto &stats = Qwen35SpillStatsRef();
            stats.poolBytes.fetch_sub(removed, std::memory_order_relaxed);
            stats.lruEvictedPages.fetch_add(1, std::memory_order_relaxed);
        }
    }
    return state.bytes + bytes <= limit;
}

static std::vector<std::shared_ptr<Qwen35PrefixWriteStatus>> Qwen35ProtectSpillPrefix(
        Qwen3_5Model *model, const std::vector<int> &tokens,
        const std::vector<std::string> &keys, int length) {
    std::vector<std::shared_ptr<Qwen35PrefixWriteStatus>> statuses;
    auto spill = model->pagedSpillState;
    if (!spill) return statuses;
    const int pageLen = fastllm::GetPageLen();
    uint64_t hash = 0;
    std::lock_guard<std::mutex> lock(spill->poolMutex);
    for (int p = 0; p < length / pageLen; ++p) {
        hash = PagedCacheManager::HashTokenPrefixPage(hash, tokens.data() + p * pageLen,
            pageLen, keys.empty() ? std::string() : keys.at(p));
        auto &entry = spill->writeStatuses[hash];
        auto status = entry;
        if (!status) { status = std::make_shared<Qwen35PrefixWriteStatus>(); entry = status; }
        // Record may have already copied this page before the complete linear
        // snapshot existed. Attach the same acknowledgement to that host copy.
        for (auto it = spill->pool.lower_bound({hash, INT_MIN, INT_MIN, INT_MIN});
             it != spill->pool.end() && std::get<0>(it->first) == hash; ++it)
            if (!it->second->writeStatus) it->second->writeStatus = status;
        statuses.push_back(std::move(status));
    }
    if (spill->writeStatuses.size() > 4096) {
        for (auto it = spill->writeStatuses.begin(); it != spill->writeStatuses.end();)
            if (it->second.use_count() == 1 && it->second->state.load() == 1)
                it = spill->writeStatuses.erase(it); else ++it;
    }
    return statuses;
}

static void Qwen35FinishSpillWrite(const std::shared_ptr<Qwen35SpillState> &spill,
        const std::vector<std::shared_ptr<Qwen35PrefixWriteStatus>> &statuses, bool durable,
        std::vector<std::shared_ptr<void>> owners) {
    for (const auto &status : statuses) {
        if (durable) status->state.store(1, std::memory_order_release);
        else { int pending = 0; status->state.compare_exchange_strong(pending, -1); }
    }
    if (!durable && spill && !owners.empty()) {
        std::lock_guard<std::mutex> lock(spill->poolMutex);
        spill->failedWriteOwners.insert(spill->failedWriteOwners.end(), owners.begin(), owners.end());
    }
    if (spill) spill->poolChanged.notify_all();
}

static void Qwen35StopSpillPrefetch(const std::shared_ptr<Qwen35SpillState> &state) {
    if (state) {
        state->prefetchStopping.store(true);
        state->poolChanged.notify_all();
    }
}

// The paged-cache trie uses the hash of the page itself for its edge and
// keeps the complete rolling identity on the node.  Query() intentionally
// stops at a released page; spill lookup must be able to bridge that hole
// with an L2 owner, so walk the trie without taking a read lease.
static uint64_t Qwen35SpillEdgeHash(const int *tokens, int len,
                                    const std::string &extra) {
    uint64_t hash = PagedCacheManager::HashTokenPage(tokens, len);
    for (unsigned char byte : extra) hash = (hash ^ byte) * 1099511628211ULL;
    return hash;
}

static std::vector<int> Qwen35QuerySpillL1Pages(
        PagedCacheManager *manager, const std::vector<int> &tokens,
        const std::vector<std::string> *extraKeys, int pages, bool pick = false) {
    std::vector<int> result;
    if (!manager || pages <= 0 || manager->pageLen <= 0 ||
        (int)tokens.size() < pages * manager->pageLen) return result;
    // QueryPagePositions holds pageIndexLocker across validation and PickLocked.
    // This closes the Query -> Pick window in which a stale page id could be
    // reused by another request.
    manager->QueryPagePositions(tokens, result, extraKeys, pages, pick);
    return result;
}

static void Qwen35DropPromotedGpuPage(PagedCacheManager *manager, int page) {
    if (!manager || page < 0) return;
    std::lock_guard<std::mutex> lock(manager->pageIndexLocker);
    auto it = manager->pageToTrieNode.find(page);
    if (it == manager->pageToTrieNode.end() || !it->second) return;
    CacheTrieNode *node = it->second;
    manager->pageToTrieNode.erase(it);
    if (node->children.empty()) {
        if (node->parent) node->parent->children.erase(node->edgeHash);
        delete node;
    } else {
        node->pageId = -1;
    }
    ++manager->evictionEpoch;
}

static void Qwen35RestoreSpillTrieHole(PagedCacheManager *manager,
        const std::vector<int> &tokens, const std::vector<std::string> *extraKeys,
        int pages) {
    std::lock_guard<std::mutex> lock(manager->pageIndexLocker);
    CacheTrieNode *parent = manager->trieRoot;
    uint64_t prefixHash = 0;
    for (int p = 0; p < pages && parent; ++p) {
        const std::string extra = extraKeys ? (*extraKeys)[p] : std::string();
        const auto edge = Qwen35SpillEdgeHash(tokens.data() + p * manager->pageLen,
                                            manager->pageLen, extra);
        prefixHash = PagedCacheManager::HashTokenPrefixPage(
            prefixHash, tokens.data() + p * manager->pageLen, manager->pageLen, extra);
        auto it = parent->children.find(edge);
        if (it == parent->children.end()) {
            auto node = new CacheTrieNode();
            node->parent = parent;
            node->edgeHash = edge;
            node->extraKey = extra;
            node->pageHash = prefixHash;
            parent->children[edge] = node;
            parent = node;
        } else {
            parent = it->second;
        }
    }
}

static void Qwen35SpillWorkerOnce(Qwen35SpillState &state, const std::vector<Qwen35SpillTask> &tasks) {
    struct CompleteLeases {
        const std::vector<Qwen35SpillTask> &tasks;
        Qwen35SpillState &state;
        std::vector<uint8_t> completed;
        explicit CompleteLeases(const std::vector<Qwen35SpillTask> &tasks,
                                Qwen35SpillState &state)
            : tasks(tasks), state(state), completed(tasks.size(), 0) {}
        bool Complete(size_t index, bool success) {
            if (index >= tasks.size() || completed[index]) return false;
            completed[index] = 1;
            const auto &task = tasks[index];
            if (task.ledgerLease.Valid()) {
                if (success) {
                    if (!state.ownerModel->pagedPageLedger->CommitL2(
                            task.ledgerLease, task.ledgerAllocation)) {
                        success = false;
                        state.ownerModel->pagedPageLedger->FailMigration(
                            task.ledgerLease, "ledger host publication failed");
                    }
                } else {
                    state.ownerModel->pagedPageLedger->FailMigration(
                        task.ledgerLease, "spill migration failed");
                }
            }
            if (task.manager && task.recycleTicket)
                task.manager->CompleteRecyclePage(task.recycleTicket, success);
            return success;
        }
        ~CompleteLeases() {
            for (size_t i = 0; i < tasks.size(); ++i) Complete(i, false);
        }
    } leases{tasks, state};
    if (Qwen35SpillStatsEnabled())
        Qwen35SpillStatsRef().workerTasks.fetch_add(tasks.size(), std::memory_order_relaxed);
#ifdef USE_CUDA
    std::vector<std::shared_ptr<Qwen35SpilledPage>> copies;
    std::vector<size_t> offsets;
    size_t total = 0;
    for (auto &task : tasks) {
        auto manager = task.manager;
        auto copy = std::make_shared<Qwen35SpilledPage>();
        copy->dataType = manager->dataType;
        copy->pageLen = manager->pageLen;
        copy->heads = manager->dims[2];
        copy->dim = manager->dims[3];
        copy->writeStatus = task.writeStatus;
        copy->ledgerIdentity = task.ledgerIdentity;
        copy->ledgerAllocation = task.ledgerAllocation;
        if (!task.completeOnly && !task.reject)
            copy->hostBytes.resize(manager->GetBytes() / (size_t)manager->maxPages);
        offsets.push_back(total);
        total += copy->hostBytes.size();
        copies.push_back(std::move(copy));
    }
    const int oldDevice = FastllmCudaGetDevice();
    struct RestoreDevice { int old; ~RestoreDevice() { FastllmCudaSetDevice(old); } } restore{oldDevice};
    FastllmCudaSetDevice(tasks.front().device);
    void *stream = state.storeStreams.at(tasks.front().device);
    std::set<void*> events;
    for (size_t i = 0; i < tasks.size(); ++i) {
        const auto &task = tasks[i];
        if (task.reject) {
            leases.Complete(i, false);
            continue;
        }
        if (task.completeOnly) {
            leases.Complete(i, true);
            continue;
        }
        const size_t bytes = copies[i]->hostBytes.size();
        if (task.producerReady && events.insert(task.producerReady.get()).second)
            FastllmCudaStreamWaitEvent(stream, task.producerReady.get());
        if (!FastllmCudaCopyFromDeviceToPinnedHostAsync(
                (uint8_t *)state.storeHost + offsets[i],
                (uint8_t *)task.manager->cudaData + (uint64_t)task.pageId * bytes, bytes, stream)) {
            FastllmCudaStreamSynchronize(stream);
            throw std::runtime_error("spill async D2H submission failed");
        }
    }
    FastllmCudaStreamSynchronize(stream); // Only this background transfer stream.
    for (size_t i = 0; i < tasks.size(); ++i) {
        if (tasks[i].reject || tasks[i].completeOnly) continue;
        auto &copy = copies[i];
        const uint64_t bytes = copy->hostBytes.size();
        memcpy(copy->hostBytes.data(), (uint8_t *)state.storeHost + offsets[i], bytes);
        std::unique_lock<std::mutex> lock(state.poolMutex);
        if (!copy->writeStatus) {
            auto status = state.writeStatuses.find(std::get<0>(tasks[i].key));
            if (status != state.writeStatuses.end()) copy->writeStatus = status->second;
        }
        auto old = state.pool.find(tasks[i].key);
        if (old != state.pool.end()) {
            if (Qwen35SpillPageMatches(*old->second, tasks[i].manager)) {
                // The verified immutable page is already backed up. Retain a
                // ready SSD import instead of replacing it with a duplicate.
                const auto oldPage = old->second;
                state.lru.splice(state.lru.end(), state.lru, old->second->lruPosition);
                lock.unlock();
                // CompleteRecyclePage takes the manager's page-index lock;
                // never acquire it while poolMutex is held (promotion and
                // restore can take the two locks in the opposite order).
                if (!leases.Complete(i, true)) {
                    // CommitL2 failure quarantines the GPU victim. Do not leave
                    // the duplicate host object advertising a usable L2 copy
                    // for the same failed ledger identity.
                    std::lock_guard<std::mutex> rollbackLock(state.poolMutex);
                    oldPage->ledgerPublished.store(false, std::memory_order_release);
                    if (oldPage->promotionRefs.load(std::memory_order_acquire) == 0)
                        Qwen35RemoveSpilledPageLocked(state, tasks[i].key, oldPage);
                }
                continue;
            }
            if (old->second->promotionRefs.load(std::memory_order_acquire) != 0) {
                // A promotion owns this host copy.  Do not replace it with a
                // concurrent recycle payload; the canonical page remains
                // available to the request until GPU adoption finishes.
                const auto oldPage = old->second;
                lock.unlock();
                if (!leases.Complete(i, true))
                    oldPage->ledgerPublished.store(false, std::memory_order_release);
                continue;
            }
            Qwen35RemoveSpilledPageLocked(state, tasks[i].key, old->second);
        }
        // This worker keeps its GPU page lease while waiting. The scheduler
        // never waits for the SSD ack and an unpersisted last copy is retained.
        while (!Qwen35SpillEvictFor(state, bytes)) {
            if (state.stopping.load()) return;
            state.poolChanged.wait_for(lock, std::chrono::milliseconds(10));
        }
        copy->lastUse = ++state.clock;
        state.lru.push_back(tasks[i].key);
        copy->lruPosition = std::prev(state.lru.end());
        copy->promotionRefs.store(1, std::memory_order_release);
        try {
            const auto inserted = state.pool.emplace(tasks[i].key, copy);
            if (!inserted.second) {
                copy->promotionRefs.store(0, std::memory_order_release);
                state.lru.erase(copy->lruPosition);
                lock.unlock();
                leases.Complete(i, false);
                continue;
            }
        } catch (...) {
            copy->promotionRefs.store(0, std::memory_order_release);
            state.lru.erase(copy->lruPosition);
            lock.unlock();
            leases.Complete(i, false);
            throw;
        }
        state.bytes += bytes;
        if (Qwen35SpillStatsEnabled())
            Qwen35SpillStatsRef().poolBytes.fetch_add(bytes, std::memory_order_relaxed);
        lock.unlock();
        // Publish the unified ledger without holding poolMutex. If adoption
        // fails, remove this exact host object and quarantine the GPU victim;
        // no unusable L2 entry remains behind. The temporary promotion ref
        // prevents another worker from evicting the object while the ledger
        // commit runs without poolMutex.
        if (!leases.Complete(i, true)) {
            std::lock_guard<std::mutex> rollbackLock(state.poolMutex);
            copy->promotionRefs.store(0, std::memory_order_release);
            Qwen35RemoveSpilledPageLocked(state, tasks[i].key, copy);
            continue;
        }
        copy->ledgerPublished.store(true, std::memory_order_release);
        copy->promotionRefs.fetch_sub(1, std::memory_order_acq_rel);
        if (Qwen35SpillStatsEnabled()) {
            auto &stats = Qwen35SpillStatsRef();
            stats.spillSuccessPages.fetch_add(1, std::memory_order_relaxed);
        }
    }
#endif
}

static void Qwen35SpillWorkerMain(std::shared_ptr<Qwen35SpillState> state) {
    for (;;) {
        std::vector<Qwen35SpillTask> tasks;
        {
            std::unique_lock<std::mutex> lock(state->queueMutex);
            auto ready = [&] { return state->stopping || !state->queue.empty(); };
            if (Qwen35SpillStatsEnabled()) {
                if (!state->queueCond.wait_for(lock, std::chrono::seconds(1), ready)) {
                    lock.unlock();
                    Qwen35PrintSpillStats("worker_idle");
                    continue;
                }
            } else {
                state->queueCond.wait(lock, ready);
            }
            if (state->queue.empty() && state->stopping) break;
            const int device = state->queue.front().device;
            size_t bytes = 0;
            while (!state->queue.empty() && state->queue.front().device == device && tasks.size() < 128) {
                const auto &task = state->queue.front();
                size_t pageBytes = task.manager->GetBytes() / (size_t)task.manager->maxPages;
                if (!tasks.empty() && bytes + pageBytes > state->stagingBytes) break;
                bytes += pageBytes;
                tasks.push_back(std::move(state->queue.front()));
                state->queue.pop_front();
            }
        }
        try {
            Qwen35SpillWorkerOnce(*state, tasks);
        } catch (const std::exception &error) {
            fprintf(stderr, "[PrefixCache] spill failed: %s.\n", error.what());
        }
        {
            std::lock_guard<std::mutex> lock(state->queueMutex);
            for (auto &task : tasks) state->pending.erase(task.key);
        }
        Qwen35PrintSpillStats("worker");
    }
    Qwen35PrintSpillStats("worker_stopped", true);
}

static void Qwen35StopSpillWorker(Qwen3_5Model *model) {
    auto state = model->pagedSpillState;
    if (!state) return;
    {
        std::lock_guard<std::mutex> lock(state->queueMutex);
        state->stopping = true;
    }
    state->queueCond.notify_all();
    state->poolChanged.notify_all();
    if (state->worker.joinable()) state->worker.join();
    for (int layer = 0; layer < model->block_cnt; ++layer) {
        for (bool key : {true, false}) {
            for (auto ref : model->GetPagedKVCacheManagers(layer, key)) {
                if (!ref.second || !state->managers.count(ref.second)) continue;
                // The worker has completed (or quarantined) every queued
                // recycle ticket before the callback is disabled.
                ref.second->DisableDeferredRecycle();
                std::lock_guard<std::mutex> lock(ref.second->pageIndexLocker);
                ref.second->onRecordPage = {};
                ref.second->onRecyclePage = {};
            }
        }
    }
    if (Qwen35SpillStatsEnabled())
        Qwen35SpillStatsRef().poolBytes.fetch_sub(state->bytes, std::memory_order_relaxed);
#ifdef USE_CUDA
    const int old = FastllmCudaGetDevice();
    for (auto &entry : state->storeStreams) {
        FastllmCudaSetDevice(entry.first);
        FastllmCudaStreamDestroy(entry.second);
        FastllmCudaStreamDestroy(state->loadStreams.at(entry.first));
    }
    FastllmCudaHostFree(state->storeHost);
    FastllmCudaHostFree(state->loadHost);
    FastllmCudaSetDevice(old);
#endif
    model->pagedSpillState.reset();
}

static void Qwen35EnsureSpillState(Qwen3_5Model *model) {
#ifdef USE_CUDA
    if (!model->pagedSpillState) model->pagedSpillState = std::make_shared<Qwen35SpillState>();
    auto state = model->pagedSpillState;
    state->ownerModel = model;
    if (!state->storeHost && !state->worker.joinable()) {
        size_t maxPageBytes = 0;
        const int old = FastllmCudaGetDevice();
        for (int layer = 0; layer < model->block_cnt; ++layer) {
            for (bool key : {true, false}) for (auto ref : model->GetPagedKVCacheManagers(layer, key)) {
                if (!ref.second || !ref.second->cudaData) continue;
                maxPageBytes = std::max(maxPageBytes, ref.second->GetBytes() / (size_t)ref.second->maxPages);
                const int device = GetPointerDeviceId(ref.second->cudaData);
                if (device < 0 || state->storeStreams.count(device)) continue;
                FastllmCudaSetDevice(device);
                state->storeStreams[device] = FastllmCudaStreamCreateLowestPriority();
                state->loadStreams[device] = FastllmCudaStreamCreateLowestPriority();
            }
        }
        if (maxPageBytes) {
            state->stagingBytes = maxPageBytes * std::max<size_t>(1,
                std::min<size_t>(128, (8 << 20) / maxPageBytes));
            state->storeHost = FastllmCudaHostMalloc(state->stagingBytes);
            state->loadHost = FastllmCudaHostMalloc(state->stagingBytes);
        }
        FastllmCudaSetDevice(old);
    }
#endif
}

static void Qwen35InstallSpillHooks(Qwen3_5Model *model) {
    if (model == nullptr || !Qwen35L2HostKVEnabled()) return;
#ifdef USE_CUDA
    Qwen35EnsureSpillState(model);
    auto state = model->pagedSpillState;
    if (!state->worker.joinable()) state->worker = std::thread(Qwen35SpillWorkerMain, state);
    for (int layer = 0; layer < model->block_cnt; ++layer) {
        for (int side = 0; side < 2; ++side) {
            for (auto ref : model->GetPagedKVCacheManagers(layer, side == 0)) {
                auto manager = ref.second;
                if (!manager || !manager->cudaData || manager->dims.size() != 4) continue;
                if (state->managers.count(manager)) continue;
                // Reserve one replacement page before installing the callback;
                // the callback runs outside the manager lock and only queues a
                // ticket, so the victim cannot be handed to a new writer until
                // the worker acknowledges host ownership.
                manager->EnableDeferredRecycle();
                const int device = GetPointerDeviceId(manager->cudaData);
                std::lock_guard<std::mutex> lock(manager->pageIndexLocker);
                state->managers.insert(manager);
                // Record is metadata only. D2H is performed exclusively after
                // the allocator creates a deferred recycle ticket.
                manager->onRecordPage = [state, model, manager, layer, side, device](
                        int id, uint64_t hash) {
                    if (state->directPublishActive.load(std::memory_order_acquire)) return;
                    auto found = manager->pageToTrieNode.find(id);
                    if (found == manager->pageToTrieNode.end() || !found->second) return;
                    const auto *node = found->second;
                    uint64_t ordinal = 0;
                    for (const auto *cursor = node; cursor && cursor->parent; cursor = cursor->parent)
                        ++ordinal;
                    if (ordinal) --ordinal;
                    const auto identity = Qwen35LedgerPageIdentity(
                        model, manager, layer, side, device, hash,
                        node->parent ? node->parent->pageHash : 0, ordinal, node->extraKey);
                    const uint64_t generation = id >= 0 && id < manager->maxPages ?
                        static_cast<uint64_t>(manager->pageTimestamp[id]) : 0;
                    // This hook is metadata-only. The actual producer event is
                    // attached to the recycle ticket, never a stale scheduler
                    // event sampled here.
                    const bool observed = model->pagedPageLedger->ObserveL1(
                        identity, manager, id, generation, node->producerEvent);
                    if (!observed) {
                        // Record has already attached this physical page to the
                        // trie, but the unified ledger rejected the identity
                        // (for example an existing L2/MIGRATING owner). Remove
                        // that just-published node before aborting the record;
                        // otherwise the GPU trie would advertise an L1 copy
                        // that the ledger explicitly refused.
                        auto current = manager->pageToTrieNode.find(id);
                        if (current != manager->pageToTrieNode.end() &&
                            current->second == node) {
                            manager->pageToTrieNode.erase(current);
                            if (node->children.empty()) {
                                if (node->parent)
                                    node->parent->children.erase(node->edgeHash);
                                delete node;
                            } else {
                                node->pageId = -1;
                            }
                            ++manager->evictionEpoch;
                        }
                        throw std::runtime_error(
                            "paged cache ledger rejected L1 observation");
                    }
                };
                manager->onRecyclePage = [state, model, manager, layer, side, device](
                        int id, uint64_t hash,
                        const std::shared_ptr<PagedCacheManager::RecycleTicket> &ticket) {
                    if (Qwen35SpillStatsEnabled())
                        Qwen35SpillStatsRef().onRecordPageCalls.fetch_add(1, std::memory_order_relaxed);
                    const Qwen35SpillKey key{hash, layer, side, device};
                    const uint64_t bytes = manager->GetBytes() / (size_t)manager->maxPages;
                    // A recycle ticket must carry the event recorded on the
                    // actual producer stream.  The periodic state event is
                    // intentionally not a fallback: using it can read a page
                    // after the allocator has already reused the stream.
                    const auto producer = ticket ? ticket->producerEvent :
                        std::shared_ptr<void>();
                    const auto ledgerIdentity = Qwen35LedgerPageIdentity(
                        model, manager, layer, side, device, hash,
                        ticket ? ticket->parentHash : 0,
                        ticket ? ticket->pageOrdinal : 0,
                        ticket ? ticket->extraKey : std::string());
                    std::shared_ptr<Qwen35PrefixWriteStatus> writeStatus;
                    {
                        // Keep the lock order consistent with promotion and
                        // eviction: pool state is inspected before the ledger
                        // is changed, never while queueMutex is held.
                        std::lock_guard<std::mutex> host(state->poolMutex);
                        auto found = state->writeStatuses.find(hash);
                        if (found != state->writeStatuses.end()) writeStatus = found->second;
                    }
                    PrefixCachePageLedger::Lease ledgerLease;
                    if (ticket) {
                        ledgerLease = model->pagedPageLedger->BeginReclaim(
                            ledgerIdentity, ticket->serial,
                            producer);
                    }
                    const uint64_t ledgerAllocation = state->nextLedgerAllocation.fetch_add(1);
                    // A fixed task-count limit must not silently discard a
                    // GPU->RAM backup. Invalid/oversized pages are queued as
                    // rejection tickets so the worker quarantines them via
                    // CompleteRecyclePage(false), never reusing the page.
                    const bool reject = !ticket || !bytes || !ledgerLease.Valid() ||
                        !producer ||
                        (Qwen35L2HostKVPoolLimitBytes() != 0 &&
                         bytes > Qwen35L2HostKVPoolLimitBytes());
                    // Do not drop a ticket when this key is already queued:
                    // two physical victims can carry the same immutable
                    // logical page, and each migration lease still needs a
                    // terminal CompleteRecyclePage acknowledgement.
                    {
                        std::lock_guard<std::mutex> guard(state->queueMutex);
                        state->pending.insert(key);
                        state->queue.push_back({manager, key, id, device,
                            producer, ticket, false, reject,
                            std::move(writeStatus), std::move(ledgerLease), ledgerAllocation,
                            ledgerIdentity});
                    }
                    state->queueCond.notify_one();
                };
                if (Qwen35SpillStatsEnabled())
                    Qwen35SpillStatsRef().hookRegistrations.fetch_add(1, std::memory_order_relaxed);
            }
        }
    }
    Qwen35PrintSpillStats("hooks_installed", true);
#endif
}

void Qwen3_5Model::InstallPagedSpillHooks() { Qwen35InstallSpillHooks(this); }

void Qwen3_5Model::RecordPagedPrefixProducerEvents() {
#ifdef USE_CUDA
    if (Qwen35L2HostKVEnabled()) InstallPagedSpillHooks();
    auto state = pagedSpillState;
    if (!state) {
        state = std::make_shared<Qwen35SpillState>();
        state->ownerModel = this;
        pagedSpillState = state;
    }
    std::map<int,std::shared_ptr<void>> events;
    std::mutex eventMutex;
    auto record = [&](int device) {
        const int old = FastllmCudaGetDevice();
        FastllmCudaSetDevice(device);
        auto event = std::shared_ptr<void>(FastllmCudaEventCreate(),[device](void *event) {
            const int old = FastllmCudaGetDevice();
            FastllmCudaSetDevice(device); FastllmCudaEventDestroy(event); FastllmCudaSetDevice(old);
        });
        if (!event) {
            FastllmCudaSetDevice(old);
            throw std::runtime_error("paged producer event allocation failed");
        }
        FastllmCudaEventRecordCurrentThread(event.get());
        FastllmCudaSetDevice(old);
        std::lock_guard<std::mutex> lock(eventMutex); events[device] = std::move(event);
    };
    // Copy the existing persistent exporter protocol: record on the actual TP
    // producer threads, never on an unrelated scheduler stream.
    if (threadTpPreparedDevices.size() > 1 && threadTpWorkerGroup.HasWorkers()) {
        std::vector<std::exception_ptr> errors(threadTpPreparedDevices.size());
        threadTpWorkerGroup.RunWithCaller(threadTpPreparedDevices,[&](int rank) {
            record(threadTpPreparedDevices[rank]);
        },errors);
        for (auto &error : errors) if (error) std::rethrow_exception(error);
    } else {
        std::set<int> devices;
        for (int layer = 0; layer < block_cnt; ++layer)
            for (bool key : {true, false})
                for (const auto &ref : GetPagedKVCacheManagers(layer, key))
                    if (ref.second && ref.second->cudaData) {
                        const int device = GetPointerDeviceId(ref.second->cudaData);
                        if (device >= 0) devices.insert(device);
                    }
        for (const auto &stream : state->storeStreams) devices.insert(stream.first);
        for (int device : devices) record(device);
    }
    std::set<PagedCacheManager *> managers;
    for (int layer = 0; layer < block_cnt; ++layer)
        for (bool key : {true, false})
            for (const auto &ref : GetPagedKVCacheManagers(layer, key))
                if (ref.second && ref.second->cudaData) managers.insert(ref.second);
    for (auto *manager : managers) {
        const int device = GetPointerDeviceId(manager->cudaData);
        auto found = events.find(device);
        if (found == events.end() || !found->second)
            throw std::runtime_error("paged producer event missing");
        std::lock_guard<std::mutex> lock(manager->pageIndexLocker);
        manager->recordProducerEvent = found->second;
    }
#endif
}

void Qwen3_5Model::RecordPagedPrefixProducerEventsOnCurrentThread() {
#ifdef USE_CUDA
    if (Qwen35L2HostKVEnabled()) InstallPagedSpillHooks();
    auto state = pagedSpillState;
    if (!state) {
        state = std::make_shared<Qwen35SpillState>();
        state->ownerModel = this;
        pagedSpillState = state;
    }
    std::map<int, std::shared_ptr<void>> events;
    std::set<int> devices;
    std::set<PagedCacheManager *> managers;
    for (int layer = 0; layer < block_cnt; ++layer) {
        for (bool key : {true, false}) {
            for (const auto &ref : GetPagedKVCacheManagers(layer, key)) {
                if (!ref.second || !ref.second->cudaData) continue;
                managers.insert(ref.second);
                const int device = GetPointerDeviceId(ref.second->cudaData);
                if (device >= 0) devices.insert(device);
            }
        }
    }
    for (int device : devices) {
        const int old = FastllmCudaGetDevice();
        FastllmCudaSetDevice(device);
        auto event = std::shared_ptr<void>(FastllmCudaEventCreate(), [device](void *value) {
            const int oldDevice = FastllmCudaGetDevice();
            FastllmCudaSetDevice(device);
            FastllmCudaEventDestroy(value);
            FastllmCudaSetDevice(oldDevice);
        });
        if (!event) {
            FastllmCudaSetDevice(old);
            throw std::runtime_error("paged producer event allocation failed");
        }
        FastllmCudaEventRecordCurrentThread(event.get());
        FastllmCudaSetDevice(old);
        events.emplace(device, std::move(event));
    }
    for (auto *manager : managers) {
        const int device = GetPointerDeviceId(manager->cudaData);
        auto found = events.find(device);
        if (found == events.end())
            throw std::runtime_error("paged current-thread producer event missing");
        std::lock_guard<std::mutex> lock(manager->pageIndexLocker);
        manager->recordProducerEvent = found->second;
    }
#endif
}
static int Qwen35RestoreSpilledPages(Qwen3_5Model *model, ResponseContext *context,
                                    int wantTokens, int maxTokens, bool background) {
    if (Qwen35SpillStatsEnabled())
        Qwen35SpillStatsRef().restoreCalls.fetch_add(1, std::memory_order_relaxed);
    auto state = model ? model->pagedSpillState : nullptr;
    if (!state || !context || wantTokens <= 0 || wantTokens >= maxTokens) return 0;
#ifdef USE_CUDA
    const int pageLen = fastllm::GetPageLen();
    int cappedTokens = std::min(wantTokens, maxTokens);
    cappedTokens = std::min(cappedTokens, (int)context->currentTokens.size());
    const int wantPages = cappedTokens / pageLen;
    if (wantPages <= 0 || cappedTokens != wantTokens) return 0;
    const auto extraKeys = context->PrefixCachePageKeys();
    std::vector<uint64_t> identities;
    uint64_t hash = 0;
    for (int p = 0; p < wantPages; ++p) {
        if (extraKeys && p >= (int)extraKeys->size()) return 0;
        hash = PagedCacheManager::HashTokenPrefixPage(hash,
            context->currentTokens.data() + p * pageLen, pageLen,
            extraKeys ? (*extraKeys)[p] : std::string());
        identities.push_back(hash);
    }
    struct Plan {
        PagedCacheManager *manager = nullptr;
        int layer = -1, side = -1, device = -1;
        std::vector<int> ids, newIds;
        std::vector<std::shared_ptr<Qwen35SpilledPage>> host;
        std::vector<PrefixCachePageLedger::Lease> ledgerLeases;
        std::shared_ptr<void> h2dComplete;
    };
    std::vector<Plan> plans;
    bool adopted = false;
    struct LeaseGuard {
        std::vector<Plan> &plans; bool &adopted;
        const std::vector<int> &tokens;
        const std::vector<std::string> *extraKeys;
        int pages;
        ~LeaseGuard() {
            for (auto &plan : plans) {
                if (!adopted) {
                    for (int id : plan.newIds) Qwen35DropPromotedGpuPage(plan.manager, id);
                    Qwen35RestoreSpillTrieHole(plan.manager, tokens, extraKeys, pages);
                }
                std::vector<int> ids;
                for (int id : plan.ids) if (id >= 0) ids.push_back(id);
                if (!ids.empty()) plan.manager->ReleasePageIndices(ids);
            }
        }
    } leases{plans, adopted, context->currentTokens, extraKeys, wantPages};
    struct PromotionOwners {
        Qwen35SpillState &state; std::vector<Plan> &plans;
        const std::vector<uint64_t> &identities; bool &adopted;
        ~PromotionOwners() {
            std::lock_guard<std::mutex> lock(state.poolMutex);
            for (auto &plan : plans) for (size_t p = 0; p < plan.host.size(); ++p) {
                auto &host = plan.host[p]; if (!host) continue;
                uint32_t refs = host->promotionRefs.load(std::memory_order_acquire);
                if (refs) host->promotionRefs.fetch_sub(1, std::memory_order_acq_rel);
                if (adopted) Qwen35RemoveSpilledPageLocked(state,
                    {identities[p], plan.layer, plan.side, plan.device}, host);
                else if (p < plan.ledgerLeases.size() && plan.ledgerLeases[p].Valid())
                    state.ownerModel->pagedPageLedger->AbortPromotion(
                        plan.ledgerLeases[p], "promotion failed");
                if (!host->ledgerPublished.load(std::memory_order_acquire) &&
                    host->promotionRefs.load(std::memory_order_acquire) == 0)
                    Qwen35RemoveSpilledPageLocked(
                        state, {identities[p], plan.layer, plan.side, plan.device}, host);
            }
        }
    } owners{*state, plans, identities, adopted};
    int missingPages = 0; uint64_t transferBytes = 0;
    try {
        for (int layer = 0; layer < model->block_cnt; ++layer) {
            if (Qwen35LayerIsLinearAttention(model, layer)) continue;
            for (int side = 0; side < 2; ++side) {
                auto refs = model->GetPagedKVCacheManagers(layer, side == 0);
                if (refs.empty()) return 0;
                for (auto ref : refs) {
                    auto manager = ref.second;
                    if (!manager || !manager->cudaData || manager->pageLen != pageLen) return 0;
                    plans.emplace_back();
                    Plan &plan = plans.back();
                    plan.manager = manager; plan.layer = layer;
                    plan.side = side; plan.device = ref.first;
                    std::vector<int> gpu = Qwen35QuerySpillL1Pages(
                        manager, context->currentTokens, extraKeys, wantPages, true);
                    gpu.resize(wantPages, -1); plan.ids.assign(wantPages, -1);
                    plan.host.assign(wantPages, nullptr);
                    plan.ledgerLeases.resize(wantPages);
                    std::vector<int> resident;
                    for (int p = 0; p < wantPages; ++p)
                        if (gpu[p] >= 0) { plan.ids[p] = gpu[p]; resident.push_back(gpu[p]); }
                    {
                        std::lock_guard<std::mutex> lock(manager->pageIndexLocker);
                        const int missing = wantPages - (int)resident.size();
                        const int available = background ? (int)manager->freePages.size() :
                            manager->FreePageCount();
                        if (available < missing) return 0;
                    }
                    {
                        std::unique_lock<std::mutex> lock(state->poolMutex, std::try_to_lock);
                        if (!lock.owns_lock()) return 0;
                        for (int p = 0; p < wantPages; ++p) {
                            auto it = state->pool.find({identities[p], layer, side, plan.device});
                            if (gpu[p] >= 0) { if (it != state->pool.end()) return 0; continue; }
                            if (it == state->pool.end() ||
                                !Qwen35SpillPageUsable(*it->second, manager)) return 0;
                            auto ledgerLease = state->ownerModel->pagedPageLedger->BeginPromotion(
                                it->second->ledgerIdentity);
                            if (!ledgerLease.Valid()) return 0;
                            plan.ledgerLeases[p] = std::move(ledgerLease);
                            it->second->promotionRefs.fetch_add(1, std::memory_order_acq_rel);
                            state->lru.splice(state->lru.end(), state->lru, it->second->lruPosition);
                            plan.host[p] = it->second; ++missingPages;
                            transferBytes += it->second->hostBytes.size();
                        }
                    }
                }
            }
        }
        if (!missingPages) return 0;
        const int oldDevice = FastllmCudaGetDevice();
        struct RestoreDevice { int old; ~RestoreDevice() { FastllmCudaSetDevice(old); } } restore{oldDevice};
        for (auto &plan : plans) {
            FastllmCudaSetDevice(plan.device);
            auto streamIt = state->loadStreams.find(plan.device);
            if (streamIt == state->loadStreams.end() || !state->loadHost) return 0;
            void *stream = streamIt->second;
            const size_t bytes = plan.manager->GetBytes() / (size_t)plan.manager->maxPages;
            if (!bytes || bytes > state->stagingBytes) return 0;
            for (int p = 0; p < wantPages; ++p) {
                if (!plan.host[p]) continue;
                int id = plan.manager->GetUnusedPageIndex(true, background);
                if (id < 0) return 0;
                plan.ids[p] = id; plan.newIds.push_back(id);
                memcpy(state->loadHost, plan.host[p]->hostBytes.data(), bytes);
                FastllmCudaCopyFromPinnedHostToDeviceAsync(
                    (uint8_t *)plan.manager->cudaData + (uint64_t)id * bytes,
                    state->loadHost, bytes, stream);
                FastllmCudaStreamSynchronize(stream);
            }
            void *h2dEvent = FastllmCudaEventCreate();
            if (!h2dEvent) return 0;
            plan.h2dComplete = std::shared_ptr<void>(h2dEvent, [device = plan.device](void *event) {
                const int old = FastllmCudaGetDevice();
                FastllmCudaSetDevice(device);
                FastllmCudaEventDestroy(event);
                FastllmCudaSetDevice(old);
            });
            FastllmCudaEventRecord(plan.h2dComplete.get(), stream);
            FastllmCudaStreamSynchronize(stream);
        }
        // L2 promotion already owns the ledger promotion leases. Suppress the
        // observation hook while Record publishes the GPU trie; the atomic
        // CommitL1Batch below is the sole L1 adoption point.
        struct RecordLedgerGuard {
            Qwen35SpillState &state;
            bool previous;
            explicit RecordLedgerGuard(Qwen35SpillState &value)
                : state(value),
                  previous(state.directPublishActive.exchange(
                      true, std::memory_order_acq_rel)) {}
            ~RecordLedgerGuard() {
                state.directPublishActive.store(
                    previous, std::memory_order_release);
            }
        };
        std::vector<PrefixCachePageLedger::L1Adoption> adoptions;
        std::vector<PrefixCachePageIdentity> expectedAdoptions;
        bool committedBatch = false;
        {
            RecordLedgerGuard recordLedgerGuard(*state);
            for (auto &plan : plans) {
                for (int id : plan.ids) if (id < 0) return 0;
                {
                    std::lock_guard<std::mutex> lock(plan.manager->pageIndexLocker);
                    plan.manager->recordProducerEvent = plan.h2dComplete;
                }
                plan.manager->Record(context->currentTokens, plan.ids, extraKeys);
                auto got = Qwen35QuerySpillL1Pages(
                    plan.manager, context->currentTokens, extraKeys, wantPages);
                if ((int)got.size() < wantPages) return 0;
                for (int p = 0; p < wantPages; ++p) if (got[p] != plan.ids[p]) return 0;
                for (int p = 0; p < wantPages; ++p) {
                    if (!plan.host[p]) continue;
                    uint64_t generation = 0;
                    {
                        std::lock_guard<std::mutex> managerLock(plan.manager->pageIndexLocker);
                        if (plan.ids[p] < 0 || plan.ids[p] >= plan.manager->maxPages) return 0;
                        generation = (uint64_t)plan.manager->pageTimestamp[plan.ids[p]];
                    }
                    expectedAdoptions.push_back(plan.host[p]->ledgerIdentity);
                    adoptions.push_back({plan.host[p]->ledgerIdentity, plan.ledgerLeases[p],
                        plan.manager, plan.ids[p], generation, plan.h2dComplete});
                }
            }
            committedBatch = state->ownerModel->pagedPageLedger->CommitL1Batch(
                adoptions, &expectedAdoptions);
        }
        if (!committedBatch) return 0;
        adopted = true;
        if (!background) {
            context->prefixRestore.tier = PrefixCacheRestoreStatus::Host;
            context->prefixRestore.phase = PrefixCacheRestoreStatus::Ready;
            context->prefixRestore.candidateTokens = wantTokens;
            context->prefixRestore.loadedBytes = transferBytes;
            context->prefixRestore.hostComponents = context->prefixRestore.requiredComponents;
            context->prefixRestore.loadingState = PrefixCacheRecord::Ready;
        }
        if (Qwen35SpillStatsEnabled())
            Qwen35SpillStatsRef().restoreHitPages.fetch_add(missingPages, std::memory_order_relaxed);
        return missingPages;
    } catch (...) { return 0; }
#else
    return 0;
#endif
}

int Qwen3_5Model::QueryPagedSpillPrefix(ResponseContext *context, int maxTokens) const {
    if (!context || !context->CanUsePagedPrefixCache() || !pagedSpillState ||
        maxTokens <= 0 || context->currentTokens.empty()) return 0;
    std::unique_lock<std::mutex> publication(pagedSpillState->promoteMutex,
                                             std::try_to_lock);
    if (!publication.owns_lock()) return 0;
    const int pageLen = fastllm::GetPageLen();
    const int pages = std::min(maxTokens, (int)context->currentTokens.size()) / pageLen;
    if (pages <= 0) return 0;
    const auto extraKeys = context->PrefixCachePageKeys();
    std::vector<uint64_t> identities;
    uint64_t hash = 0;
    for (int p = 0; p < pages; ++p) {
        if (extraKeys && p >= (int)extraKeys->size()) return 0;
        hash = PagedCacheManager::HashTokenPrefixPage(hash,
            context->currentTokens.data() + p * pageLen, pageLen,
            extraKeys ? (*extraKeys)[p] : std::string());
        identities.push_back(hash);
    }
    std::vector<uint8_t> complete(pages, 1);
    bool sawManager = false;
    for (int layer = 0; layer < block_cnt; ++layer) {
        if (Qwen35LayerIsLinearAttention(this, layer)) continue;
        for (int side = 0; side < 2; ++side) {
            auto refs = GetPagedKVCacheManagers(layer, side == 0);
            if (refs.empty()) return 0;
            for (auto ref : refs) {
                auto manager = ref.second;
                if (!manager || manager->pageLen != pageLen) return 0;
                sawManager = true;
                auto gpu = Qwen35QuerySpillL1Pages(
                    manager, context->currentTokens, extraKeys, pages);
                gpu.resize(pages, -1);
                std::lock_guard<std::mutex> lock(pagedSpillState->poolMutex);
                for (int p = 0; p < pages; ++p) {
                    auto it = pagedSpillState->pool.find(
                        {identities[p], layer, side, ref.first});
                    const bool hasHost = it != pagedSpillState->pool.end() &&
                        Qwen35SpillPageUsable(*it->second, manager);
                    // A duplicate L1/L2 owner is an invalid publication.  A
                    // missing host payload is also a miss for this component.
                    if ((gpu[p] >= 0 && hasHost) ||
                        (gpu[p] < 0 && !hasHost)) complete[p] = 0;
                }
            }
        }
    }
    if (!sawManager) return 0;
    int result = 0;
    while (result < pages && complete[result]) result += 1;
    result *= pageLen;
    if (result <= 0 || !Qwen35HasLinearAttentionLayers(this, block_cnt)) return result;
    const bool requireMtp = RequiresMtpPrefixSnapshot(context);
    const bool requireDFlash = RequiresDFlashPrefixSnapshot(context);
    std::lock_guard<std::mutex> lock(Qwen35LinearPrefixSnapshotsMutex());
    const Qwen35LinearPrefixSnapshot *snapshot = Qwen35FindLinearPrefixSnapshotLocked(
        this, context->currentTokens, context->prefixCachePageKeys, result, -1,
        requireMtp, requireDFlash, dflashLayers, dflashKvHeads, dflashHeadDim);
    return snapshot ? std::min(result, snapshot->cachedLen) : 0;
}

bool Qwen3_5Model::PromotePagedSpillPrefix(ResponseContext *context, int wantTokens,
                                           bool background) {
    if (!context || !pagedSpillState || wantTokens <= 0) return false;
    std::unique_lock<std::mutex> lock(pagedSpillState->promoteMutex,
                                      std::defer_lock);
    if (background) {
        if (!lock.try_lock()) return false;
    } else {
        lock.lock();
    }
    const int maxTokens = (int)context->currentTokens.size();
    return Qwen35RestoreSpilledPages(this, context, wantTokens, maxTokens,
                                     background) > 0;
}

bool Qwen3_5Model::PublishDirectPagedPrefix(
        ResponseContext *context, int length, const std::function<bool()> &publish,
        const std::function<void()> &rollback) {
    if (!context || length <= 0 || !publish || !pagedPageLedger ||
        context->currentTokens.empty()) return false;
    // SSD direct restore still needs the same publication mutex and host-pool
    // bookkeeping even when L2 is disabled.  Create only the coordination
    // state here; no host staging allocation or spill worker is started.
    if (!pagedSpillState) {
        pagedSpillState = std::make_shared<Qwen35SpillState>();
        pagedSpillState->ownerModel = this;
    }
    auto state = pagedSpillState;
    std::unique_lock<std::mutex> publication(state->promoteMutex);
    const int pageLen = fastllm::GetPageLen();
    if (pageLen <= 0 || length % pageLen != 0 || length > (int)context->currentTokens.size()) return false;
    const auto extraKeys = context->PrefixCachePageKeys();
    const std::vector<std::string> noKeys;
    const auto &keys = extraKeys ? *extraKeys : noKeys;
    const auto identities = DescribePagedPrefixPages(context->currentTokens, keys, length);
    if (identities.empty()) return false;
    const int pageCount = length / pageLen;

    struct Plan {
        PrefixCachePageIdentity identity;
        PagedCacheManager *manager = nullptr;
        std::shared_ptr<Qwen35SpilledPage> host;
        PrefixCachePageLedger::Lease lease;
        int layer = -1, side = -1, rank = -1;
        int ordinal = -1;
        uint64_t hash = 0;
        int previousGpu = -1;
    };
    std::vector<Plan> plans;
    plans.reserve(identities.size());
    std::vector<PrefixCachePageLedger::L1Adoption> adoptions;
    adoptions.reserve(identities.size());
    auto rollbackGpu = [&]() {
        for (auto &plan : plans) {
            try {
                auto gpu = Qwen35QuerySpillL1Pages(
                    plan.manager, context->currentTokens, extraKeys, pageCount);
                if ((int)gpu.size() > plan.ordinal && gpu[plan.ordinal] >= 0 &&
                    gpu[plan.ordinal] != plan.previousGpu) {
                    Qwen35DropPromotedGpuPage(plan.manager, gpu[plan.ordinal]);
                    Qwen35RestoreSpillTrieHole(plan.manager, context->currentTokens, extraKeys, pageCount);
                }
            } catch (...) {
                // Continue cleaning the remaining managers; the ledger abort
                // below still prevents a failed host promotion from staying
                // in PROMOTE_PENDING.
            }
        }
    };
    auto abortPlansLocked = [&]() {
        for (auto &plan : plans) {
            if (plan.lease.Valid()) {
                state->ownerModel->pagedPageLedger->AbortPromotion(plan.lease, "direct publish failed");
                plan.lease = PrefixCachePageLedger::Lease();
            }
            if (plan.host) {
                const uint32_t refs = plan.host->promotionRefs.load(std::memory_order_acquire);
                if (refs) plan.host->promotionRefs.fetch_sub(1, std::memory_order_acq_rel);
            }
        }
    };
    auto abortPlans = [&]() {
        std::lock_guard<std::mutex> lock(state->poolMutex);
        abortPlansLocked();
    };

    bool publicationAttempted = false;
    bool committed = false;
    auto cleanup = [&]() noexcept {
        if (publicationAttempted) {
            rollbackGpu();
            if (rollback) {
                try { rollback(); } catch (...) {}
            }
        }
        try { abortPlans(); } catch (...) {}
    };
    struct DirectTransactionGuard {
        const std::function<void()> &cleanup;
        bool &committed;
        ~DirectTransactionGuard() {
            if (!committed) cleanup();
        }
    } transaction{cleanup, committed};

    // Acquire L2 leases before the callback publishes GPU pages.  Every page
    // is also included in the batch so a new SSD-direct page is adopted by the
    // ledger atomically with all layers, K/V sides and TP ranks.
    {
        std::lock_guard<std::mutex> lock(state->poolMutex);
        for (const auto &identity : identities) {
            uint64_t hash = 0;
            try { hash = std::stoull(identity.pageHash); }
            catch (...) { return false; }
            const int side = identity.side == "key" ? 0 : 1;
            PagedCacheManager *manager = nullptr;
            for (const auto &ref : GetPagedKVCacheManagers(identity.layer, side == 0)) {
                if (ref.first == identity.rank) { manager = ref.second; break; }
            }
            if (!manager) return false;
            auto gpu = Qwen35QuerySpillL1Pages(
                manager, context->currentTokens, extraKeys, pageCount);
            gpu.resize(pageCount, -1);
            const int previousGpu = gpu[(size_t)identity.pageOrdinal];
            auto it = state->pool.find({hash, identity.layer, side, identity.rank});
            if (it != state->pool.end() && previousGpu >= 0) {
                // A host+GPU duplicate is an invalid candidate, never publish
                // over it or delete either owner.
                return false;
            }
            plans.emplace_back();
            Plan &plan = plans.back();
            // Populate all potentially-allocating fields before acquiring a
            // promotion lease. The placeholder then owns that lease through
            // every subsequent failure path.
            plan.identity = identity;
            plan.manager = manager;
            plan.layer = identity.layer;
            plan.side = side;
            plan.rank = identity.rank;
            plan.ordinal = (int)identity.pageOrdinal;
            plan.hash = hash;
            plan.previousGpu = previousGpu;
            if (it != state->pool.end()) {
                if (!Qwen35SpillPageUsable(*it->second, manager)) return false;
                plan.lease = state->ownerModel->pagedPageLedger->BeginPromotion(identity);
                if (!plan.lease.Valid()) return false;
                it->second->promotionRefs.fetch_add(1, std::memory_order_acq_rel);
                plan.host = it->second;
            }
        }
    }
    if (plans.size() != identities.size()) return false;

    bool published = false;
    struct DirectPublicationGuard {
        Qwen35SpillState &state;
        explicit DirectPublicationGuard(Qwen35SpillState &value) : state(value) {
            state.directPublishActive.store(true, std::memory_order_release);
        }
        ~DirectPublicationGuard() {
            state.directPublishActive.store(false, std::memory_order_release);
        }
    } publicationGuard(*state);
    publicationAttempted = true;
    try { published = publish(); }
    catch (...) { published = false; }
    if (!published) return false;

    for (auto &plan : plans) {
        auto gpu = Qwen35QuerySpillL1Pages(
            plan.manager, context->currentTokens, extraKeys, pageCount);
        if ((int)gpu.size() <= plan.ordinal || gpu[plan.ordinal] < 0) return false;
        uint64_t generation = 0;
        std::shared_ptr<void> producerEvent;
        bool invalidPage = false;
        {
            std::lock_guard<std::mutex> lock(plan.manager->pageIndexLocker);
            invalidPage = gpu[plan.ordinal] < 0 ||
                gpu[plan.ordinal] >= plan.manager->maxPages;
            if (!invalidPage) {
                generation = static_cast<uint64_t>(plan.manager->pageTimestamp[gpu[plan.ordinal]]);
                auto node = plan.manager->pageToTrieNode.find(gpu[plan.ordinal]);
                if (node != plan.manager->pageToTrieNode.end() && node->second)
                    producerEvent = node->second->producerEvent;
            }
        }
        if (invalidPage || !producerEvent) {
            // A direct SSD restore is only publishable after Record has left a
            // producer-stream event on every adopted GPU page. Falling back to
            // a scheduler event would make a later recycle race the producer.
            return false;
        }
        adoptions.push_back({plan.identity, plan.lease, plan.manager,
                             gpu[plan.ordinal], generation, producerEvent, producerEvent});
    }
    if (adoptions.size() != identities.size() ||
        !state->ownerModel->pagedPageLedger->CommitL1Batch(adoptions, &identities)) return false;
    committed = true;
    for (auto &plan : plans) plan.lease = PrefixCachePageLedger::Lease();

    // Only after every ledger record is committed may the host owners be
    // removed.  The promotion reference prevents the worker from replacing
    // the object while the callback is in flight.
    {
        std::lock_guard<std::mutex> lock(state->poolMutex);
        for (auto &plan : plans) {
            if (!plan.host) continue;
            const uint32_t refs = plan.host->promotionRefs.load(std::memory_order_acquire);
            if (refs) plan.host->promotionRefs.fetch_sub(1, std::memory_order_acq_rel);
            Qwen35RemoveSpilledPageLocked(
                *state, {plan.hash, plan.layer, plan.side, plan.rank}, plan.host);
        }
    }
    return true;
}

void Qwen3_5Model::PreparePagedSpillPrefix(ResponseContext *context, bool background) {
    if (!context || context->cacheLen || !context->CanUsePagedPrefixCache() || !pagedSpillState) return;
    auto state = pagedSpillState;
    // Never make the scheduler wait for an ongoing background promotion.
    std::unique_lock<std::mutex> promotion(state->promoteMutex, std::try_to_lock);
    if (!promotion.owns_lock()) return;
    const int maxTokens = context->currentTokens.size();
    const int pageLen = fastllm::GetPageLen();
    int maxCached = (maxTokens - 1) / pageLen * pageLen;
    while (maxCached > 0) {
        int length = 0;
        {
            std::lock_guard<std::mutex> lock(Qwen35LinearPrefixSnapshotsMutex());
            auto snapshot = Qwen35FindLinearPrefixSnapshotLocked(this, context->currentTokens,
                context->prefixCachePageKeys, maxCached, -1,
                RequiresMtpPrefixSnapshot(context), RequiresDFlashPrefixSnapshot(context),
                dflashLayers, dflashKvHeads, dflashHeadDim);
            if (!snapshot) return;
            length = snapshot->cachedLen;
        }
        if (Qwen35RestoreSpilledPages(this, context, length, maxTokens, background) > 0) return;
        maxCached = length - pageLen;
    }
}
