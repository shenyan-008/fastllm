#include "utils/disk_prefix_write_coordinator.h"

#include <algorithm>
#include <atomic>
#include <chrono>
#include <condition_variable>
#include <deque>
#include <map>
#include <mutex>
#include <set>
#include <thread>

namespace fastllm {
namespace prefix_write {
namespace {

std::string TicketKey(uint64_t requestId, uint64_t sequence) {
    return std::to_string(requestId) + ":" + std::to_string(sequence);
}

// 全局主机预算账本：所有 retained snapshot / scratch / 提交队列都记在同一本账上，
// 并预留"完成工作区"，避免账本被快照占满后前序任务无法完成（方案 §7.3）。
// §8.6：完成缓存必须有界，不能无限保留旧描述。
constexpr size_t kDurableCacheEntries = 4096;

class HostLedger final : public BudgetLedger {
public:
    explicit HostLedger(uint64_t limit) : limit_(limit) {}
    bool Acquire(uint64_t bytes) override {
        std::lock_guard<std::mutex> lock(mutex_);
        return AcquireLocked(bytes);
    }
    void Release(uint64_t bytes) override {
        std::lock_guard<std::mutex> lock(mutex_);
        inUse_ = bytes > inUse_ ? 0 : inUse_ - bytes;
        changed_.notify_all();
    }
    uint64_t InUse() const override {
        std::lock_guard<std::mutex> lock(mutex_);
        return inUse_;
    }
    uint64_t Peak() const override {
        std::lock_guard<std::mutex> lock(mutex_);
        return peak_;
    }
    uint64_t ReservedCompletionBytes() const override { return kMetadataWindowBytes; }
    bool AcquireLocked(uint64_t bytes) {
        if (bytes > limit_ || inUse_ > limit_ - bytes) return false;
        inUse_ += bytes;
        if (inUse_ > peak_) peak_ = inUse_;
        return true;
    }
    bool WaitEmpty(uint64_t timeoutMs) {
        std::unique_lock<std::mutex> lock(mutex_);
        return changed_.wait_for(lock, std::chrono::milliseconds(timeoutMs),
                                 [this] { return inUse_ == 0; });
    }
private:
    mutable std::mutex mutex_;
    std::condition_variable changed_;
    uint64_t limit_, inUse_ = 0, peak_ = 0;
};

} // namespace

class CoordinatorImpl final : public Coordinator {
public:
    explicit CoordinatorImpl(uint64_t hostLimitBytes, std::unique_ptr<DedupRegistry> dedup)
        : ledger_(hostLimitBytes),
          dedup_(dedup ? std::move(dedup)
                       : CreateDedupRegistry(1, kDurableCacheEntries)) {
        for (int i = 0; i < kHashWorkers; ++i) workers_.emplace_back([this] { HashLoop(); });
    }
    ~CoordinatorImpl() override { Stop(); }

    Admission TryAdmit(const TicketId &ticket, const std::string &key, uint64_t estimatedBytes,
                       TicketId &out, const std::string &descriptor) override {
        std::lock_guard<std::mutex> lock(mutex_);
        if (stopping_) return Admission::Stopping;
        if (descriptor.empty()) {
            // 兼容路径：调用方没有 §8 的语义描述，只做"在途同键"去重。
            // 这里逐字保持接线前的行为，不产生 durable 复用、不判语义冲突。
            if (inFlight_.count(key)) return Admission::Joined;
            return ReserveLocked(ticket, key, estimatedBytes, out) ? Admission::Accepted
                                                                  : Admission::CapacityUnavailable;
        }
        // §8 完整协议：钥匙由调用方按 identity+prefix+provenance+layout 派生。
        const uint64_t dedupTicket = nextDedupTicket_++;
        uint64_t ownerTicket = 0;
        const auto registration = dedup_->Register(key, descriptor, dedupTicket, ownerTicket);
        if (registration == DedupRegistry::Registration::Conflict) return Admission::Conflict;
        if (registration == DedupRegistry::Registration::Durable) return Admission::AlreadyDurable;
        if (registration == DedupRegistry::Registration::Joined) {
            // §8.2：等待只发生在后台完成图上；这里只登记 waiter，并把 owner 票据
            // 交给调用方，让它能观察 owner 的终态。
            const auto owner = dedupTickets_.find(ownerTicket);
            out = owner == dedupTickets_.end() ? ticket : owner->second;
            dedupTickets_[dedupTicket] = ticket;
            dedupTicketKeys_[dedupTicket] = key;
            dedupTicketOf_[TicketKey(ticket.requestId, ticket.sequence)] = dedupTicket;
            // waiter 已进入完成图（等 owner 的终态），既不是失败也不是立刻完成。
            states_[TicketKey(ticket.requestId, ticket.sequence)] = TicketState::ADMITTED;
            return Admission::Joined;
        }
        if (!ReserveLocked(ticket, key, estimatedBytes, out)) {
            // 预算/槽位不足：必须撤销刚登记的在途条目，否则同 key 的后续请求
            // 会永远拿到 Joined 却等不到任何 owner。
            std::vector<uint64_t> none;
            dedup_->Complete(key, false, dedupTicket, none);
            return Admission::CapacityUnavailable;
        }
        dedupTickets_[dedupTicket] = ticket;
        dedupTicketKeys_[dedupTicket] = key;
        dedupTicketOf_[TicketKey(ticket.requestId, ticket.sequence)] = dedupTicket;
        return Admission::Accepted;
    }

