#include "utils/disk_prefix_storage_config.h"

#include "json11.hpp"

#include <algorithm>
#include <filesystem>
#include <fstream>
#include <mutex>
#include <string>

namespace fastllm {
namespace {
namespace fs = std::filesystem;

// Kept in sync with src/utils/disk_prefix_cache.cpp. This module deliberately
// does not include or link the writing cache implementation, so that opening a
// v3 root for read-only mounting can never reach PrivateDirectory/Recover.
constexpr const char *kLegacyFormatText = "fastllm-prefix-v3 packed-log-1\n";

std::mutex g_configMutex;
PersistentPrefixStorageConfig g_config;
bool g_configSet = false;

bool Fail(std::string &error, const char *message) {
    error = message;
    return false;
}

// Absolute, lexically normalised path. Does not require the path to exist:
// existence is a separate, explicit check so that a missing root reports a
// different error than a malformed one.
bool NormalizeRoot(const std::string &raw, std::string &out, std::string &error) {
    if (raw.empty()) return Fail(error, "storage_config_empty_legacy_root");
    std::error_code ec;
    fs::path path(raw);
    if (!path.is_absolute()) return Fail(error, "storage_config_legacy_root_not_absolute");
    fs::path normalized = path.lexically_normal();
    // Strip a trailing separator so "/a/b" and "/a/b/" compare equal.
    const std::string text = normalized.string();
    if (text == "/") return Fail(error, "storage_config_legacy_root_is_filesystem_root");
    out = text.size() > 1 && text.back() == '/' ? text.substr(0, text.size() - 1) : text;
    return true;
}

bool IsPrefixOf(const std::string &parent, const std::string &child) {
    if (parent.empty() || parent.size() >= child.size()) return false;
    if (child.compare(0, parent.size(), parent) != 0) return false;
    return child[parent.size()] == '/';
}

bool Overlaps(const std::string &left, const std::string &right) {
    return left == right || IsPrefixOf(left, right) || IsPrefixOf(right, left);
}

bool ReadWholeFile(const fs::path &path, std::string &out) {
    std::ifstream stream(path, std::ios::binary);
    if (!stream) return false;
    out.assign(std::istreambuf_iterator<char>(stream), std::istreambuf_iterator<char>());
    return true;
}
} // namespace

bool ParsePersistentPrefixStorageConfig(const std::string &text,
                                        PersistentPrefixStorageConfig &out,
                                        std::string &error) {
    std::string parseError;
    const json11::Json parsed = json11::Json::parse(text, parseError);
    if (!parseError.empty() || !parsed.is_object()) {
        return Fail(error, "storage_config_invalid_json");
    }
    PersistentPrefixStorageConfig result;
    bool sawWriterFormat = false;
    for (const auto &entry : parsed.object_items()) {
        if (entry.first == "writer_format") {
            if (!entry.second.is_number()) return Fail(error, "storage_config_writer_format_type");
            const double value = entry.second.number_value();
            if (value != double(int(value))) return Fail(error, "storage_config_writer_format_range");
            result.writerFormat = int(value);
            sawWriterFormat = true;
        } else if (entry.first == "legacy_roots") {
            if (!entry.second.is_array()) return Fail(error, "storage_config_legacy_roots_type");
            for (const auto &item : entry.second.array_items()) {
                if (!item.is_string()) return Fail(error, "storage_config_legacy_root_type");
                std::string normalized;
                if (!NormalizeRoot(item.string_value(), normalized, error)) return false;
                if (std::find(result.legacyRoots.begin(), result.legacyRoots.end(), normalized) !=
                    result.legacyRoots.end()) {
                    return Fail(error, "storage_config_duplicate_legacy_root");
                }
                result.legacyRoots.push_back(normalized);
            }
        } else {
            // Unknown fields must fail before any writer is created: a typo
            // silently ignored here would change durability expectations.
            return Fail(error, "storage_config_unknown_field");
        }
    }
    if (!sawWriterFormat) return Fail(error, "storage_config_missing_writer_format");
    if (result.writerFormat != kStorageFormatV3 && result.writerFormat != kStorageFormatV4) {
        return Fail(error, "storage_config_unsupported_writer_format");
    }
    out = result;
    return true;
}

bool SetPersistentPrefixStorageConfig(const PersistentPrefixStorageConfig &config,
                                      std::string &error) {
    if (config.writerFormat != kStorageFormatV3 && config.writerFormat != kStorageFormatV4) {
        return Fail(error, "storage_config_unsupported_writer_format");
    }
    const uint32_t caps = PersistentPrefixStorageCapabilities();
    if (config.writerFormat == kStorageFormatV4 && (caps & STORAGE_WRITE_V4) == 0) {
        // Fail closed: never accept a v4 request and then quietly write v3.
        return Fail(error, "storage_config_writer_format_unavailable");
    }
    if (config.writerFormat == kStorageFormatV3 && !config.legacyRoots.empty()) {
        // A v3 writer already owns its single root; extra legacy v3 roots are a
        // v4-only concept.
        return Fail(error, "storage_config_legacy_roots_require_v4");
    }
    std::vector<std::string> normalized;
    for (const auto &raw : config.legacyRoots) {
        std::string root;
        if (!NormalizeRoot(raw, root, error)) return false;
        if (std::find(normalized.begin(), normalized.end(), root) != normalized.end()) {
            return Fail(error, "storage_config_duplicate_legacy_root");
        }
        normalized.push_back(root);
    }
    std::lock_guard<std::mutex> lock(g_configMutex);
    g_config.writerFormat = config.writerFormat;
    g_config.legacyRoots = normalized;
    g_configSet = true;
    return true;
}

bool PersistentPrefixStorageConfigSet() {
    std::lock_guard<std::mutex> lock(g_configMutex);
    return g_configSet;
}

PersistentPrefixStorageConfig GetPersistentPrefixStorageConfig() {
    std::lock_guard<std::mutex> lock(g_configMutex);
    return g_config;
}

uint32_t PersistentPrefixStorageCapabilities() {
    // Only what this build can actually do. READ_V4/WRITE_V4 join this mask
    // when the v4 manifest-tree reader/writer land; advertising them earlier
    // would make Python accept a v4 request this library cannot serve.
    return STORAGE_READ_V3 | STORAGE_WRITE_V3 | STORAGE_CONFIG;
}

bool ValidateLegacyV3Root(const std::string &raw, const std::string &writerRoot,
                          std::string &error) {
    std::string root;
    if (!NormalizeRoot(raw, root, error)) return false;
    std::error_code ec;
    const fs::path path(root);
    if (fs::is_symlink(path, ec)) return Fail(error, "legacy_root_symlink");
    if (!fs::exists(path, ec) || !fs::is_directory(path, ec)) {
        return Fail(error, "legacy_root_missing");
    }
    const fs::path format = path / "FORMAT";
    if (fs::is_symlink(format, ec)) return Fail(error, "legacy_root_format_symlink");
    if (!fs::is_regular_file(format, ec)) return Fail(error, "legacy_root_format_missing");
    std::string text;
    if (!ReadWholeFile(format, text)) return Fail(error, "legacy_root_format_unreadable");
    if (text != kLegacyFormatText) return Fail(error, "legacy_root_format_unsupported");
    const fs::path catalog = path / "catalog.sqlite3";
    if (fs::is_symlink(catalog, ec)) return Fail(error, "legacy_root_catalog_symlink");
    if (!fs::is_regular_file(catalog, ec)) return Fail(error, "legacy_root_catalog_missing");
    if (!writerRoot.empty()) {
        std::string normalizedWriter;
        std::error_code ignored;
        fs::path writer(writerRoot);
        normalizedWriter = writer.lexically_normal().string();
        if (!normalizedWriter.empty() && normalizedWriter.back() == '/' && normalizedWriter != "/") {
            normalizedWriter.pop_back();
        }
        if (Overlaps(root, normalizedWriter)) {
            return Fail(error, "legacy_root_overlaps_writer_root");
        }
    }
    return true;
}

bool PlanPersistentPrefixStorage(const std::string &prefixCacheDir,
                                 PersistentPrefixStoragePlan &out,
                                 std::string &error) {
    if (prefixCacheDir.empty()) return Fail(error, "storage_plan_empty_prefix_cache_dir");
    std::error_code ec;
    fs::path directory(prefixCacheDir);
    if (!directory.is_absolute()) return Fail(error, "storage_plan_prefix_cache_dir_not_absolute");
    directory = directory.lexically_normal();
    std::string directoryText = directory.string();
    if (directoryText.size() > 1 && directoryText.back() == '/') directoryText.pop_back();

    PersistentPrefixStorageConfig config;
    bool configured = false;
    {
        std::lock_guard<std::mutex> lock(g_configMutex);
        config = g_config;
        configured = g_configSet;
    }

    PersistentPrefixStoragePlan plan;
    plan.writerFormat = configured ? config.writerFormat : kStorageFormatV3;
    plan.legacyRoots = config.legacyRoots;
    plan.v4Writer = plan.writerFormat == kStorageFormatV4;
    if (plan.v4Writer) {
        const uint32_t caps = PersistentPrefixStorageCapabilities();
        if ((caps & STORAGE_WRITE_V4) == 0) {
            return Fail(error, "storage_config_writer_format_unavailable");
        }
        plan.writerRoot = directoryText + "/v4";
    } else {
        // The legacy v3 writer already owns <prefix_cache_dir> and writes into
        // its own /v3 subdirectory, so its writer root is the directory itself.
        plan.writerRoot = directoryText;
    }
    // Every allowed legacy root is revalidated against the concrete writer
    // root, and against the other legacy roots, before anything is opened.
    for (size_t i = 0; i < plan.legacyRoots.size(); ++i) {
        if (!ValidateLegacyV3Root(plan.legacyRoots[i], plan.writerRoot, error)) return false;
        for (size_t j = i + 1; j < plan.legacyRoots.size(); ++j) {
            std::string left, right;
            if (!NormalizeRoot(plan.legacyRoots[i], left, error)) return false;
            if (!NormalizeRoot(plan.legacyRoots[j], right, error)) return false;
            if (Overlaps(left, right)) return Fail(error, "legacy_roots_overlap");
        }
    }
    out = plan;
    return true;
}

} // namespace fastllm
