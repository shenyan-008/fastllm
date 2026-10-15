#pragma once

#include <cctype>
#include <cstdarg>
#include <cstdio>
#include <cstdlib>
#include <cstdint>
#include <mutex>
#include <string>

namespace fastllm {

// Runtime observation only. Never include this setting in a cache identity or
// use it to change checkpoint admission, restoration, durability or counters.
enum class PrefixCacheLogLevel { Off, Info, Debug };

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
inline void FastllmEvent(const char *category, uint64_t requestId,
                         const char *event, const char *format = nullptr, ...) {
    static std::mutex mutex;
    std::lock_guard<std::mutex> guard(mutex);
    std::fprintf(stdout, "[fastllm-event] category=%s request=%llu event=%s",
                 category != nullptr ? category : "startup",
                 (unsigned long long)requestId,
                 event != nullptr ? event : "log");
    if (format != nullptr && format[0] != '\0') {
        std::fputc(' ', stdout);
        va_list args;
        va_start(args, format);
        std::vfprintf(stdout, format, args);
        va_end(args);
    }
    std::fputc('\n', stdout);
    std::fflush(stdout);
}

// Warnings and errors remain unconditional stderr messages, including at off.
} // namespace fastllm