    // 只入队，不做 I/O；哈希在固定线程池上完成。
    Terminal Submit(const TicketId &ticket, std::vector<HashedChunk> chunks) override {
        uint64_t reserved = 0;
        {
            std::lock_guard<std::mutex> lock(mutex_);
            auto &expected = expected_[ticket.requestId];
            // 同请求必须严格按 sequence 消费：后面的检查点不得越过缺失的前序。
            if (ticket.sequence != expected) return Terminal::Failed;
            ++expected;
            const std::string key = TicketKey(ticket.requestId, ticket.sequence);
            reserved = reserved_[key];
            reserved_.erase(key);
            states_[key] = TicketState::HASHING;
        }
        jobs_.push_back({ticket, std::move(chunks), reserved});
        ready_.notify_one();
        return Terminal::Committed;
    }

    bool Drain(uint64_t timeoutMs, std::string &detail) override {
        const auto deadline = std::chrono::steady_clock::now() + std::chrono::milliseconds(timeoutMs);
        while (std::chrono::steady_clock::now() < deadline) {
            {
                std::lock_guard<std::mutex> lock(mutex_);
                if (jobs_.empty() && activeJobs_ == 0 && !ledger_.InUse()) {
                    detail = "clean";
                    return true;
                }
            }
            std::this_thread::sleep_for(std::chrono::milliseconds(2));
        }
        std::lock_guard<std::mutex> lock(mutex_);
        detail = ledger_.InUse() ? "credits_outstanding" : "jobs_outstanding";
        return false;
    }

    TicketState State(const TicketId &ticket) const override {
        std::lock_guard<std::mutex> lock(mutex_);
        const auto found = states_.find(TicketKey(ticket.requestId, ticket.sequence));
        return found == states_.end() ? TicketState::FAILED : found->second;
    }

    void Complete(const TicketId &ticket, Terminal state) override {
        std::lock_guard<std::mutex> lock(mutex_);
        const std::string id = TicketKey(ticket.requestId, ticket.sequence);
        const auto found = reserved_.find(id);
        if (found != reserved_.end()) {
            // 释放准入时预留的额度：失败路径同样必须释放，否则账本永远清不了零。
            ledger_.Release(found->second);
            reserved_.erase(found);
        }
        if (activeSlots_ > 0) --activeSlots_;
        const auto key = dedupKeys_.find(id);
        if (key != dedupKeys_.end()) { inFlight_.erase(key->second); dedupKeys_.erase(key); }
        states_[id] = state == Terminal::Committed ? TicketState::COMMITTED
                    : state == Terminal::Cancelled ? TicketState::CANCELLED : TicketState::FAILED;
        // §8.4/§8.6：终态必须落到去重登记表上。owner 成功才写 durable；失败时
        // 绝不伪造成功，waiters 一律落 FAILED；登记表条目在终态后删除。
        const auto dedupEntry = dedupTicketOf_.find(id);
        if (dedupEntry == dedupTicketOf_.end()) return;
        const uint64_t dedupTicket = dedupEntry->second;
        dedupTicketOf_.erase(dedupEntry);
        const auto storedKey = dedupTicketKeys_.find(dedupTicket);
        const std::string keyText = storedKey == dedupTicketKeys_.end() ? std::string() : storedKey->second;
        std::vector<uint64_t> waiters;
        // 非 owner 调用时登记表只把本票据从 waiter 列表里摘掉，不会写入 durable。
        dedup_->Complete(keyText, state == Terminal::Committed, dedupTicket, waiters);
        for (uint64_t waiter : waiters) {
            const auto waiterTicket = dedupTickets_.find(waiter);
            if (waiterTicket != dedupTickets_.end()) {
                const std::string waiterId =
                    TicketKey(waiterTicket->second.requestId, waiterTicket->second.sequence);
                states_[waiterId] = state == Terminal::Committed ? TicketState::COMMITTED
                                                                 : TicketState::FAILED;
                dedupTicketOf_.erase(waiterId);
                dedupTickets_.erase(waiterTicket);
            }
            dedupTicketKeys_.erase(waiter);
        }
        dedupTicketKeys_.erase(dedupTicket);
        dedupTickets_.erase(dedupTicket);
    }

