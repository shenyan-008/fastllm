// The worker retains the original startup/background prefetch path and adds
// request-scoped SSD reads.  Startup/background imports are hostOnly and never
// claim that the active request hit SSD; request tickets are published only
// after the scheduler calls Import(..., hostOnly=false) and adopts the pages.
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
    auto loadHostHint = [&](ResponseContext &ctx, const DiskPrefixCache::Checkpoint &row,
                            bool startup) {
        const auto start = Clock::now();
        auto reader = store->BeginRead();
        const auto allowHint = [&](uint64_t,uint64_t) {
            std::lock_guard<std::mutex> lock(prefetchMutex);
            return !prefetchStopping && requestReads.empty();
        };
        auto descriptor = reader.Load(row.key,row.identity,true,allowHint);
        if (!ready()) return false;
        if (!Import(&ctx,row,true,&reader,&descriptor)) return false;
        ++prefetchCompleted;
        PrefixCacheDebug("[Prefix SSD] prefetch: phase=background result=ready tokens=%d startup=%d ms=%.1f "
                    "queued=%llu completed=%llu.\n",row.length,startup ? 1 : 0,
                    std::chrono::duration<double,std::milli>(Clock::now()-start).count(),
                    (unsigned long long)prefetchQueued.load(),
                    (unsigned long long)prefetchCompleted.load());
        if (startup) return true;
        if ((int)ctx.currentTokens.size() <= row.length) {
            ctx.currentTokens.push_back(0);
            ctx.allTokens.push_back(0);
        }
        {
            std::unique_lock<std::mutex> lock(prefetchMutex);
            prefetchChanged.wait(lock,[&] { return prefetchReady || prefetchStopping; });
            if (prefetchStopping) return false;
        }
        std::unique_lock<std::mutex> contexts(model->dictLocker,std::try_to_lock);
        if (contexts.owns_lock()) {
            const bool active = std::any_of(model->responseContextDict.dicts.begin(),
                model->responseContextDict.dicts.end(), [](const auto &entry) {
                    return entry.second && !entry.second->isEnding && !entry.second->isAbort;
                });
            std::unique_lock<std::mutex> forward(model->forwardLocker,std::try_to_lock);
            if (!active && forward.owns_lock()) model->PreparePagedSpillPrefix(&ctx,true);
        }
        return true;
    };

    // Preserve the established startup warmup contract.  L2 is optional: if
    // disabled, skip host warmup but keep this worker alive for request reads.
    uint64_t startupBytes = 0;
    int warmed = 0;
    if (Qwen35L2HostKVEnabled() && tokenBytes > 0) {
        try {
            const auto hints = store->GetMetadata("restart-prefix-v1:" + identity);
            const auto lengths = store->CheckpointLengths(family,
                (int)std::min<uint64_t>(INT_MAX,limit/tokenBytes),"prefix",true);
            struct StartupCandidate { DiskPrefixCache::Checkpoint row; Json context; };
            std::vector<StartupCandidate> candidates;
            std::set<std::string> seen;
            for (const auto &hint : hints["hints"].array_items()) {
                { std::lock_guard<std::mutex> lock(prefetchMutex);
                  if (prefetchStopping || !requestReads.empty()) break; }
                ResponseContext ctx;
                LoadPrefetchContext(hint["context"],ctx);
                // Hints carry the canonical token context, but their recorded
                // length may exceed the host budget. Search every committed
                // checkpoint for that context and choose the longest eligible
                // one that fits the current L2 capacity.
                std::vector<std::pair<int,std::string>> wanted;
                for (int length : lengths) {
                    if (length > 0 && length <= (int)ctx.allTokens.size())
                        wanted.push_back({length,Prefix(&ctx,length)});
                }
                for (const auto &row : store->MatchPrefixes(family,wanted,"prefix",true))
                    if (eligible(row) && seen.insert(row.key).second)
                        candidates.push_back({row,hint["context"]});
            }
            std::stable_sort(candidates.begin(),candidates.end(),[](const auto &a,const auto &b) {
                return a.row.length > b.row.length;
            });
            for (const auto &candidate : candidates) {
                { std::lock_guard<std::mutex> lock(prefetchMutex);
                  if (prefetchStopping || !requestReads.empty()) break; }
                if ((uint64_t)candidate.row.length*tokenBytes > limit-startupBytes) continue;
                ResponseContext ctx;
                LoadPrefetchContext(candidate.context,ctx);
                if (loadHostHint(ctx,candidate.row,true)) {
                    startupBytes += (uint64_t)candidate.row.length*tokenBytes; ++warmed;
                }
                if (warmed >= 2) break;
            }
        } catch (const std::exception &error) {
            std::fprintf(stderr,"[Prefix SSD] startup prefetch miss: %s.\n",error.what());
        }
    }
    PrefixCacheInfo("[Prefix SSD] startup prefetch complete: prefixes=%d host_cache=%.2f GiB L2=%s.\n",
                    warmed,startupBytes / 1073741824.0,Qwen35L2HostKVEnabled() ? "on" : "off");
    PrefixCacheDebug("[Prefix SSD] startup prefetch dispatched: warmed=%d host_bytes=%llu l2=%s.\n",
                warmed,(unsigned long long)startupBytes,Qwen35L2HostKVEnabled() ? "on" : "off");

    for (;;) {
        std::shared_ptr<ReadTicket> ticket;
        Json request;
        bool isRequestRead = false;
        {
            std::unique_lock<std::mutex> lock(prefetchMutex);
            prefetchChanged.wait(lock,[&] {
                return prefetchStopping || !requestReads.empty() || !prefetchQueue.empty();
            });
            if (prefetchStopping) break;
            // Request-scoped reads have priority over queued best-effort hints.
            if (!requestReads.empty()) {
                ticket = requestReads.front(); requestReads.pop_front();
                isRequestRead = true;
            } else {
                request = std::move(prefetchQueue.front());
                prefetchQueue.pop_front();
            }
        }

        if (isRequestRead) {
            if (!ticket->cancelled.load()) {
                const auto begin = Clock::now();
                try {
                    ticket->reader = std::make_unique<DiskPrefixCache::ReadSession>(store->BeginRead());
                    const auto progress = [ticket](uint64_t bytes,uint64_t discovered) {
                        ticket->discoveredBytes.fetch_add(discovered,std::memory_order_relaxed);
                        ticket->verifiedBytes.fetch_add(bytes,std::memory_order_relaxed);
                        return !ticket->cancelled.load(std::memory_order_acquire) &&
                               Clock::now() < ticket->deadline;
                    };
                    ticket->state = ticket->reader->Load(ticket->candidate.key,
                                                         ticket->candidate.identity,true,progress);
                    ticket->loadedBytes = ticket->reader->LoadedBytesCount();
                    ticket->ok = !ticket->cancelled.load() && Clock::now() < ticket->deadline;
                } catch (const std::exception &error) {
                    ticket->error = error.what();
                }
                ticket->readMs = std::chrono::duration<double,std::milli>(Clock::now()-begin).count();
                if (ticket->error.empty() && !ticket->ok) ticket->error = "ssd_read_cancelled_or_timeout";
                PrefixCacheDebug("[Prefix SSD] request-read-complete: request=%llu bytes=%llu/%llu "
                            "total_state=%s read_ms=%.1f speed_mib_s=%.1f adopted=0 result=%s.\n",
                            (unsigned long long)ticket->id,(unsigned long long)ticket->verifiedBytes.load(),
                            (unsigned long long)ticket->discoveredBytes.load(),ticket->ok ? "complete" : "incomplete",
                            ticket->readMs,ticket->readMs > 0 ?
                                ticket->verifiedBytes.load()/1048576.0*1000/ticket->readMs : 0,
                            ticket->ok ? "ready" : "failed");
                if (ticket->ok) ++prefetchCompleted; else ++prefetchMisses;
            }
            ticket->done.store(true,std::memory_order_release);
            model->dictCV.notify_all();
            // Keep at most one full request payload alive until the scheduler
            // has either adopted it or cancelled/timed it out.
            {
                std::unique_lock<std::mutex> lock(prefetchMutex);
                prefetchChanged.wait(lock,[&] {
                    return prefetchStopping || ticket->consumed.load();
                });
                if (prefetchStopping) break;
            }
            continue;
        }

        bool loaded = false;
        const std::string requestKey = request["request_key"].string_value();
        try {
            ResponseContext ctx;
            LoadPrefetchContext(request["context"],ctx);
            auto lengths = store->CheckpointLengths(family,ctx.allTokens.size()-1,"prefix",true);
            std::vector<std::pair<int,std::string>> wanted;
            for (int length : lengths)
                if (length > 0 && tokenBytes > 0 && (uint64_t)length <= limit/tokenBytes)
                    wanted.push_back({length,Prefix(&ctx,length)});
            auto rows = store->MatchPrefixes(family,wanted,"prefix",true);
            for (const auto &row : rows) {
                if (!eligible(row)) continue;
                if (loadHostHint(ctx,row,false)) { loaded = true; break; }
            }
        } catch (const std::exception &error) {
            std::fprintf(stderr,"[Prefix SSD] prefetch miss: %s.\n",error.what());
        }
        if (!loaded) ++prefetchMisses;
        {
            std::lock_guard<std::mutex> lock(prefetchMutex);
            prefetchPending.erase(requestKey);
        }
    }
}
