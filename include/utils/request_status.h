#pragma once
#include <algorithm>
#include <chrono>
#include <cstdint>
#include <cstdio>
#include <ctime>
#include <atomic>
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
// Native and Python share sequence allocation; timestamps retain each writer's
// capture time. A sequence is an identity, not a cross-thread completion order.
inline std::atomic<uint64_t> &FastllmObservationSequence() {
    static std::atomic<uint64_t> sequence{0}; return sequence;
}
inline uint64_t FastllmNextObservationSequence() {
    return FastllmObservationSequence().fetch_add(1, std::memory_order_relaxed) + 1;
}
inline std::mutex &FastllmObservationOutputMutex() { static std::mutex mutex; return mutex; }
inline uint64_t RequestStatusWallNs() {
    return uint64_t(std::chrono::duration_cast<std::chrono::nanoseconds>(
        std::chrono::system_clock::now().time_since_epoch()).count());
}
inline std::string RequestStatusWallTimestamp(uint64_t ns) {
    const std::time_t seconds = ns / 1000000000ULL;
    std::tm utc{};
#if defined(_WIN32)
    gmtime_s(&utc, &seconds);
#else
    gmtime_r(&seconds, &utc);
#endif
    char buffer[32] = {}, text[48] = {};
    std::strftime(buffer, sizeof(buffer), "%Y-%m-%dT%H:%M:%S", &utc);
    std::snprintf(text, sizeof(text), "%s.%09lluZ", buffer,
                  (unsigned long long)(ns % 1000000000ULL));
    return text;
}
struct RequestStatusSnapshot {
    std::string publicId;
    RequestStatusFields fields;
    uint64_t generation = 0, revision = 0;
    uint64_t sampleNs = 0, decodeWindowNs = 0, decodeWindowTokens = 0;
};
inline std::map<uint64_t, RequestStatusSnapshot> &RequestStatusSnapshots() {
    static std::map<uint64_t, RequestStatusSnapshot> snapshots; return snapshots;
}
inline std::mutex &RequestStatusMutex() { static std::mutex mutex; return mutex; }
inline uint64_t NextRequestStatusGeneration() {
    static std::atomic<uint64_t> generation{0}; return ++generation;
}
inline void ChangeRequestStatusPhaseLocked(uint64_t handle, RequestStatusSnapshot &snapshot,
                                           const char *phase, const char *boundary) {
    if (snapshot.fields["phase"] == phase) return;
    const auto prior = snapshot.fields["phase"];
    const uint64_t now = RequestStatusNowNs(), wall = RequestStatusWallNs();
    snapshot.fields["phase"] = phase;
    snapshot.fields["phase_revision"] = std::to_string(++snapshot.revision);
    snapshot.fields["phase_observed_ns"] = std::to_string(now);
    snapshot.fields["phase_observed_unix_ns"] = std::to_string(wall);
    snapshot.fields["phase_boundary"] = boundary;
    snapshot.fields["phase_semantics"] = "last_confirmed_native_boundary";
    const std::string stamp = RequestStatusWallTimestamp(wall);
    std::lock_guard<std::mutex> output(FastllmObservationOutputMutex());
    std::fprintf(stdout, "[fastllm-event] seq=%llu timestamp_monotonic_ns=%llu timestamp_utc=%s "
        "source=native category=lifecycle request=%llu native_handle=%llu native_generation=%llu "
        "event=request_phase phase=%s previous_phase=%s phase_revision=%llu phase_boundary=%s",
        (unsigned long long)FastllmNextObservationSequence(), (unsigned long long)now, stamp.c_str(),
        (unsigned long long)handle, (unsigned long long)handle,
        (unsigned long long)snapshot.generation, phase, prior.empty() ? "none" : prior.c_str(),
        (unsigned long long)snapshot.revision, boundary);
    if (!snapshot.publicId.empty()) std::fprintf(stdout, " public_request=%s", snapshot.publicId.c_str());
    std::fputc('\n', stdout); std::fflush(stdout);
}
inline void CreateRequestStatus(uint64_t handle) {
    std::lock_guard<std::mutex> lock(RequestStatusMutex());
    auto &snapshot = RequestStatusSnapshots()[handle];
    snapshot = RequestStatusSnapshot{};
    snapshot.generation = NextRequestStatusGeneration();
    snapshot.fields["native_context_observed"] = "1";
    ChangeRequestStatusPhaseLocked(handle, snapshot, "queued", "native_context_created");
}
inline void RegisterRequestStatus(uint64_t handle, const char *publicId) {
    std::lock_guard<std::mutex> lock(RequestStatusMutex());
    auto &snapshot = RequestStatusSnapshots()[handle];
    // Binding the public ID must preserve observations made before Python
    // regained control from launch. Re-registration of the same owner is idempotent.
    if (snapshot.generation == 0 || (!snapshot.publicId.empty() && snapshot.publicId != publicId)) {
        snapshot = RequestStatusSnapshot{};
        snapshot.generation = NextRequestStatusGeneration();
        ChangeRequestStatusPhaseLocked(handle, snapshot, "preparing", "public_id_bound_without_native_create");
    }
    snapshot.publicId = publicId;
    const auto now = RequestStatusNowNs();
    const auto stamp = RequestStatusWallTimestamp(RequestStatusWallNs());
    std::lock_guard<std::mutex> output(FastllmObservationOutputMutex());
    std::fprintf(stdout, "[fastllm-event] seq=%llu timestamp_monotonic_ns=%llu timestamp_utc=%s "
        "source=native category=lifecycle request=%llu native_handle=%llu native_generation=%llu "
        "public_request=%s event=native_observer_bound phase=%s\n",
        (unsigned long long)FastllmNextObservationSequence(), (unsigned long long)now, stamp.c_str(),
        (unsigned long long)handle, (unsigned long long)handle, (unsigned long long)snapshot.generation,
        publicId, snapshot.fields["phase"].c_str());
    std::fflush(stdout);
}
inline bool DetachRequestStatus(uint64_t handle, const std::string &publicId) {
    std::lock_guard<std::mutex> lock(RequestStatusMutex());
    auto it = RequestStatusSnapshots().find(handle);
    if (it == RequestStatusSnapshots().end()) return true;
    if (!publicId.empty() && it->second.publicId != publicId) return false;
    auto &fields = it->second.fields;
    fields["observer_detached"] = "1";
    return fields["phase"] == "native_closed" || !fields.count("native_context_observed");
}
inline void RemoveRequestStatus(uint64_t handle, const std::string &publicId = {}) {
    std::lock_guard<std::mutex> lock(RequestStatusMutex());
    auto it = RequestStatusSnapshots().find(handle);
    if (it != RequestStatusSnapshots().end() && (publicId.empty() || it->second.publicId == publicId))
        RequestStatusSnapshots().erase(it);
}
inline void SetRequestStatusPhase(uint64_t handle, const char *phase,
                                  const char *boundary = "native_boundary") {
    std::lock_guard<std::mutex> lock(RequestStatusMutex());
    auto it = RequestStatusSnapshots().find(handle);
    if (it != RequestStatusSnapshots().end())
        ChangeRequestStatusPhaseLocked(handle, it->second, phase, boundary);
}
inline bool CloseRequestStatus(uint64_t handle) {
    std::lock_guard<std::mutex> lock(RequestStatusMutex());
    auto it = RequestStatusSnapshots().find(handle);
    if (it == RequestStatusSnapshots().end()) return false;
    ChangeRequestStatusPhaseLocked(handle, it->second, "native_closed", "native_context_cleanup_completed");
    it->second.fields["native_lifecycle"] = "closed";
    const bool detached = it->second.fields["observer_detached"] == "1";
    // A very short request can close before Python binds its public ID.
    // Keep its value snapshot until bind/release or the next handle generation.
    return detached;
}
inline void BeginRequestPrefillStatus(uint64_t handle, uint64_t total) {
    std::lock_guard<std::mutex> lock(RequestStatusMutex());
    auto it = RequestStatusSnapshots().find(handle);
    if (it == RequestStatusSnapshots().end()) return;
    ChangeRequestStatusPhaseLocked(handle, it->second, "prefill", "native_prefill_selected");
    it->second.fields["prefill_total_tokens"] = std::to_string(total);
}
// Only existing forward/chunk completion boundaries call this; no GPU sync.
inline void RecordRequestPrefillStatus(uint64_t handle, uint64_t completed,
                                       uint64_t beginNs, uint64_t endNs) {
    std::lock_guard<std::mutex> lock(RequestStatusMutex());
    auto it = RequestStatusSnapshots().find(handle);
    if (it == RequestStatusSnapshots().end()) return;
    auto &snapshot = it->second;
    ChangeRequestStatusPhaseLocked(handle, snapshot, "prefill", "native_prefill_forward_returned");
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
    ChangeRequestStatusPhaseLocked(handle, snapshot, final ? "finishing" : "decode",
                                   final ? "native_decode_ending" : "native_decode_ready_or_returned");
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
    fields["native_generation"] = std::to_string(it->second.generation);
    fields["native_status_sample_ns"] = std::to_string(now);
    fields["native_status_sample_unix_ns"] = std::to_string(RequestStatusWallNs());
    fields["native_status_state"] = "observed";
    fields["native_lifecycle"] = fields.count("native_lifecycle") ? fields["native_lifecycle"] : "active";
    if (it->second.sampleNs && now >= it->second.sampleNs) {
        fields["native_sample_age_ms"] = StatusDecimal(double(now - it->second.sampleNs) / 1e6);
        fields["native_rate_state"] = now - it->second.sampleNs <= 2500000000ULL ? "fresh" : "stale";
    } else fields["native_rate_state"] = it->second.sampleNs ? "clock_inconsistent" : "pending";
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