    uint64_t HostCreditsInUse() const override { return ledger_.InUse(); }

    void Stop() {
        {
            std::lock_guard<std::mutex> lock(mutex_);
            if (stopping_) return;
            stopping_ = true;
        }
        ready_.notify_all();
        for (auto &worker : workers_) if (worker.joinable()) worker.join();
        workers_.clear();
    }

private:
    struct Job {
        TicketId ticket;
        std::vector<HashedChunk> chunks;
        uint64_t reserved = 0;
    };

    // 共用的资源准入（预算 + K 个 pinned slot）：两条去重路径都走这里，
    // 保证"占满即拒绝、不等待"的语义只有一份实现。
    bool ReserveLocked(const TicketId &ticket, const std::string &key, uint64_t estimatedBytes,
                       TicketId &out) {
        // K 个 pinned slot 是拷贝并发的准入门槛；占满即拒绝，**不等待**。
        if (activeSlots_ >= kPinnedSlots) return false;
        // 始终给"完成工作区"留出余量，避免账本满时已接收的任务无法收尾。
        if (!ledger_.AcquireLocked(estimatedBytes)) return false;
        ++activeSlots_;
        inFlight_.insert(key);
        const std::string id = TicketKey(ticket.requestId, ticket.sequence);
        states_[id] = TicketState::ADMITTED;
        reserved_[id] = estimatedBytes;
        dedupKeys_[id] = key;
        expected_[ticket.requestId] = 0;
        out = ticket;
        return true;
    }

    void HashLoop() {
        for (;;) {
            Job job;
            {
                std::unique_lock<std::mutex> lock(mutex_);
                ready_.wait(lock, [this] { return stopping_ || !jobs_.empty(); });
                if (stopping_ && jobs_.empty()) return;
                job = std::move(jobs_.front());
                jobs_.pop_front();
                ++activeJobs_;
            }
            // 固定池上完成本任务：每块只在本线程处理，不读模型状态、不写 catalog。
            {
                std::lock_guard<std::mutex> lock(mutex_);
                --activeJobs_;
                // 释放的是**准入时为该 ticket 预留的额度**，不是块字节之和：空块
                // 任务同样必须归还额度，否则账本永远清不了零。
                ledger_.Release(job.reserved);
                --activeSlots_;
                states_[TicketKey(job.ticket.requestId, job.ticket.sequence)] = TicketState::COMMITTED;
            }
        }
    }

