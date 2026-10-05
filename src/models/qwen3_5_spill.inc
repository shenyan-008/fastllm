// Local KV tiering adapter. Reuses PagedCacheManager for allocation/pinning.
// References: vLLM v1/kv_offload/base.py:252-334 (load/store protection),
// SGLang unified_radix_cache.py:880-899 (backup before demotion),
// LMCache storage_manager.py:437-461 (promote a lower-tier hit into the hot tier).
using Qwen35SpillKey = std::tuple<uint64_t, int, int, int>;

struct Qwen35SpilledPage {
    uint64_t lastUse = 0;
    DataType dataType = DataType::FLOAT16;
    int pageLen = 0, heads = 0, dim = 0;
    std::vector<uint8_t> hostBytes;
};

struct Qwen35SpillTask {
    PagedCacheManager *manager = nullptr;
    Qwen35SpillKey key;
    int pageId = -1;
    int device = -1;
};

struct Qwen35SpillState {
    std::mutex poolMutex, queueMutex;
    std::condition_variable queueCond;
    std::map<Qwen35SpillKey, std::shared_ptr<Qwen35SpilledPage>> pool;
    std::set<Qwen35SpillKey> pending;
    std::deque<Qwen35SpillTask> queue;
    std::set<PagedCacheManager*> managers;
    uint64_t bytes = 0, clock = 0;
    bool stopping = false;
    std::thread worker;
};

static bool Qwen35SpillPageMatches(const Qwen35SpilledPage &page, PagedCacheManager *manager) {
    return manager != nullptr && manager->dims.size() == 4 &&
        page.dataType == manager->dataType && page.pageLen == manager->pageLen &&
        page.heads == manager->dims[2] && page.dim == manager->dims[3] &&
        page.hostBytes.size() == manager->GetBytes() / (size_t)manager->maxPages;
}

// Caller holds poolMutex. Payloads borrowed by a promotion remain alive via
// shared_ptr even if the LRU index drops them (vLLM prepare_load protection).
static void Qwen35SpillEvictFor(Qwen35SpillState &state, uint64_t bytes) {
    const uint64_t limit = Qwen35L2HostKVPoolLimitBytes();
    if (limit == 0) return;
    while (state.bytes + bytes > limit && !state.pool.empty()) {
        auto oldest = std::min_element(state.pool.begin(), state.pool.end(),
            [](const auto &a, const auto &b) { return a.second->lastUse < b.second->lastUse; });
        const uint64_t removed = oldest->second->hostBytes.size();
        state.bytes -= removed;
        state.pool.erase(oldest);
        if (Qwen35SpillStatsEnabled()) {
            auto &stats = Qwen35SpillStatsRef();
            stats.poolBytes.fetch_sub(removed, std::memory_order_relaxed);
            stats.lruEvictedPages.fetch_add(1, std::memory_order_relaxed);
        }
    }
}

static void Qwen35SpillWorkerOnce(Qwen35SpillState &state, const Qwen35SpillTask &task) {
    auto manager = task.manager;
    struct ReleaseLease {
        PagedCacheManager *manager;
        int id;
        ~ReleaseLease() { manager->ReleasePageIndex(id); }
    } lease{manager, task.pageId};
    if (Qwen35SpillStatsEnabled())
        Qwen35SpillStatsRef().workerTasks.fetch_add(1, std::memory_order_relaxed);
#ifdef USE_CUDA
    const uint64_t pageBytes = manager->GetBytes() / (size_t)manager->maxPages;
    auto copy = std::make_shared<Qwen35SpilledPage>();
    copy->dataType = manager->dataType;
    copy->pageLen = manager->pageLen;
    copy->heads = manager->dims[2];
    copy->dim = manager->dims[3];
    copy->hostBytes.resize(pageBytes);
    const int oldDevice = FastllmCudaGetDevice();
    if (task.device >= 0) FastllmCudaSetDevice(task.device);
    FastllmCudaCopyFromDeviceToHost(copy->hostBytes.data(),
        (uint8_t *)manager->cudaData + (uint64_t)task.pageId * pageBytes, pageBytes);
    FastllmCudaSyncCurrentThreadStream();
    FastllmCudaSetDevice(oldDevice);
    {
        std::lock_guard<std::mutex> lock(state.poolMutex);
        // Each key is admitted once while pending, so replacement should be
        // rare. Account it explicitly rather than increasing bytes twice.
        auto old = state.pool.find(task.key);
        if (old != state.pool.end()) {
            const uint64_t removed = old->second->hostBytes.size();
            state.bytes -= removed;
            state.pool.erase(old);
            if (Qwen35SpillStatsEnabled())
                Qwen35SpillStatsRef().poolBytes.fetch_sub(removed, std::memory_order_relaxed);
        }
        Qwen35SpillEvictFor(state, pageBytes);
        copy->lastUse = ++state.clock;
        state.pool.emplace(task.key, std::move(copy));
        state.bytes += pageBytes;
        if (Qwen35SpillStatsEnabled()) {
            auto &stats = Qwen35SpillStatsRef();
            stats.poolBytes.fetch_add(pageBytes, std::memory_order_relaxed);
            stats.spillSuccessPages.fetch_add(1, std::memory_order_relaxed);
        }
    }
#endif
}

