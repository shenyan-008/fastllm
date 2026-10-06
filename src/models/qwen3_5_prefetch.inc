// Included after Qwen35PersistentCache's declaration. Storage reads reuse its
// verified Import parser; no private disk format or second allocator is added.
// SGLang's best_effort prefetch policy allows the active request to compute.
void Qwen35PersistentCache::PrefetchWork() {
    const std::string native = Dtype(model->kvCacheDataType);
    const uint64_t limit = Qwen35L2HostKVPoolLimitBytes();
    uint64_t tokenBytes = 0;
    for (int layer = 0; layer < model->block_cnt; ++layer)
        if (!Qwen35LayerIsLinearAttention(model,layer))
            tokenBytes += 2ULL * model->num_key_value_heads * model->head_dim *
                (model->kvCacheDataType == DataType::FP8_E4M3 ? 1 : 2);
    auto eligible = [&](const DiskPrefixCache::Checkpoint &row) {
        return row.kvDtype == native && row.length > 0 && tokenBytes > 0 &&
            row.length % fastllm::GetPageLen() == 0 &&
            (uint64_t)row.length <= limit / tokenBytes && row.identity == identity;
    };
    auto ready = [&]() {
        std::unique_lock<std::mutex> lock(prefetchMutex);
        while (!prefetchReady && !prefetchStopping &&
               !model->threadTpWeightsPrepared.load(std::memory_order_acquire))
            prefetchChanged.wait_for(lock,std::chrono::milliseconds(10));
        return !prefetchStopping;
    };
    auto load = [&](ResponseContext &ctx, const DiskPrefixCache::Checkpoint &row, bool startup) {
        const auto start = Clock::now();
        auto reader = store->BeginRead();
        auto descriptor = reader.Load(row.key,row.identity);
        if (!ready()) return false;
        // Only CPU host pages and immutable snapshots become visible. The
        // active request's tensors, cacheLen and token position never change.
        if (!Import(&ctx,row,true,&reader,&descriptor)) return false;
        ++prefetchCompleted;
        std::printf("[Prefix SSD] prefetch: result=ready tokens=%d startup=%d ms=%.1f "
                    "queued=%llu completed=%llu.\n",row.length,startup ? 1 : 0,
                    std::chrono::duration<double,std::milli>(Clock::now()-start).count(),
                    (unsigned long long)prefetchQueued.load(),
                    (unsigned long long)prefetchCompleted.load());
        std::fflush(stdout);
        // Startup warms the host tier while GPU warmup continues. A user
        // request can promote from ready RAM immediately; do not serialize
        // subsequent CPU hints behind the final GPU-pool readiness signal.
        if (startup) return true;
        // Promotion is best effort: only genuinely free GPU pages are used.
        // The request path's try-lock falls through to its normal cache query.
        if ((int)ctx.currentTokens.size() <= row.length) {
            ctx.currentTokens.push_back(0);
            ctx.allTokens.push_back(0);
        }
        // CPU payloads may be ready during provisional GPU warmup. Actual
        // promotion waits on the final-pool signal, outside any request.
        {
            std::unique_lock<std::mutex> lock(prefetchMutex);
            prefetchChanged.wait(lock,[&] { return prefetchReady || prefetchStopping; });
            if (prefetchStopping) return false;
        }
        // Reuse the model's existing forward lock. Publishing extra GPU pages
        // during a live prefill must not race its page/graph metadata. Busy
        // compute keeps running; the verified RAM copy remains immediately usable.
        std::unique_lock<std::mutex> contexts(model->dictLocker, std::try_to_lock);
        if (contexts.owns_lock()) {
            const bool active = std::any_of(model->responseContextDict.dicts.begin(),
                model->responseContextDict.dicts.end(), [](const auto &entry) {
                    return entry.second && !entry.second->isEnding && !entry.second->isAbort;
                });
            std::unique_lock<std::mutex> forward(model->forwardLocker, std::try_to_lock);
            if (!active && forward.owns_lock()) model->PreparePagedSpillPrefix(&ctx,true);
        }
        return true;
    };
    // Recent canonical contexts are hints in the existing metadata table.
    // Root integrity is still checked by Load; old caches without hints remain
    // available through on-demand background lookup.
    uint64_t startupBytes = 0;
    int warmed = 0;
    try {
        const auto hints = store->GetMetadata("restart-prefix-v1:" + identity);
        for (const auto &hint : hints["hints"].array_items()) {
            { std::lock_guard<std::mutex> lock(prefetchMutex); if (prefetchStopping) break; }
            ResponseContext ctx;
            LoadPrefetchContext(hint["context"],ctx);
            const int length = hint["length"].int_value();
            if (length <= 0 || length > (int)ctx.allTokens.size()) continue;
            auto rows = store->ListCheckpoints(identity,family,length,"prefix",Prefix(&ctx,length));
            auto found = std::find_if(rows.begin(),rows.end(),[&](const auto &row) {
                return row.key == hint["key"].string_value() && row.length == length && eligible(row);
            });
            if (found == rows.end() || (uint64_t)length*tokenBytes > limit-startupBytes) continue;
            if (load(ctx,*found,true)) { startupBytes += (uint64_t)length*tokenBytes; ++warmed; }
            if (warmed >= 2) break;
        }
    } catch (const std::exception &error) {
        std::fprintf(stderr,"[Prefix SSD] startup prefetch miss: %s.\n",error.what());
    }
    std::printf("[Prefix SSD] startup prefetch dispatched: warmed=%d host_bytes=%llu.\n",
                warmed,(unsigned long long)startupBytes);
    std::fflush(stdout);
    for (;;) {
        Json request;
        {
            std::unique_lock<std::mutex> lock(prefetchMutex);
            prefetchChanged.wait(lock,[&] { return prefetchStopping || !prefetchQueue.empty(); });
            if (prefetchStopping) break;
            request = std::move(prefetchQueue.front());
            prefetchQueue.pop_front();
        }
        bool loaded = false;
        try {
            ResponseContext ctx;
            LoadPrefetchContext(request["context"],ctx);
            auto lengths = store->CheckpointLengths(family,ctx.allTokens.size()-1);
            std::vector<std::pair<int,std::string>> wanted;
            for (int length : lengths) if (length > 0 && (uint64_t)length <= limit / std::max<uint64_t>(1,tokenBytes))
                wanted.push_back({length,Prefix(&ctx,length)});
            auto rows = store->MatchPrefixes(family,wanted);
            for (const auto &row : rows) {
                if (!eligible(row)) continue;
                if (load(ctx,row,false)) { loaded = true; break; }
            }
        } catch (const std::exception &error) {
            std::fprintf(stderr,"[Prefix SSD] prefetch miss: %s.\n",error.what());
        }
        if (!loaded) ++prefetchMisses;
        {
            std::lock_guard<std::mutex> lock(prefetchMutex);
            prefetchPending.erase(request["request_key"].string_value());
        }
    }
}