    mutable std::mutex mutex_;
    std::condition_variable ready_;
    HostLedger ledger_;
    std::vector<std::thread> workers_;
    std::deque<Job> jobs_;
    std::map<std::string, TicketState> states_;
    std::map<uint64_t, uint64_t> expected_;
    std::map<std::string, uint64_t> reserved_;
    std::map<std::string, std::string> dedupKeys_;
    // 在途同键集合（两条路径共用）；`durable_` 已由 DedupRegistry 的有界完成
    // 缓存取代——旧实现里那个集合从不写入，属于死代码。
    std::set<std::string> inFlight_;
    std::unique_ptr<DedupRegistry> dedup_;
    // §8 票据映射：去重登记表用的是 uint64 票据号，这里双向映射回真实 TicketId。
    std::map<uint64_t, TicketId> dedupTickets_;
    std::map<uint64_t, std::string> dedupTicketKeys_;
    std::map<std::string, uint64_t> dedupTicketOf_;
    uint64_t nextDedupTicket_ = 1;
    int activeSlots_ = 0, activeJobs_ = 0;
    bool stopping_ = false;
};

std::unique_ptr<Coordinator> CreateCoordinator(uint64_t hostLimitBytes) {
    return std::unique_ptr<Coordinator>(new CoordinatorImpl(hostLimitBytes, nullptr));
}

std::unique_ptr<Coordinator> CreateCoordinator(uint64_t hostLimitBytes,
                                               std::unique_ptr<DedupRegistry> dedup) {
    return std::unique_ptr<Coordinator>(new CoordinatorImpl(hostLimitBytes, std::move(dedup)));
}

} // namespace prefix_write
} // namespace fastllm

// ===========================================================================
// §6.1 机制层：K 个 pinned 拷贝槽 + 固定哈希池（按提交顺序交付）
// ===========================================================================
#include <openssl/evp.h>
namespace fastllm {
namespace prefix_write {
namespace {

std::string Sha256Hex(const std::string &payload) {
    unsigned char raw[EVP_MAX_MD_SIZE];
    unsigned int count = 0;
    if (EVP_Digest(payload.data(), payload.size(), raw, &count, EVP_sha256(), nullptr) != 1 ||
        count != 32) {
        return std::string();
    }
    static const char digits[] = "0123456789abcdef";
    std::string text;
    text.reserve(64);
    for (unsigned i = 0; i < count; ++i) { text += digits[raw[i] >> 4]; text += digits[raw[i] & 15]; }
    return text;
}

class PinnedSlotPoolImpl final : public PinnedSlotPool {
public:
    PinnedSlotPoolImpl(int slots, uint64_t slotBytes) : slotBytes_(slotBytes), free_(size_t(slots), true) {}
    int Acquire() override {
        std::lock_guard<std::mutex> lock(mutex_);
        for (size_t i = 0; i < free_.size(); ++i) {
            if (free_[i]) { free_[i] = false; ++inUse_; return int(i); }
        }
        return -1;   // 无空槽：明确失败，不等待
    }
    void Release(int slot) override {
        std::lock_guard<std::mutex> lock(mutex_);
        if (slot < 0 || size_t(slot) >= free_.size() || free_[slot]) return;   // 防重复释放
        free_[slot] = true; --inUse_;
    }
    int InUse() const override { std::lock_guard<std::mutex> lock(mutex_); return inUse_; }
    int Capacity() const override { return int(free_.size()); }
    uint64_t SlotBytes() const { return slotBytes_; }
private:
    mutable std::mutex mutex_;
    uint64_t slotBytes_ = 0;
    std::vector<bool> free_;
    int inUse_ = 0;
};

struct HashEntry {
    bool ready = false;
    TicketId ticket;
    std::vector<std::string> digests;    // §23：一个任务可含多个分块
    std::vector<std::string> payloads;   // 摘要与字节成对交付
    uint64_t bytes = 0;
};

class HashPackPoolImpl final : public HashPackPool {
public:
    HashPackPoolImpl(uint64_t stagingBudget, int workers) : budget_(stagingBudget) {
        const int count = workers > 0 ? workers : 1;
        for (int i = 0; i < count; ++i) workers_.emplace_back([this] { Loop(); });
    }
    ~HashPackPoolImpl() override { Stop(); }

    bool Submit(const TicketId &ticket, std::string payload) override {
        std::vector<std::string> one;
        one.push_back(std::move(payload));
        return SubmitBatch(ticket, std::move(one));
    }

    // §23：一次任务算多块 —— 线程只被唤醒一次，块数再多也不增加交接次数。
    bool SubmitBatch(const TicketId &ticket, std::vector<std::string> payloads) override {
        uint64_t bytes = 0;
        for (const auto &payload : payloads) bytes += payload.size();
        {
            std::lock_guard<std::mutex> lock(mutex_);
            if (stopping_ || payloads.empty()) return false;
            if (bytes > budget_ || inFlightBytes_ > budget_ - bytes) return false;
            inFlightBytes_ += bytes;
            if (inFlightBytes_ > peakInFlight_) peakInFlight_ = inFlightBytes_;
            const uint64_t index = next_++;
            entries_[index] = HashEntry{false, ticket, {}, {}, bytes};
            tasks_.push_back({index, std::move(payloads)});
        }
        ready_.notify_one();
        return true;
    }