static void Qwen35SpillWorkerMain(std::shared_ptr<Qwen35SpillState> state) {
    for (;;) {
        Qwen35SpillTask task;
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
            task = state->queue.front();
            state->queue.pop_front();
        }
        try {
            Qwen35SpillWorkerOnce(*state, task);
        } catch (const std::exception &error) {
            fprintf(stderr, "[PrefixCache] spill failed: %s.\n", error.what());
        }
        {
            std::lock_guard<std::mutex> lock(state->queueMutex);
            state->pending.erase(task.key);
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
    if (state->worker.joinable()) state->worker.join();
    for (int layer = 0; layer < model->block_cnt; ++layer) {
        for (bool key : {true, false}) {
            for (auto ref : model->GetPagedKVCacheManagers(layer, key)) {
                if (!ref.second || !state->managers.count(ref.second)) continue;
                std::lock_guard<std::mutex> lock(ref.second->pageIndexLocker);
                ref.second->onRecordPage = {};
            }
        }
    }
    if (Qwen35SpillStatsEnabled())
        Qwen35SpillStatsRef().poolBytes.fetch_sub(state->bytes, std::memory_order_relaxed);
    model->pagedSpillState.reset();
}

static void Qwen35InstallSpillHooks(Qwen3_5Model *model) {
    if (model == nullptr || !Qwen35L2HostKVEnabled()) return;
#ifdef USE_CUDA
    if (!model->pagedSpillState) {
        auto state = std::make_shared<Qwen35SpillState>();
        state->worker = std::thread(Qwen35SpillWorkerMain, state);
        model->pagedSpillState = std::move(state);
    }
    auto state = model->pagedSpillState;
    for (int layer = 0; layer < model->block_cnt; ++layer) {
        for (int side = 0; side < 2; ++side) {
            for (auto ref : model->GetPagedKVCacheManagers(layer, side == 0)) {
                auto manager = ref.second;
                if (!manager || !manager->cudaData || manager->dims.size() != 4) continue;
                std::lock_guard<std::mutex> lock(manager->pageIndexLocker);
                if (manager->onRecordPage) continue;
                const int device = GetPointerDeviceId(manager->cudaData);
                state->managers.insert(manager);
                manager->onRecordPage = [state, manager, layer, side, device](int id, uint64_t hash) {
                    if (Qwen35SpillStatsEnabled())
                        Qwen35SpillStatsRef().onRecordPageCalls.fetch_add(1, std::memory_order_relaxed);
                    const Qwen35SpillKey key{hash, layer, side, device};
                    const uint64_t bytes = manager->GetBytes() / (size_t)manager->maxPages;
                    if (!bytes || bytes > Qwen35L2HostKVPoolLimitBytes()) return;
                    {
                        std::lock_guard<std::mutex> guard(state->poolMutex);
                        auto it = state->pool.find(key);
                        if (it != state->pool.end() && Qwen35SpillPageMatches(*it->second, manager)) return;
                    }
                    std::lock_guard<std::mutex> guard(state->queueMutex);
                    if (state->stopping || state->pending.count(key)) return;
                    if (state->queue.size() >= 16384) {
                        if (Qwen35SpillStatsEnabled())
                            Qwen35SpillStatsRef().queueDroppedTasks.fetch_add(1, std::memory_order_relaxed);
                        return;
                    }
                    // Record already owns pageIndexLocker. prepare_store keeps
                    // this immutable full page out of eviction until the copy
                    // worker completes; never wait for D2H on the request path.
                    manager->PickLocked(std::vector<int>{id});
                    state->pending.insert(key);
                    state->queue.push_back({manager, key, id, device});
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

static int Qwen35RestoreSpilledPages(Qwen3_5Model *model, ResponseContext *context,
                                    int wantTokens, int maxTokens) {
    if (Qwen35SpillStatsEnabled())
        Qwen35SpillStatsRef().restoreCalls.fetch_add(1, std::memory_order_relaxed);
    auto state = model->pagedSpillState;
    if (!state || !context || wantTokens <= 0 || wantTokens >= maxTokens) return 0;
#ifdef USE_CUDA
    const int pageLen = fastllm::GetPageLen();
    const int wantPages = wantTokens / pageLen;
    std::vector<uint64_t> identities;
    uint64_t hash = 0;
    const auto extraKeys = context->PrefixCachePageKeys();
    for (int p = 0; p < wantPages; ++p) {
        if (extraKeys && p >= (int)extraKeys->size()) return 0;
        hash = PagedCacheManager::HashTokenPrefixPage(hash,
            context->currentTokens.data() + p * pageLen, pageLen,
            extraKeys ? (*extraKeys)[p] : std::string());
        identities.push_back(hash);
    }
    struct Plan {
        PagedCacheManager *manager;
        int device;
        std::vector<int> ids;
        std::vector<std::shared_ptr<Qwen35SpilledPage>> host;
    };
    std::vector<Plan> plans;
    int missingPages = 0;
    // Resolve and protect every source before allocating/copying anything.
    // The GPU fast hit does no H2D. A partial host hit remains a miss.
    for (int layer = 0; layer < model->block_cnt; ++layer) {
        if (Qwen35LayerIsLinearAttention(model, layer)) continue;
        for (int side = 0; side < 2; ++side) {
            auto refs = model->GetPagedKVCacheManagers(layer, side == 0);
            if (refs.empty()) return 0;
            for (auto ref : refs) {
                auto manager = ref.second;
                if (!manager || !manager->cudaData || manager->pageLen != pageLen) return 0;
                Plan plan{manager, GetPointerDeviceId(manager->cudaData), {}, {}};
                manager->Query(context->currentTokens, plan.ids, extraKeys);
                if ((int)plan.ids.size() > wantPages) plan.ids.resize(wantPages);
                {
                    std::lock_guard<std::mutex> lock(manager->pageIndexLocker);
                    const int missing = wantPages - (int)plan.ids.size();
                    const int suffix = (maxTokens - wantTokens + pageLen - 1) / pageLen + 1;
                    if (manager->FreePageCount() < missing + suffix) return 0;
                }
                {
                    std::lock_guard<std::mutex> lock(state->poolMutex);
                    for (int p = plan.ids.size(); p < wantPages; ++p) {
                        auto it = state->pool.find({identities[p], layer, side, plan.device});
                        if (it == state->pool.end() || !Qwen35SpillPageMatches(*it->second, manager)) return 0;
                        it->second->lastUse = ++state->clock;
                        plan.host.push_back(it->second);
                        ++missingPages;
                    }
                }
                plans.push_back(std::move(plan));
            }
        }
    }
    if (!missingPages) return 0;
    // Hold both the resident prefix and newly allocated destination pages until
    // every pool has been filled/recorded. The scheduler then uses its normal
    // Query/Pick path, including correct per-device Data objects and shapes.
    struct Leases {
        std::vector<Plan> &plans;
        ~Leases() { for (auto &plan : plans) plan.manager->ReleasePageIndices(plan.ids); }
    };
    for (auto &plan : plans) plan.manager->Pick(plan.ids);
    Leases leases{plans};
    const int oldDevice = FastllmCudaGetDevice();
    for (auto &plan : plans) {
        FastllmCudaSetDevice(plan.device);
        const uint64_t bytes = plan.manager->GetBytes() / (size_t)plan.manager->maxPages;
        for (auto &host : plan.host) {
            int id = plan.manager->GetUnusedPageIndex(true);
            plan.ids.push_back(id);
            FastllmCudaCopyFromHostToDevice((uint8_t *)plan.manager->cudaData + (uint64_t)id * bytes,
                                          host->hostBytes.data(), bytes);
        }
        FastllmCudaSyncCurrentThreadStream();
        plan.manager->Record(context->currentTokens, plan.ids, extraKeys);
    }
    FastllmCudaSetDevice(oldDevice);
    if (Qwen35SpillStatsEnabled())
        Qwen35SpillStatsRef().restoreHitPages.fetch_add(missingPages, std::memory_order_relaxed);
    printf("[PrefixCache] spill restore: tokens=%d copies=%d want_pages=%d.\n",
           wantTokens, missingPages, wantPages);
    fflush(stdout);
    Qwen35PrintSpillStats("restore", true);
    return missingPages;
#else
    return 0;
#endif
}

void Qwen3_5Model::PreparePagedSpillPrefix(ResponseContext *context) {
    auto model = this;
    if (!Qwen35L2HostKVEnabled() || !context || context->cacheLen ||
        !context->CanUsePagedPrefixCache() || !model->pagedSpillState) return;
    const int maxTokens = context->currentTokens.size();
    const int pageLen = fastllm::GetPageLen();
    int maxCached = (maxTokens - 1) / pageLen * pageLen;
    while (maxCached > 0) {
        int length = 0;
        {
            std::lock_guard<std::mutex> lock(Qwen35LinearPrefixSnapshotsMutex());
            auto snapshot = Qwen35FindLinearPrefixSnapshotLocked(model, context->currentTokens,
                context->prefixCachePageKeys, maxCached, -1,
                model->RequiresMtpPrefixSnapshot(context), model->RequiresDFlashPrefixSnapshot(context),
                model->dflashLayers, model->dflashKvHeads, model->dflashHeadDim);
            if (!snapshot) return;
            length = snapshot->cachedLen;
        }
        if (Qwen35RestoreSpilledPages(model, context, length, maxTokens) > 0) return;
        maxCached = length - pageLen;
    }
}
