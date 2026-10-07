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
    std::list<Qwen35SpillKey>::iterator lruPosition;
    std::shared_ptr<Qwen35PrefixWriteStatus> writeStatus;
    bool fromSSD = false;
};

struct Qwen35SpillTask {
    PagedCacheManager *manager = nullptr;
    Qwen35SpillKey key;
    int pageId = -1;
    int device = -1;
    std::shared_ptr<void> producerReady;
    std::shared_ptr<Qwen35PrefixWriteStatus> writeStatus;
};

struct Qwen35SpillState {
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
    std::map<int, std::shared_ptr<void>> producerReady;
    void *storeHost = nullptr, *loadHost = nullptr;
    size_t stagingBytes = 0;
    uint64_t bytes = 0, clock = 0;
    std::atomic<bool> stopping{false};
    std::atomic<bool> prefetchStopping{false};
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
static bool Qwen35SpillEvictFor(Qwen35SpillState &state, uint64_t bytes) {
    const uint64_t limit = Qwen35L2HostKVPoolLimitBytes();
    if (limit == 0) return true;
    while (state.bytes + bytes > limit && !state.pool.empty()) {
        auto victim = std::find_if(state.lru.begin(), state.lru.end(), [&](const auto &key) {
            const auto &page = state.pool.at(key);
            // SGLang backup-before-demotion: an admitted write is not an ack.
            // Keep the recoverable prefix until its existing SSD COMMIT succeeds.
            return !page->writeStatus || page->writeStatus->state.load(std::memory_order_acquire) == 1;
        });
        if (victim == state.lru.end()) return false;
        auto oldest = state.pool.find(*victim);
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

static void Qwen35SpillWorkerOnce(Qwen35SpillState &state, const std::vector<Qwen35SpillTask> &tasks) {
    struct ReleaseLeases {
        const std::vector<Qwen35SpillTask> &tasks;
        ~ReleaseLeases() { for (auto &task : tasks) task.manager->ReleasePageIndex(task.pageId); }
    } leases{tasks};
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
                state.lru.splice(state.lru.end(), state.lru, old->second->lruPosition);
                continue;
            }
            const uint64_t removed = old->second->hostBytes.size();
            state.bytes -= removed;
            state.lru.erase(old->second->lruPosition);
            state.pool.erase(old);
            if (Qwen35SpillStatsEnabled())
                Qwen35SpillStatsRef().poolBytes.fetch_sub(removed, std::memory_order_relaxed);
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
        state.pool.emplace(tasks[i].key, std::move(copy));
        state.bytes += bytes;
        if (Qwen35SpillStatsEnabled()) {
            auto &stats = Qwen35SpillStatsRef();
            stats.poolBytes.fetch_add(bytes, std::memory_order_relaxed);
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
                std::lock_guard<std::mutex> lock(ref.second->pageIndexLocker);
                ref.second->onRecordPage = {};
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
                        if (it != state->pool.end() && Qwen35SpillPageMatches(*it->second, manager)) {
                            state->lru.splice(state->lru.end(), state->lru, it->second->lruPosition);
                            return;
                        }
                    }
                    std::lock_guard<std::mutex> guard(state->queueMutex);
                    if (state->stopping || state->pending.count(key)) return;
                    // Record already owns pageIndexLocker. prepare_store keeps
                    // this immutable full page out of eviction until the copy
                    // worker completes; never wait for D2H on the request path.
                    manager->PickLocked(std::vector<int>{id});
                    state->pending.insert(key);
                    std::shared_ptr<Qwen35PrefixWriteStatus> writeStatus;
                    {
                        std::lock_guard<std::mutex> host(state->poolMutex);
                        auto found = state->writeStatuses.find(hash);
                        if (found != state->writeStatuses.end()) writeStatus = found->second;
                    }
                    // Pinned physical pages bound this queue. A fixed task-count
                    // limit must not silently discard a GPU->RAM backup.
                    state->queue.push_back({manager, key, id, device,
                        state->producerReady[device], std::move(writeStatus)});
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

void Qwen3_5Model::RecordPagedSpillEvents() {
#ifdef USE_CUDA
    auto state = pagedSpillState;
    if (!state || !Qwen35L2HostKVEnabled()) return;
    std::map<int,std::shared_ptr<void>> events;
    std::mutex eventMutex;
    auto record = [&](int device) {
        const int old = FastllmCudaGetDevice();
        FastllmCudaSetDevice(device);
        auto event = std::shared_ptr<void>(FastllmCudaEventCreate(),[device](void *event) {
            const int old = FastllmCudaGetDevice();
            FastllmCudaSetDevice(device); FastllmCudaEventDestroy(event); FastllmCudaSetDevice(old);
        });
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
    } else for (auto &stream : state->storeStreams) record(stream.first);
    std::lock_guard<std::mutex> lock(state->queueMutex);
    state->producerReady = std::move(events);
#endif
}

// Publish only fully verified CPU pages. This function is called by the SSD
// read worker after Import has validated complete KV coverage for every rank.
static bool Qwen35StoreHostKV(Qwen3_5Model *model, ResponseContext *context, int length,
                              int layer, int side, int rank, const std::vector<uint8_t> &bytes,
                              DataType type, int pageLen, int heads, int dim) {
    auto state = model->pagedSpillState;
    if (!state) return false;
    const size_t pageBytes = (size_t)pageLen*heads*dim*(type == DataType::FP8_E4M3 ? 1 : 2);
    const int pages = length / pageLen;
    if (!pageBytes || bytes.size() != (size_t)pages * pageBytes ||
        bytes.size() > Qwen35L2HostKVPoolLimitBytes()) return false;
    const int device = rank;
    uint64_t identity = 0;
    auto extra = context->PrefixCachePageKeys();
    for (int p = 0; p < pages; ++p) {
        if (extra && p >= (int)extra->size()) return false;
        identity = PagedCacheManager::HashTokenPrefixPage(identity,
            context->allTokens.data() + p * pageLen, pageLen,
            extra ? (*extra)[p] : std::string());
        const Qwen35SpillKey key{identity, layer, side, device};
        auto copy = std::make_shared<Qwen35SpilledPage>();
        copy->dataType = type;
        copy->pageLen = pageLen;
        copy->heads = heads;
        copy->dim = dim;
        copy->writeStatus = std::make_shared<Qwen35PrefixWriteStatus>();
        copy->writeStatus->state.store(1); // Import already verified a durable root.
        copy->fromSSD = true;
        copy->hostBytes.assign(bytes.begin() + (size_t)p * pageBytes,
                               bytes.begin() + (size_t)(p + 1) * pageBytes);
        std::unique_lock<std::mutex> lock(state->poolMutex);
        auto old = state->pool.find(key);
        if (old != state->pool.end()) {
            const uint64_t removed = old->second->hostBytes.size();
            state->bytes -= removed;
            state->lru.erase(old->second->lruPosition);
            state->pool.erase(old);
            if (Qwen35SpillStatsEnabled())
                Qwen35SpillStatsRef().poolBytes.fetch_sub(removed, std::memory_order_relaxed);
        }
        while (!Qwen35SpillEvictFor(*state, pageBytes)) {
            if (state->stopping.load() || state->prefetchStopping.load()) return false;
            state->poolChanged.wait_for(lock, std::chrono::milliseconds(10));
        }
        state->lru.push_back(key);
        copy->lruPosition = std::prev(state->lru.end());
        state->pool.emplace(key, std::move(copy));
        state->bytes += pageBytes;
        if (Qwen35SpillStatsEnabled())
            Qwen35SpillStatsRef().poolBytes.fetch_add(pageBytes, std::memory_order_relaxed);
    }
    return true;
}

static int Qwen35RestoreSpilledPages(Qwen3_5Model *model, ResponseContext *context,
                                    int wantTokens, int maxTokens, bool background) {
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
    struct Leases {
        std::vector<Plan> &plans;
        ~Leases() { for (auto &plan : plans) plan.manager->ReleasePageIndices(plan.ids); }
    } leases{plans};
    int missingPages = 0, ssdPages = 0;
    for (int layer = 0; layer < model->block_cnt; ++layer) {
        if (Qwen35LayerIsLinearAttention(model, layer)) continue;
        for (int side = 0; side < 2; ++side) {
            auto refs = model->GetPagedKVCacheManagers(layer, side == 0);
            if (refs.empty()) return 0;
            for (auto ref : refs) {
                auto manager = ref.second;
                if (!manager || !manager->cudaData || manager->pageLen != pageLen) return 0;
                plans.push_back({manager, ref.first, {}, {}});
                auto &plan = plans.back();
                manager->Query(context->currentTokens, plan.ids, extraKeys, nullptr, true);
                if ((int)plan.ids.size() > wantPages) {
                    std::vector<int> unused(plan.ids.begin() + wantPages, plan.ids.end());
                    manager->ReleasePageIndices(unused);
                    plan.ids.resize(wantPages);
                }
                {
                    std::lock_guard<std::mutex> lock(manager->pageIndexLocker);
                    const int missing = wantPages - (int)plan.ids.size();
                    const int suffix = (maxTokens - wantTokens + pageLen - 1) / pageLen + 1;
                    // A background warmup must not displace resident hot KV.
                    const int available = background ? (int)manager->freePages.size() : manager->FreePageCount();
                    if (available < missing + suffix) return 0;
                }
                {
                    std::unique_lock<std::mutex> lock(state->poolMutex, std::try_to_lock);
                    if (!lock.owns_lock()) return 0;
                    for (int p = plan.ids.size(); p < wantPages; ++p) {
                        auto it = state->pool.find({identities[p], layer, side, plan.device});
                        if (it == state->pool.end() || !Qwen35SpillPageMatches(*it->second, manager)) return 0;
                        state->lru.splice(state->lru.end(), state->lru, it->second->lruPosition);
                        plan.host.push_back(it->second);
                        if (it->second->fromSSD) ++ssdPages;
                        ++missingPages;
                    }
                }
            }
        }
    }
    if (!missingPages) return 0;
    uint64_t transferBytes = 0;
    for (const auto &plan : plans)
        transferBytes += plan.host.size() * (plan.manager->GetBytes() / (size_t)plan.manager->maxPages);
    const auto restoreBegin = std::chrono::steady_clock::now();
    std::printf("[PrefixCache] restore-begin: tier=L2(HOST) candidate_tokens=%d payload_bytes=%llu background=%d.\n",
                wantTokens,(unsigned long long)transferBytes,background ? 1 : 0);
    std::fflush(stdout);
    const int oldDevice = FastllmCudaGetDevice();
    struct RestoreDevice { int old; ~RestoreDevice() { FastllmCudaSetDevice(old); } } restore{oldDevice};
    for (auto &plan : plans) {
        FastllmCudaSetDevice(plan.device);
        void *stream = state->loadStreams.at(plan.device);
        const size_t bytes = plan.manager->GetBytes() / (size_t)plan.manager->maxPages;
        for (size_t begin = 0; begin < plan.host.size();) {
            const size_t count = std::min(plan.host.size() - begin, state->stagingBytes / bytes);
            if (!count) return 0;
            for (size_t p = 0; p < count; ++p) {
                memcpy((uint8_t *)state->loadHost + p * bytes,
                       plan.host[begin + p]->hostBytes.data(), bytes);
                int id = plan.manager->GetUnusedPageIndex(true, background);
                if (id < 0) {
                    FastllmCudaStreamSynchronize(stream);
                    return 0;
                }
                plan.ids.push_back(id);
                FastllmCudaCopyFromPinnedHostToDeviceAsync(
                    (uint8_t *)plan.manager->cudaData + (uint64_t)id * bytes,
                    (uint8_t *)state->loadHost + p * bytes, bytes, stream);
            }
            FastllmCudaStreamSynchronize(stream);
            begin += count;
        }
        plan.manager->Record(context->currentTokens, plan.ids, extraKeys);
    }
    const double restoreMs = std::chrono::duration<double,std::milli>(
        std::chrono::steady_clock::now()-restoreBegin).count();
    if (!background) {
        context->prefixRestore.tier = PrefixCacheRestoreStatus::Host;
        context->prefixRestore.phase = PrefixCacheRestoreStatus::Ready;
        context->prefixRestore.candidateTokens = wantTokens;
        context->prefixRestore.loadedBytes = transferBytes;
        context->prefixRestore.hostComponents = context->prefixRestore.requiredComponents;
        context->prefixRestore.loadingState = PrefixCacheRecord::Ready;
        context->prefixRestore.restoreMs = context->prefixRestore.totalMs = restoreMs;
    }
    std::printf("[PrefixCache] restore-ready: tier=L2(HOST) candidate_tokens=%d payload_bytes=%llu "
                "restore_ms=%.1f transfer_mib_s=%.1f adopted=0 background=%d.\n",
                wantTokens,(unsigned long long)transferBytes,restoreMs,
                restoreMs > 0 ? transferBytes/1048576.0*1000/restoreMs : 0,background ? 1 : 0);
    std::fflush(stdout);
    if (Qwen35SpillStatsEnabled())
        Qwen35SpillStatsRef().restoreHitPages.fetch_add(missingPages, std::memory_order_relaxed);
    printf("[PrefixCache] spill restore: tokens=%d copies=%d want_pages=%d background=%d ssd_copies=%d.\n",
           wantTokens, missingPages, wantPages, background ? 1 : 0, ssdPages);
    fflush(stdout);
    Qwen35PrintSpillStats("restore", true);
    return missingPages;
#else
    return 0;
#endif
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