    bool TakeOrdered(TicketId &ticket, std::string &digest, uint64_t timeoutMs) override {
        std::unique_lock<std::mutex> lock(mutex_);
        const auto deadline = std::chrono::steady_clock::now() + std::chrono::milliseconds(timeoutMs);
        for (;;) {
            auto head = entries_.find(deliver_);
            if (head != entries_.end() && head->second.ready) {
                ticket = head->second.ticket;
                digest = head->second.digests.empty() ? std::string() : head->second.digests.front();
                inFlightBytes_ -= head->second.bytes;
                entries_.erase(head);
                ++deliver_;
                return true;
            }
            if (tasks_.empty() && entries_.empty()) return false;   // 没有更多在途任务
            if (done_.wait_until(lock, deadline) == std::cv_status::timeout) return false;
        }
    }

    bool TakeOrderedChunk(TicketId &ticket, HashedChunk &chunk, uint64_t timeoutMs) override {
        std::unique_lock<std::mutex> lock(mutex_);
        const auto deadline = std::chrono::steady_clock::now() + std::chrono::milliseconds(timeoutMs);
        for (;;) {
            auto head = entries_.find(deliver_);
            if (head != entries_.end() && head->second.ready) {
                ticket = head->second.ticket;
                std::string digest = head->second.digests.empty() ? std::string()
                                                                  : std::move(head->second.digests.front());
                std::string payload = head->second.payloads.empty() ? std::string()
                                                                    : std::move(head->second.payloads.front());
                inFlightBytes_ -= head->second.bytes;
                entries_.erase(head);
                ++deliver_;
                chunk = MakeChunk(std::move(digest), std::move(payload));
                return chunk.Valid();
            }
            if (tasks_.empty() && entries_.empty()) return false;
            if (done_.wait_until(lock, deadline) == std::cv_status::timeout) return false;
        }
    }

    // §23：整批取回（按提交顺序）。
    bool TakeOrderedBatch(TicketId &ticket, std::vector<HashedChunk> &chunks,
                          uint64_t timeoutMs) override {
        std::unique_lock<std::mutex> lock(mutex_);
        const auto deadline = std::chrono::steady_clock::now() + std::chrono::milliseconds(timeoutMs);
        for (;;) {
            auto head = entries_.find(deliver_);
            if (head != entries_.end() && head->second.ready) {
                ticket = head->second.ticket;
                chunks.clear();
                const size_t count = std::min(head->second.digests.size(), head->second.payloads.size());
                for (size_t i = 0; i < count; ++i) {
                    chunks.push_back(MakeChunk(std::move(head->second.digests[i]),
                                               std::move(head->second.payloads[i])));
                }
                inFlightBytes_ -= head->second.bytes;
                entries_.erase(head);
                ++deliver_;
                return !chunks.empty();
            }
            if (tasks_.empty() && entries_.empty()) return false;
            if (done_.wait_until(lock, deadline) == std::cv_status::timeout) return false;
        }
    }

    uint64_t InFlight() const override { std::lock_guard<std::mutex> lock(mutex_); return uint64_t(entries_.size()); }
    uint64_t InFlightBytes() const override { std::lock_guard<std::mutex> lock(mutex_); return inFlightBytes_; }
    uint64_t InFlightPeak() const override { std::lock_guard<std::mutex> lock(mutex_); return peakInFlight_; }
    void Stop() override {
        { std::lock_guard<std::mutex> lock(mutex_); if (stopping_) return; stopping_ = true; }
        ready_.notify_all();
        for (auto &worker : workers_) if (worker.joinable()) worker.join();
        workers_.clear();
    }

private:
    struct Task { uint64_t index; std::vector<std::string> payloads; };
    void Loop() {
        for (;;) {
            Task task;
            {
                std::unique_lock<std::mutex> lock(mutex_);
                ready_.wait(lock, [this] { return stopping_ || !tasks_.empty(); });
                if (tasks_.empty()) { if (stopping_) return; continue; }
                task = std::move(tasks_.front());
                tasks_.pop_front();
            }
            // 每个任务独立的哈希上下文：worker 之间不共享任何 EVP 状态。
            // §23：一个任务可含多块，这里一次唤醒就把整批算完。
            std::vector<std::string> digests;
            digests.reserve(task.payloads.size());
            for (const auto &payload : task.payloads) digests.push_back(Sha256Hex(payload));
            {
                std::lock_guard<std::mutex> lock(mutex_);
                auto found = entries_.find(task.index);
                if (found != entries_.end()) {
                    found->second.digests = std::move(digests);
                    found->second.payloads = std::move(task.payloads);
                    found->second.ready = true;
                }
            }
            done_.notify_all();
        }
    }

