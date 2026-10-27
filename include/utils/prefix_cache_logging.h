#pragma once

#include <cctype>
#include <cstdarg>
#include <cstdio>
#include <cstdlib>
#include <cstdint>
#include <chrono>
#include <ctime>
#include <map>
#include <memory>
#include <mutex>
#include <string>
#include <atomic>
#include "utils/request_status.h"
#include "utils/request_diagnostics.h"
#include "utils/request_resource_ledger.h"

namespace fastllm {

// Runtime observation only. Never include this setting in a cache identity or
// use it to change checkpoint admission, restoration, durability or counters.
enum class PrefixCacheLogLevel { Off, Info, Debug };

enum class FastllmObservabilityMode { Off, User, Debug };

inline FastllmObservabilityMode GetFastllmObservabilityMode() {
    static const FastllmObservabilityMode mode = [] {
        const char *text = std::getenv("FASTLLM_OBSERVABILITY_MODE");
        if (text == nullptr) return FastllmObservabilityMode::Off;
        std::string value(text);
        const auto first = value.find_first_not_of(" \t\r\n");
        if (first == std::string::npos) value.clear();
        else value = value.substr(first, value.find_last_not_of(" \t\r\n") - first + 1);
        for (char &c : value) c = char(std::tolower(static_cast<unsigned char>(c)));
        if (value == "user") return FastllmObservabilityMode::User;
        if (value == "debug") return FastllmObservabilityMode::Debug;
        if (!value.empty() && value != "off") {
            std::fprintf(stderr, "[fastllm-observability] invalid FASTLLM_OBSERVABILITY_MODE; "
                                 "expected off, user or debug; using off.\n");
        }
        return FastllmObservabilityMode::Off;
    }();
    return mode;
}

inline bool FastllmObservabilityUserEnabled() {
    return GetFastllmObservabilityMode() == FastllmObservabilityMode::User;
}

inline bool FastllmObservabilityDebugEnabled() {
    return GetFastllmObservabilityMode() == FastllmObservabilityMode::Debug;
}

inline uint64_t FastllmObservationTimestampNs() {
    return (uint64_t)std::chrono::duration_cast<std::chrono::nanoseconds>(
        std::chrono::steady_clock::now().time_since_epoch()).count();
}

inline std::string FastllmObservationWallTimestamp() {
    const auto now = std::chrono::system_clock::now();
    const auto millis = std::chrono::duration_cast<std::chrono::milliseconds>(
        now.time_since_epoch()) % 1000;
    const std::time_t seconds = std::chrono::system_clock::to_time_t(now);
    std::tm utc{};
#if defined(_WIN32)
    gmtime_s(&utc, &seconds);
#else
    gmtime_r(&seconds, &utc);
#endif
    char buffer[32] = {};
    std::strftime(buffer, sizeof(buffer), "%Y-%m-%dT%H:%M:%S", &utc);
    char result[40] = {};
    std::snprintf(result, sizeof(result), "%s.%03lldZ", buffer,
                  static_cast<long long>(millis.count()));
    return result;
}

inline std::map<uint64_t, std::string> &FastllmPublicRequestIds() {
    static std::map<uint64_t, std::string> ids;
    return ids;
}

inline std::mutex &FastllmPublicRequestIdsMutex() {
    static std::mutex mutex;
    return mutex;
}

// Definitions below keep copied observer identities in step with registration.
inline void RegisterFastllmObservedPublicRequestId(uint64_t nativeHandle, const char *publicId);
inline void UnregisterFastllmObservedPublicRequestId(uint64_t nativeHandle, const char *expectedPublicId);

inline void RegisterFastllmPublicRequestId(uint64_t nativeHandle, const char *publicId) {
    if (publicId == nullptr || publicId[0] == '\0') return;
    RegisterFastllmObservedPublicRequestId(nativeHandle, publicId);
}

inline void UnregisterFastllmPublicRequestId(uint64_t nativeHandle, const char *expectedPublicId = nullptr) {
    UnregisterFastllmObservedPublicRequestId(nativeHandle, expectedPublicId);
    std::lock_guard<std::mutex> guard(FastllmPublicRequestIdsMutex());
    FastllmPublicRequestIds()[nativeHandle] = publicId;
    if (GetFastllmObservabilityMode() != FastllmObservabilityMode::Off)
        RegisterRequestStatus(nativeHandle, publicId);
    RegisterRequestDiagnostics(nativeHandle, publicId);
}

inline void BeginFastllmNativeRequest(uint64_t nativeHandle) {
    std::lock_guard<std::mutex> guard(FastllmPublicRequestIdsMutex());
    FastllmPublicRequestIds().erase(nativeHandle);
    CreateRequestStatus(nativeHandle);
    CreateRequestDiagnostics(nativeHandle);
}
inline void UnregisterFastllmPublicRequestId(uint64_t nativeHandle, const std::string &publicId = {}) {
    std::lock_guard<std::mutex> guard(FastllmPublicRequestIdsMutex());
    const auto it = FastllmPublicRequestIds().find(nativeHandle);
    if (it == FastllmPublicRequestIds().end() || (!publicId.empty() && it->second != publicId)) return;
    const bool canRemove = DetachRequestStatus(nativeHandle, publicId);
    DetachRequestDiagnostics(nativeHandle, publicId);
    if (!canRemove) return;
    FastllmPublicRequestIds().erase(it);
    RemoveRequestStatus(nativeHandle, publicId);
}
inline void EndFastllmNativeRequest(uint64_t handle, uint64_t generation) {
    // Same public->status lock order as registration. A delayed old close must
    // neither close diagnostics nor erase a newly reused native handle.
    std::lock_guard<std::mutex> guard(FastllmPublicRequestIdsMutex());
    if (generation == 0 || ReadRequestStatusGeneration(handle) != generation) return;
    CloseRequestDiagnostics(handle);
    if (CloseRequestStatus(handle, generation)) {
        const auto found = FastllmPublicRequestIds().find(handle);
        const std::string publicId = found == FastllmPublicRequestIds().end() ? std::string() : found->second;
        DetachRequestDiagnostics(handle, publicId);
        if (DetachRequestStatus(handle, publicId)) {
            if (found != FastllmPublicRequestIds().end()) FastllmPublicRequestIds().erase(found);
            RemoveRequestStatus(handle, publicId, generation);
        }
    }
}

inline void EndFastllmNativeRequest(uint64_t handle) {
    EndFastllmNativeRequest(handle, ReadRequestStatusGeneration(handle));
}

inline void EmitRequestResourceTransition(const RequestResourceTransition &event) noexcept {
    if (GetFastllmObservabilityMode() == FastllmObservabilityMode::Off) return;
    try {
        std::lock_guard<std::mutex> statusLock(RequestStatusMutex());
        const auto status = RequestStatusSnapshots().find(event.nativeHandle);
        const bool match = status != RequestStatusSnapshots().end() &&
            status->second.generation == event.nativeGeneration;
        std::lock_guard<std::mutex> output(FastllmObservationOutputMutex());
        std::string line = "[fastllm-event] seq=" +
            std::to_string(FastllmNextObservationSequence()) +
            " timestamp_monotonic_ns=" + std::to_string(RequestStatusNowNs()) +
            " source=native category=lifecycle request=" +
            std::to_string(event.nativeHandle) + " native_handle=" +
            std::to_string(event.nativeHandle) + " native_generation=" +
            std::to_string(event.nativeGeneration) +
            " event=request_resource_transition action=" + event.action +
            " holder_role=" + event.role + " holder_id=" +
            std::to_string(event.holderId) + " held_generation=" +
            std::to_string(event.heldGeneration) + " transient_owners=" +
            std::to_string(event.owners) + " temporary_leases=" +
            std::to_string(event.leases) + " pending_operations=" +
            std::to_string(event.pending) + " temporary_readers=" +
            std::to_string(event.readers) + " status_identity_match=" +
            std::to_string(match ? 1 : 0);
        if (match && !status->second.publicId.empty())
            line += " public_request=" + status->second.publicId;
        line.push_back('\n');
        (void)FastllmWriteObservationLine(stdout, line);
    } catch (...) {}
}

inline void EmitRequestResourcesZero(
        uint64_t handle, uint64_t generation,
        const std::shared_ptr<RequestResourceLedger> &ledger,
        bool observationError = false) noexcept {
    if (GetFastllmObservabilityMode() == FastllmObservabilityMode::Off) return;
    try {
        if (!ledger) {
            std::fprintf(stderr, "[fastllm-event] event=request_resource_observation_error stage=terminal ledger_observed=0\n");
            return;
        }
        const RequestResourceSnapshot resources = ledger->Snapshot();
        std::lock_guard<std::mutex> statusLock(RequestStatusMutex());
        const auto status = RequestStatusSnapshots().find(handle);
        const uint64_t statusGeneration =
            status == RequestStatusSnapshots().end() ? 0 : status->second.generation;
        const bool identityMatch = generation != 0 && statusGeneration == generation;
        const std::string publicId =
            identityMatch ? status->second.publicId : std::string();
        std::lock_guard<std::mutex> output(FastllmObservationOutputMutex());
        std::string line = "[fastllm-event] seq=" +
            std::to_string(FastllmNextObservationSequence()) +
            " timestamp_monotonic_ns=" + std::to_string(RequestStatusNowNs()) +
            " source=native category=lifecycle request=" + std::to_string(handle) +
            " native_handle=" + std::to_string(handle) +
            " native_generation=" + std::to_string(generation) +
            " status_generation=" + std::to_string(statusGeneration) +
            " status_identity_match=" + std::to_string(identityMatch ? 1 : 0) +
            " public_binding=" + (publicId.empty() ? "unbound" : "bound") +
            " event=request_resources_zero "
            "cleanup_phase=request_context_destructor_complete "
            "owner_scope=request_transient ledger_observed=1 observation_error=" +
            std::to_string(observationError ? 1 : 0) +
            " transient_owners=" + std::to_string(resources.transientOwners) +
            " temporary_leases=" + std::to_string(resources.temporaryLeases) +
            " pending_operations=" + std::to_string(resources.pendingOperations) +
            " temporary_readers=" + std::to_string(resources.temporaryReaders) +
            " live_generations=" + std::to_string(resources.liveGenerations.size()) +
            " resident_observed=" + std::to_string(resources.residentObserved ? 1 : 0) +
            " consistency_error=" + std::to_string(resources.consistencyError ? 1 : 0) +
            " resident_scope=linear_snapshot_registry+persistent_publication "
            "resident_counts_kind=" +
            (resources.residentObserved ? "observed" : "lower_bound") +
            " resident_owners=" + std::to_string(resources.residentOwners) +
            " resident_generations=" + std::to_string(resources.residentGenerations);
        if (!publicId.empty()) line += " public_request=" + publicId;
        line.push_back('\n');
        (void)FastllmWriteObservationLine(stdout, line);
    } catch (...) {
        std::fprintf(stderr, "[fastllm-event] event=request_resource_observation_error stage=terminal\n");
    }
}

inline std::string FastllmPublicRequestId(uint64_t nativeHandle) {
    std::lock_guard<std::mutex> guard(FastllmPublicRequestIdsMutex());
    const auto found = FastllmPublicRequestIds().find(nativeHandle);
    return found == FastllmPublicRequestIds().end() ? std::string() : found->second;
}

inline PrefixCacheLogLevel GetPrefixCacheLogLevel() {
    // Python exports the resolved CLI setting before constructing the model.
    // Native callers get the same default; changing the level requires restart.
    static const PrefixCacheLogLevel level = [] {
        const char *text = std::getenv("FASTLLM_PREFIX_CACHE_LOG_LEVEL");
        if (text == nullptr) return PrefixCacheLogLevel::Info;
        std::string value(text);
        const auto first = value.find_first_not_of(" \t\r\n");
        if (first == std::string::npos) value.clear();
        else value = value.substr(first, value.find_last_not_of(" \t\r\n") - first + 1);
        for (char &c : value) c = char(std::tolower(static_cast<unsigned char>(c)));
        if (value == "off") return PrefixCacheLogLevel::Off;
        if (value == "info") return PrefixCacheLogLevel::Info;
        if (value == "debug") return PrefixCacheLogLevel::Debug;
        std::fprintf(stderr, "[PrefixCache] invalid FASTLLM_PREFIX_CACHE_LOG_LEVEL; "
                             "expected off, info or debug; using info.\n");
        return PrefixCacheLogLevel::Info;
    }();
    return level;
}

inline bool PrefixCacheInfoEnabled() {
    return GetPrefixCacheLogLevel() != PrefixCacheLogLevel::Off;
}

inline bool PrefixCacheDebugEnabled() {
    return GetPrefixCacheLogLevel() == PrefixCacheLogLevel::Debug;
}

inline void PrefixCacheInfo(const char *format, ...) {
    if (!PrefixCacheInfoEnabled()) return;
    va_list args;
    va_start(args, format);
    std::vfprintf(stdout, format, args);
    va_end(args);
    std::fflush(stdout);
}

inline void PrefixCacheDebug(const char *format, ...) {
    if (!PrefixCacheDebugEnabled()) return;
    va_list args;
    va_start(args, format);
    std::vfprintf(stdout, format, args);
    va_end(args);
    std::fflush(stdout);
}

// Structured event lines stay plain text on stdout.  The optional terminal
// colorizer consumes the category marker on a separate channel, so server.log
// never receives ANSI escape sequences.  Keeping the whole line under one
// mutex also prevents concurrent scheduler/read-worker writes from interleaving
// their request identifiers and measurements.
inline std::mutex &FastllmObservationEventMutex() {
    static std::mutex mutex;
    return mutex;
}

inline void FastllmWriteEvent(const char *category, uint64_t requestId,
                             const std::string &publicId, const char *event,
                             const char *format, va_list args) {
// Structured events stay plain text on stdout. The terminal colorizer is a
// projection; complete event lines are submitted by one low-level write so
// Python's independent logger cannot insert bytes between native fields.
inline void FastllmEvent(const char *category, uint64_t requestId,
                         const char *event, const char *format = nullptr, ...) {
    if (GetFastllmObservabilityMode() == FastllmObservabilityMode::Off) return;
    if (event != nullptr) {
        const std::string name(event);
        if (name == "vision_encode_begin") SetRequestStatusPhase(requestId, "vision", "vision_encode_begin");
        else if (name == "vision_encode_end") SetRequestStatusPhase(requestId, "preparing", "vision_encode_end");
        else if (name == "cache_restore_begin") SetRequestStatusPhase(requestId, "cache_restore", "cache_restore_begin");
    }
    // Format the complete structured line before touching stdout. Python logging
    // does not share the C++ mutex, so multiple fprintf calls can be interleaved.
    const std::string publicId = FastllmPublicRequestId(requestId);
    RequestStatusFields identity;
    ReadRequestStatus(requestId, publicId, identity);
    std::lock_guard<std::mutex> guard(FastllmObservationOutputMutex());
    const uint64_t seq = FastllmNextObservationSequence();
    const uint64_t timestamp = FastllmObservationTimestampNs();
    const std::string wallTimestamp = FastllmObservationWallTimestamp();
    std::string line = "[fastllm-event] seq=" + std::to_string(seq) +
        " timestamp_monotonic_ns=" + std::to_string(timestamp) +
        " timestamp_utc=" + wallTimestamp +
        " source=native category=" + (category != nullptr ? category : "startup") +
        " request=" + std::to_string(requestId) +
        " native_handle=" + std::to_string(requestId);
    if (!publicId.empty()) line += " public_request=" + publicId;
    const auto generation = identity.find("native_generation");
    if (generation != identity.end())
        line += " native_generation=" + generation->second;
    line += " event=";
    line += event != nullptr ? event : "log";
    if (format != nullptr && format[0] != '\0') {
        std::fputc(' ', stdout);
        std::vfprintf(stdout, format, args);
        line.push_back(' ');
        va_list args;
        va_start(args, format);
        const bool formatted = FastllmAppendObservationVFormat(line, format, args);
        va_end(args);
        if (!formatted) return;
    }
    line.push_back('\n');
    (void)FastllmWriteObservationLine(stdout, line);
}

inline void FastllmEvent(const char *category, uint64_t requestId,
                         const char *event, const char *format = nullptr, ...) {
    if (GetFastllmObservabilityMode() == FastllmObservabilityMode::Off) return;
    // User is a terminal projection of the complete debug/raw stream.
    std::lock_guard<std::mutex> guard(FastllmObservationEventMutex());
    const std::string publicId = FastllmPublicRequestId(requestId);
    va_list args;
    va_start(args, format);
    FastllmWriteEvent(category, requestId, publicId, event, format, args);
    va_end(args);
}

// Observers use an identity captured with the phase, never a fresh lookup that
// could associate a delayed stdout write with a recycled native handle.
inline void FastllmEventWithPublicId(const char *category, uint64_t requestId,
                                   const std::string &publicId, const char *event,
                                   const char *format = nullptr, ...) {
    if (GetFastllmObservabilityMode() == FastllmObservabilityMode::Off) return;
    std::lock_guard<std::mutex> guard(FastllmObservationEventMutex());
    va_list args;
    va_start(args, format);
    FastllmWriteEvent(category, requestId, publicId, event, format, args);
    va_end(args);
}

// Warnings and errors remain unconditional stderr messages, including at off.
} // namespace fastllm

#include "request_phase_observer.h"
