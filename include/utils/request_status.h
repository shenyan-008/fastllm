#pragma once
#include <algorithm>
#include <chrono>
#include <cstdint>
#include <cstdio>
#include <map>
#include <mutex>
#include <string>
#include <vector>

namespace fastllm {
using RequestStatusFields = std::map<std::string, std::string>;
inline uint64_t RequestStatusNowNs() {
    return uint64_t(std::chrono::duration_cast<std::chrono::nanoseconds>(
        std::chrono::steady_clock::now().time_since_epoch()).count());
}
inline std::string StatusDecimal(double value, int digits = 3) {
    char text[64];
    std::snprintf(text, sizeof(text), "%.*f", digits, value);
    return text;
}
// Value-owned state: the reporting thread never borrows a ResponseContext.
struct RequestStatusSnapshot {
    std::string publicId;
    RequestStatusFields fields{{"phase", "preparing"}};
    uint64_t sampleNs = 0, decodeWindowNs = 0, decodeWindowTokens = 0;
};
inline std::map<uint64_t, RequestStatusSnapshot> &RequestStatusSnapshots() {
    static std::map<uint64_t, RequestStatusSnapshot> snapshots;
    return snapshots;
}
inline std::mutex &RequestStatusMutex() { static std::mutex mutex; return mutex; }
inline void RegisterRequestStatus(uint64_t handle, const char *publicId) {
    std::lock_guard<std::mutex> lock(RequestStatusMutex());
    auto &snapshot = RequestStatusSnapshots()[handle];
    snapshot = RequestStatusSnapshot{};
    snapshot.publicId = publicId;
}
inline void RemoveRequestStatus(uint64_t handle) {
    std::lock_guard<std::mutex> lock(RequestStatusMutex());
    RequestStatusSnapshots().erase(handle);
}
inline void SetRequestStatusPhase(uint64_t handle, const char *phase) {
    std::lock_guard<std::mutex> lock(RequestStatusMutex());
    auto it = RequestStatusSnapshots().find(handle);
    if (it != RequestStatusSnapshots().end()) it->second.fields["phase"] = phase;
}
inline void BeginRequestPrefillStatus(uint64_t handle, uint64_t total) {
    std::lock_guard<std::mutex> lock(RequestStatusMutex());
    auto it = RequestStatusSnapshots().find(handle);
    if (it == RequestStatusSnapshots().end()) return;
    it->second.fields["phase"] = "prefill";
    it->second.fields["prefill_total_tokens"] = std::to_string(total);
}
// Only existing forward/chunk completion boundaries call this; no GPU sync.
inline void RecordRequestPrefillStatus(uint64_t handle, uint64_t completed,
                                       uint64_t beginNs, uint64_t endNs) {
    std::lock_guard<std::mutex> lock(RequestStatusMutex());
    auto it = RequestStatusSnapshots().find(handle);
    if (it == RequestStatusSnapshots().end()) return;
    auto &snapshot = it->second;
    snapshot.fields["phase"] = "prefill";
    snapshot.fields["prefill_completed_tokens"] = std::to_string(completed);
    snapshot.fields["prefill_measurement"] = "native_forward_returned_chunk_excluding_vision";
    if (endNs > beginNs && completed > 0) {
        const auto prior = snapshot.fields.find("prefill_completed_before");
        const uint64_t before = prior == snapshot.fields.end() ? 0 : std::stoull(prior->second);
        if (completed > before) {
            snapshot.fields["native_interval_tokens"] = std::to_string(completed - before);
            snapshot.fields["native_interval_begin_ns"] = std::to_string(beginNs);
            snapshot.fields["native_interval_end_ns"] = std::to_string(endNs);
            snapshot.fields["native_interval_tokens_s"] =
                StatusDecimal(double(completed - before) * 1e9 / double(endNs - beginNs));
            snapshot.fields["native_interval_ms"] = StatusDecimal(double(endNs - beginNs) / 1e6);
            snapshot.sampleNs = endNs;
        }
    }
    snapshot.fields["prefill_completed_before"] = std::to_string(completed);
}
inline void RecordRequestDecodeStatus(uint64_t handle, uint64_t generated,
                                      uint64_t decoded, uint64_t generationBeginNs,
                                      uint64_t endNs, bool final) {
    std::lock_guard<std::mutex> lock(RequestStatusMutex());
    auto it = RequestStatusSnapshots().find(handle);
    if (it == RequestStatusSnapshots().end()) return;
    auto &snapshot = it->second;
    const auto priorPhase = snapshot.fields["phase"];
    if (priorPhase != "decode" && priorPhase != "finishing") {
        snapshot.fields.erase("native_interval_tokens_s");
        snapshot.fields.erase("native_interval_ms");
        snapshot.fields.erase("native_interval_tokens");
        snapshot.fields.erase("native_interval_begin_ns");
        snapshot.fields.erase("native_interval_end_ns");
        snapshot.fields["prefill_measurement"] = "none";
        snapshot.sampleNs = 0;
    }
    snapshot.fields["phase"] = final ? "finishing" : "decode";
    snapshot.fields["native_output_tokens"] = std::to_string(generated);
    if (snapshot.decodeWindowNs == 0) snapshot.decodeWindowNs = generationBeginNs;
    if (endNs > snapshot.decodeWindowNs && decoded >= snapshot.decodeWindowTokens &&
        (final || endNs - snapshot.decodeWindowNs >= 1000000000ULL)) {
        snapshot.fields["native_interval_tokens"] = std::to_string(decoded - snapshot.decodeWindowTokens);
        snapshot.fields["native_interval_begin_ns"] = std::to_string(snapshot.decodeWindowNs);
        snapshot.fields["native_interval_end_ns"] = std::to_string(endNs);
        snapshot.fields["native_interval_tokens_s"] = StatusDecimal(
            double(decoded - snapshot.decodeWindowTokens) * 1e9 /
            double(endNs - snapshot.decodeWindowNs));
        snapshot.fields["native_interval_ms"] =
            StatusDecimal(double(endNs - snapshot.decodeWindowNs) / 1e6);
        snapshot.sampleNs = endNs;
        snapshot.decodeWindowNs = endNs;
        snapshot.decodeWindowTokens = decoded;
        snapshot.fields["prefill_measurement"] = "none";
    }
}
inline bool ReadRequestStatus(uint64_t handle, const std::string &publicId,
                               RequestStatusFields &fields) {
    std::lock_guard<std::mutex> lock(RequestStatusMutex());
    auto it = RequestStatusSnapshots().find(handle);
    if (it == RequestStatusSnapshots().end() || it->second.publicId != publicId) return false;
    fields = it->second.fields;
    fields.erase("prefill_completed_before");
    const auto now = RequestStatusNowNs();
    if (it->second.sampleNs && now >= it->second.sampleNs) {
        fields["native_sample_age_ms"] = StatusDecimal(double(now - it->second.sampleNs) / 1e6);
        fields["native_rate_state"] = now - it->second.sampleNs <= 2500000000ULL ? "fresh" : "stale";
    } else fields["native_rate_state"] = "pending";
    return true;
}
struct L1CapacityPageSample { uint64_t total = 0, ready = 0, empty = 0, pageLen = 0, bytes = 0; };
// Required layer/K/V/TP managers represent the same logical token positions.
inline RequestStatusFields L1CapacityFields(const std::vector<L1CapacityPageSample> &samples) {
    if (samples.empty()) return {{"l1_capacity_state", "unavailable"}};
    uint64_t total = UINT64_MAX, ready = UINT64_MAX, empty = UINT64_MAX, bytes = 0;
    for (const auto &sample : samples) {
        if (!sample.pageLen || sample.ready > sample.total || sample.empty > sample.ready)
            return {{"l1_capacity_state", "inconsistent"}};
        total = std::min(total, sample.total * sample.pageLen);
        ready = std::min(ready, sample.ready * sample.pageLen);
        empty = std::min(empty, sample.empty * sample.pageLen);
        bytes += sample.bytes;
    }
    ready = std::min(ready, total);
    empty = std::min(empty, ready);
    return {{"l1_capacity_state", "ok"}, {"l1_total_tokens", std::to_string(total)},
            {"l1_available_tokens", std::to_string(empty)},
            {"l1_allocatable_tokens", std::to_string(ready)},
            {"l1_used_tokens", std::to_string(total - empty)},
            {"l1_accounting", "limiting_required_kv_pool"}, {"l1_physical_bytes", std::to_string(bytes)}};
}
inline void ByteCapacityFields(RequestStatusFields &fields, const std::string &tier,
                                uint64_t used, uint64_t limit) {
    const uint64_t available = used < limit ? limit - used : 0;
    fields[tier + "_used_bytes"] = std::to_string(used);
    fields[tier + "_limit_bytes"] = std::to_string(limit);
    fields[tier + "_available_bytes"] = std::to_string(available);
    fields[tier + "_used_gib"] = StatusDecimal(double(used) / double(1ULL << 30));
    fields[tier + "_limit_gib"] = StatusDecimal(double(limit) / double(1ULL << 30));
    fields[tier + "_available_gib"] = StatusDecimal(double(available) / double(1ULL << 30));
}
} // namespace fastllm