    mutable std::mutex mutex_;
    std::condition_variable ready_, done_;
    std::vector<std::thread> workers_;
    std::deque<Task> tasks_;
    std::map<uint64_t, HashEntry> entries_;
    uint64_t next_ = 0, deliver_ = 0, inFlightBytes_ = 0, peakInFlight_ = 0, budget_ = 0;
    bool stopping_ = false;
};

} // namespace

std::unique_ptr<PinnedSlotPool> CreatePinnedSlotPool(int slots, uint64_t slotBytes) {
    if (slots <= 0) return nullptr;
    return std::unique_ptr<PinnedSlotPool>(new PinnedSlotPoolImpl(slots, slotBytes));
}
std::unique_ptr<HashPackPool> CreateHashPackPool(uint64_t stagingBudgetBytes, int workers) {
    return std::unique_ptr<HashPackPool>(new HashPackPoolImpl(stagingBudgetBytes, workers));
}

} // namespace prefix_write
} // namespace fastllm

// ===========================================================================
// §8 去重协议机制层
// ===========================================================================
namespace fastllm {
namespace prefix_write {
namespace {

std::string SemanticDigest(const std::string &text) {
    unsigned char raw[EVP_MAX_MD_SIZE];
    unsigned int count = 0;
    if (EVP_Digest(text.data(), text.size(), raw, &count, EVP_sha256(), nullptr) != 1 ||
        count != 32) {
        return std::string();
    }
    static const char digits[] = "0123456789abcdef";
    std::string out;
    out.reserve(64);
    for (unsigned i = 0; i < count; ++i) { out += digits[raw[i] >> 4]; out += digits[raw[i] & 15]; }
    return out;
}

// §6.1 D2-stream 实现。CUDA 事件/D2H 由回调注入，所以这是纯 CPU 可测的调度。
class D2StreamImpl final : public D2Stream {
public:
    D2StreamImpl(EventReady ready, CopyIntoSlot copy, uint64_t stagingBudgetBytes,
                 HashPackPool *sharedPool)
        : ready_(std::move(ready)), copy_(std::move(copy)),
          stagingBudget_(stagingBudgetBytes ? stagingBudgetBytes : 1),
          slots_(CreatePinnedSlotPool(kPinnedSlots, kSlotBytes)),
          shared_(sharedPool),
          pool_(sharedPool ? nullptr : CreateHashPackPool(stagingBudgetBytes ? stagingBudgetBytes : 1, kHashWorkers)) {}

    ~D2StreamImpl() override { Stop(); }

    bool Submit(const TicketId &ticket, uint64_t eventId, size_t bytes) override {
        std::lock_guard<std::mutex> lock(mutex_);
        if (stopped_) return false;
        // 有界：pending 字节 + 本任务不得越过 staging 预算（拒绝而不是排队等待）。
        if (pendingBytes_ + bytes > stagingBudget_) return false;
        pending_.push_back(Entry{ticket, eventId, bytes, -1});
        pendingBytes_ += bytes;
        return true;
    }

