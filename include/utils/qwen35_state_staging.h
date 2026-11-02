#ifndef FASTLLM_QWEN35_STATE_STAGING_H
#define FASTLLM_QWEN35_STATE_STAGING_H

#include "utils/qwen35_host_credit.h"

#include <cstddef>
#include <cstdint>
#include <map>
#include <memory>
#include <mutex>
#include <string>
#include <utility>
#include <vector>

namespace fastllm { namespace qwen35_state_stage {

enum class Result { Granted, Retry, TooLarge, Closed, Failed, PermanentCapacity };
enum class State { Reserved, Enqueued, Ready, Materialized, Published, Cancelled, Failed };

struct Piece {
    int device = -1;
    size_t bytes = 0;
    // compactSource stages strided rows into one contiguous device buffer.
    size_t sourceStrideBytes = 0;
    size_t rowBytes = 0;
    int rows = 1;
    bool compactSource = false;
    const void *source = nullptr;
    void *destination = nullptr;
    void *validFlag = nullptr;
    void *deviceBuffer = nullptr;
    void *readyEvent = nullptr;
    int dataType = 0;
    std::vector<int> dims;
    std::vector<int> expansionDims;
    bool linear = false;
    bool transposed = false;
    long long cacheUid = 0;
    std::string name;
};

struct Identity {
    uint64_t requestId = 0;
    uint64_t requestGeneration = 0;
    uint64_t copyGeneration = 0;
    std::string cacheIdentity;
    bool Matches(uint64_t request, uint64_t requestGen, uint64_t copyGen,
                 const std::string &cache) const {
        return requestId == request && requestGeneration == requestGen &&
               copyGeneration == copyGen && cacheIdentity == cache;
    }
};

struct Ticket {
    Identity identity;
    std::vector<Piece> pieces;
    std::vector<std::shared_ptr<qwen35_host_credit::Credit> > credits;
    std::shared_ptr<void> owner;
    State state = State::Reserved;
    bool published = false;
    bool fallbackSync = false;
    std::map<int, size_t> stageBytes;
    uint64_t d2dEnqueueNs = 0;
    uint64_t readyWaitNs = 0;
    uint64_t materializeNs = 0;
    uint64_t fallbackSyncCount = 0;
    std::string fallbackReason;
};

inline bool MarkEnqueued(const std::shared_ptr<Ticket> &ticket) {
    if (!ticket || ticket->state != State::Reserved) return false;
    ticket->state = State::Enqueued; return true;
}
inline bool MarkReady(const std::shared_ptr<Ticket> &ticket) {
    if (!ticket || ticket->state != State::Enqueued) return false;
    ticket->state = State::Ready; return true;
}
inline bool MarkMaterialized(const std::shared_ptr<Ticket> &ticket) {
    if (!ticket || ticket->state != State::Ready) return false;
    ticket->state = State::Materialized; return true;
}
inline bool CanPublish(const std::shared_ptr<Ticket> &ticket) {
    return ticket && ticket->state == State::Materialized && !ticket->published;
}
inline bool Publish(const std::shared_ptr<Ticket> &ticket) {
    if (!CanPublish(ticket)) return false;
    ticket->state = State::Published; ticket->published = true; return true;
}
inline void Fail(const std::shared_ptr<Ticket> &ticket) {
    if (ticket && ticket->state != State::Published) ticket->state = State::Failed;
}
inline void Cancel(const std::shared_ptr<Ticket> &ticket) {
    if (ticket && ticket->state != State::Published) ticket->state = State::Cancelled;
}

class Pool {
    mutable std::mutex mutex;
    std::map<int, std::shared_ptr<qwen35_host_credit::Ledger> > ledgers;
    std::map<int, size_t> limits;
    bool closed = false;
public:
    void Configure(const std::map<int, size_t> &newLimits) {
        std::lock_guard<std::mutex> lock(mutex);
        limits = newLimits;
        for (const auto &entry : limits)
            if (!ledgers.count(entry.first))
                ledgers[entry.first] = std::make_shared<qwen35_host_credit::Ledger>();
    }
    bool HasLimits() const {
        std::lock_guard<std::mutex> lock(mutex); return !limits.empty();
    }
    Result TryReserve(const std::map<int, size_t> &needs, const Identity &identity,
                      std::shared_ptr<Ticket> &result) {
        result.reset();
        std::lock_guard<std::mutex> lock(mutex);
        if (closed) return Result::Closed;
        if (needs.empty()) return Result::Failed;
        std::vector<std::shared_ptr<qwen35_host_credit::Credit> > credits;
        for (const auto &entry : needs) {
            auto limit = limits.find(entry.first);
            auto ledger = ledgers.find(entry.first);
            if (limit == limits.end() || ledger == ledgers.end()) return Result::TooLarge;
            std::shared_ptr<qwen35_host_credit::Credit> credit;
            const auto r = ledger->second->TryReserve(entry.second, limit->second, 0, credit);
            if (r != qwen35_host_credit::Result::Granted) {
                switch (r) {
                    case qwen35_host_credit::Result::Retry: return Result::Retry;
                    case qwen35_host_credit::Result::TooLarge: return Result::TooLarge;
                    case qwen35_host_credit::Result::Closed: return Result::Closed;
                    case qwen35_host_credit::Result::PermanentCapacity: return Result::PermanentCapacity;
                    default: return Result::Failed;
                }
            }
            credits.push_back(std::move(credit));
        }
        auto ticket = std::make_shared<Ticket>();
        ticket->identity = identity; ticket->credits = std::move(credits);
        result = std::move(ticket); return Result::Granted;
    }
    void Close() {
        std::lock_guard<std::mutex> lock(mutex);
        closed = true; for (auto &entry : ledgers) entry.second->Close();
    }
};

} }
#endif
