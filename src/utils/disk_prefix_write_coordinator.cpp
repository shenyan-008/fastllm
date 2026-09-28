#include "utils/disk_prefix_write_coordinator.h"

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
    explicit CoordinatorImpl(uint64_t hostLimitBytes) : ledger_(hostLimitBytes) {
        for (int i = 0; i < kHashWorkers; ++i) workers_.emplace_back([this] { HashLoop(); });
    }
    ~CoordinatorImpl() override { Stop(); }

    Admission TryAdmit(const TicketId &ticket, const std::string &key, uint64_t estimatedBytes,
                       TicketId &out) override {
        std::lock_guard<std::mutex> lock(mutex_);
        if (stopping_) return Admission::Stopping;
        if (durable_.count(key)) return Admission::AlreadyDurable;
        if (inFlight_.count(key)) return Admission::Joined;
        // K 个 pinned slot 是拷贝并发的准入门槛；占满即拒绝，**不等待**。
        if (activeSlots_ >= kPinnedSlots) return Admission::CapacityUnavailable;
        // 始终给"完成工作区"留出余量，避免账本满时已接收的任务无法收尾。
        if (!ledger_.AcquireLocked(estimatedBytes)) return Admission::CapacityUnavailable;
        ++activeSlots_;
        inFlight_.insert(key);
        states_[TicketKey(ticket.requestId, ticket.sequence)] = TicketState::ADMITTED;
        reserved_[TicketKey(ticket.requestId, ticket.sequence)] = estimatedBytes;
        dedupKeys_[TicketKey(ticket.requestId, ticket.sequence)] = key;
        expected_[ticket.requestId] = 0;
        out = ticket;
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
    std::set<std::string> inFlight_, durable_;
    int activeSlots_ = 0, activeJobs_ = 0;
    bool stopping_ = false;
};

std::unique_ptr<Coordinator> CreateCoordinator(uint64_t hostLimitBytes) {
    return std::unique_ptr<Coordinator>(new CoordinatorImpl(hostLimitBytes));
}

} // namespace prefix_write
} // namespace fastllm