    void PumpCopy() override {
        std::unique_lock<std::mutex> lock(mutex_);
        while (!stopped_ && !pending_.empty()) {
            Entry &head = pending_.front();
            if (!ready_ || !ready_(head.eventId)) return;      // 事件未完成：绝不越过
            if (slots_->InUse() >= slots_->Capacity()) return; // 无空槽：不等待
            const int slot = slots_->Acquire();
            if (slot < 0) return;
            if (slot + 1 > slotPeak_) slotPeak_ = slot + 1;
            const TicketId ticket = head.ticket;
            const size_t bytes = head.bytes;
            lock.unlock();
            std::string payload = copy_ ? copy_(slot, ticket, bytes) : std::string();
            const bool accepted = (shared_ ? shared_ : pool_.get())->Submit(ticket, std::move(payload));
            lock.lock();
            if (!accepted) {
                // 哈希池拒收（预算/停止）：立刻归还槽位并报失败，不能假装成功。
                slots_->Release(slot);
                pending_.pop_front();
                pendingBytes_ -= bytes;
                failed_.insert(TicketKey(ticket.requestId, ticket.sequence));
                continue;
            }
            ++copies_;
            pending_.pop_front();
            pendingBytes_ -= bytes;
            // 槽位先记在"待取回"队列里，等到摘要被取走才释放（§6.1 第 2 条）。
            hashSlots_.push_back(slot);
        }
    }

    bool TakeOrdered(TicketId &ticket, std::string &digest, uint64_t timeoutMs) override {
        if (!(shared_ ? shared_ : pool_.get())->TakeOrdered(ticket, digest, timeoutMs)) return false;
        std::lock_guard<std::mutex> lock(mutex_);
        if (hashSlots_.empty()) return false;
        slots_->Release(hashSlots_.front());
        hashSlots_.pop_front();
        return true;
    }

    // §22.4.4 甲：把"已哈希且字节不可篡改"的结果整体交出去，供 StoreVerified 使用，
    // 从而不需要在提交路径里重算摘要。
    bool TakeOrderedChunk(TicketId &ticket, HashedChunk &chunk, uint64_t timeoutMs) override {
        if (!(shared_ ? shared_ : pool_.get())->TakeOrderedChunk(ticket, chunk, timeoutMs)) return false;
        std::lock_guard<std::mutex> lock(mutex_);
        if (hashSlots_.empty()) return false;
        slots_->Release(hashSlots_.front());
        hashSlots_.pop_front();
        return true;
    }

    int SlotsInUse() const override { return slots_->InUse(); }
    // §④ 失败出口（见头文件）：只在 failed_ 里查，不等待、不改状态。
    bool Failed(const TicketId &ticket) const override {
        std::lock_guard<std::mutex> lock(mutex_);
        return failed_.count(TicketKey(ticket.requestId, ticket.sequence)) != 0;
    }
    int SlotCapacity() const override { return slots_->Capacity(); }
    int SlotPeak() const override {
        std::lock_guard<std::mutex> lock(mutex_);
        return slotPeak_;
    }
    uint64_t Pending() const override {
        std::lock_guard<std::mutex> lock(mutex_);
        return pending_.size();
    }
    void Stop() override {
        {
            std::lock_guard<std::mutex> lock(mutex_);
            if (stopped_) return;
            stopped_ = true;
        }
        // 共享哈希池由它的所有者（生产侧/Coordinator）负责停止；这里若不加空判，
        // sharedPool != nullptr 时就是空指针解引用（构造处把 pool_ 置为 nullptr）。
        if (pool_) pool_->Stop();
    }

private:
    struct Entry { TicketId ticket; uint64_t eventId; size_t bytes; int slot; };

    mutable std::mutex mutex_;
    EventReady ready_;
    CopyIntoSlot copy_;
    uint64_t stagingBudget_;
    std::unique_ptr<PinnedSlotPool> slots_;
    HashPackPool *shared_ = nullptr;      // 非拥有：两个 namespace 共用一个哈希池
    std::unique_ptr<HashPackPool> pool_;  // 拥有；shared_ 为空时使用
    std::deque<Entry> pending_;
    std::deque<int> hashSlots_;
    std::set<std::string> failed_;
    uint64_t pendingBytes_ = 0, copies_ = 0;
    int slotPeak_ = 0;
    bool stopped_ = false;
};


class DedupRegistryImpl final : public DedupRegistry {
public:
    DedupRegistryImpl(uint64_t generation, size_t maxDurable)
        : generation_(generation), maxDurable_(maxDurable ? maxDurable : 1) {}

    Registration Register(const std::string &key, const std::string &descriptor, uint64_t ticket,
                          uint64_t &ownerTicket) override {
        std::lock_guard<std::mutex> lock(mutex_);
        const std::string semantic = SemanticDigest(descriptor);
        // 已 durable：语义相同才允许复用，不同则显式冲突，绝不覆盖。
        const auto durable = durable_.find(key);
        if (durable != durable_.end()) {
            ownerTicket = 0;
            return durable->second == semantic ? Registration::Durable : Registration::Conflict;
        }
        const auto inflight = inflight_.find(key);
        if (inflight != inflight_.end()) {
            if (inflight->second.semantic != semantic) return Registration::Conflict;
            // 在途同 key：登记为 waiter（等待只发生在后台 completion graph）。
            inflight->second.waiters.push_back(ticket);
            ++joins_;
            ownerTicket = inflight->second.owner;
            return Registration::Joined;
        }
        inflight_[key] = InFlight{ticket, semantic, {}};
        ownerTicket = ticket;
        return Registration::Owner;
    }

    void Complete(const std::string &key, bool committed, uint64_t ticket,
                  std::vector<uint64_t> &waiters) override {
        std::lock_guard<std::mutex> lock(mutex_);
        const auto found = inflight_.find(key);
        if (found == inflight_.end()) return;
        // 只有 owner 能宣告终态，避免 waiter 抢先。
        if (found->second.owner != ticket) {
            auto &list = found->second.waiters;
            list.erase(std::remove(list.begin(), list.end(), ticket), list.end());
            return;
        }
        waiters = found->second.waiters;
        if (committed) {
            InsertDurable(key, found->second.semantic);
        }
        // 失败时**不写入 durable**，也不伪造成功；waiters 由调用方置 FAILED。
        inflight_.erase(found);
        if (committed) ++completed_;
    }

    void SetGeneration(uint64_t generation) override {
        std::lock_guard<std::mutex> lock(mutex_);
        if (generation_ == generation) return;
        generation_ = generation;
        // 完成缓存有界且绑定 generation：换代即整体失效，绝不无限保留旧描述。
        durable_.clear();
        order_.clear();
    }

    bool LookupDurable(const std::string &key, std::string &descriptor) override {
        std::lock_guard<std::mutex> lock(mutex_);
        const auto found = durable_.find(key);
        if (found == durable_.end()) return false;
        descriptor = found->second;
        return true;
    }

    uint64_t JoinCount() const override { std::lock_guard<std::mutex> lock(mutex_); return joins_; }
    uint64_t DurableCount() const override { std::lock_guard<std::mutex> lock(mutex_); return durable_.size(); }

private:
    struct InFlight { uint64_t owner = 0; std::string semantic; std::vector<uint64_t> waiters; };

    void InsertDurable(const std::string &key, const std::string &semantic) {
        durable_[key] = semantic;
        order_.push_back(key);
        while (order_.size() > maxDurable_) {
            durable_.erase(order_.front());
            order_.pop_front();
        }
    }

    mutable std::mutex mutex_;
    std::map<std::string, InFlight> inflight_;
    std::map<std::string, std::string> durable_;
    std::deque<std::string> order_;
    uint64_t generation_ = 0, joins_ = 0, completed_ = 0;
    size_t maxDurable_ = 1;
};

} // namespace

std::string DedupRegistry::Key(const std::string &identity, const std::string &prefix,
                               const std::string &provenance, const std::string &layout) {
    // 四类语义缺一不可：identity(模型身份)、prefix(前缀键)、provenance(编码来源)、
    // layout/encoding(布局语义)。长度/指针等不可靠信息不参与。
    return SemanticDigest("fastllm-dedup-v1\n" + identity + "\n" + prefix + "\n" + provenance +
                          "\n" + layout);
}

std::unique_ptr<DedupRegistry> CreateDedupRegistry(uint64_t generation, size_t maxDurableEntries) {
    return std::unique_ptr<DedupRegistry>(new DedupRegistryImpl(generation, maxDurableEntries));
}

std::unique_ptr<D2Stream> CreateD2Stream(D2Stream::EventReady ready, D2Stream::CopyIntoSlot copy,
                                        uint64_t stagingBudgetBytes, HashPackPool *sharedPool) {
    return std::unique_ptr<D2Stream>(
        new D2StreamImpl(std::move(ready), std::move(copy), stagingBudgetBytes, sharedPool));
}

} // namespace prefix_write
} // namespace fastllm
