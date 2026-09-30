// P1 系统调用级故障场景最小夹具（纯 CPU，无 CUDA / 无模型 / 无服务）。
//
// 目的：配合证据目录里现成的 LD_PRELOAD 注入器（../../async-commit-20260930/libinject-io.so），
// 在 v4 存储真实的 write / fdatasync / fsync(目录) 调用点上注入 ENOSPC(28)，然后用**独立进程**
// 重开存储，核对三条语义：
//   ① 失败的检查点绝不发布（要么 Load 失败，要么根本不进 live 集合）；
//   ② 不得发布"半截检查点"（Load 成功时对象集合必须逐字节完整，不许缺项）；
//   ③ 注入前已提交的检查点不受连坐；注入后仍能继续提交。
//
// 只使用 DiskPrefixV4Store 的公开 API。夹具自带数据目录参数，不依赖 TMPDIR，不写 /tmp。
//
// 用法（由 p1-syscall-failpoints.sh 调用）：
//   p1-store-failpoint-fixture prep          <caseDir>
//   p1-store-failpoint-fixture setup         <caseDir>
//   p1-store-failpoint-fixture attack        <caseDir>
//   p1-store-failpoint-fixture attack-follow <caseDir>
//   p1-store-failpoint-fixture compact       <caseDir>
//   p1-store-failpoint-fixture verify        <caseDir> <expectTarget 0|1> <expectEarly2 0|1> <commitAfter 0|1>
//   p1-store-failpoint-fixture reopen-load   <caseDir>
//   p1-store-failpoint-fixture rebuild       <caseDir>
//
// 所有输出以 "[p1] " 开头，便于脚本 grep 与报告引用。

#include "utils/disk_prefix_cache.h"

#include <algorithm>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <string>
#include <vector>

namespace fs = std::filesystem;
using fastllm::DiskPrefixCache;
using fastllm::DiskPrefixV4Store;

static int g_fail = 0;
#define CHECK(cond)                                                          \
    do {                                                                     \
        if (!(cond)) {                                                       \
            std::fprintf(stderr, "[p1] FAIL line %d: %s\n", __LINE__, #cond); \
            ++g_fail;                                                        \
        }                                                                    \
    } while (0)

struct Case {
    fs::path dir;      // <caseDir>
    fs::path cache;    // <caseDir>/cache
    std::string identity = DiskPrefixCache::Digest("p1-identity");
    std::string keyEarly1 = DiskPrefixCache::Digest("p1-earlier1");
    std::string keyEarly2 = DiskPrefixCache::Digest("p1-earlier2");
    std::string keyTarget = DiskPrefixCache::Digest("p1-target");
    std::string keyAfter = DiskPrefixCache::Digest("p1-after");
};

static Case MakeCase(const char *dir) {
    Case ctx;
    ctx.dir = fs::path(dir);
    ctx.cache = ctx.dir / "cache";
    return ctx;
}

static DiskPrefixV4Store::Object Obj(const std::string &bytes, uint32_t kind) {
    DiskPrefixV4Store::Object object;
    object.bytes = bytes;
    object.kind = kind;
    object.hash = DiskPrefixCache::Digest(bytes);
    return object;
}

static std::string Desc(const char *tag) {
    return std::string("{\"state\":\"") + DiskPrefixCache::Digest(tag) + "\"}";
}

// 逐字节期望集：把每个对象的内容摘要排序后拼起来再摘要一次 —— 与顺序无关，但能发现
// "少一个对象 / 多一个对象 / 某个对象字节不同"。
static std::string SetKey(const std::vector<std::string> &objects) {
    std::vector<std::string> digests;
    for (const auto &bytes : objects) digests.push_back(DiskPrefixCache::Digest(bytes));
    std::sort(digests.begin(), digests.end());
    std::string joined;
    for (const auto &digest : digests) {
        joined += digest;
        joined += ";";
    }
    return DiskPrefixCache::Digest(joined);
}

static std::string TargetSet(const Case &ctx) {
    return SetKey({std::string(2048, 'T'), std::string(512, 'U')});
}

static void ReportLoad(const char *name, DiskPrefixV4Store &store, const std::string &key,
                       const std::string &expectedSet) {
    std::string identity;
    std::vector<std::string> loaded;
    std::string error;
    const bool ok = store.Load(key, identity, loaded, error);
    const std::string got = ok ? SetKey(loaded) : std::string("-");
    std::fprintf(stdout, "[p1] load name=%s ok=%d objects=%zu set=%s expect=%s match=%d error=%s\n",
                 name, int(ok), loaded.size(), got.c_str(),
                 expectedSet.empty() ? "-" : expectedSet.c_str(),
                 int(ok && !expectedSet.empty() && got == expectedSet), error.c_str());
    std::fflush(stdout);
}

static void ReportStats(const char *tag, DiskPrefixV4Store &store) {
    std::fprintf(stdout, "[p1] stats tag=%s live_checkpoints=%llu live_bytes=%llu\n", tag,
                 (unsigned long long)store.LiveCheckpoints(),
                 (unsigned long long)store.LiveBytes());
    std::fflush(stdout);
}

int main(int argc, char **argv) {
    if (argc < 3) {
        std::fprintf(stderr, "usage: %s <phase> <caseDir> [...]\n", argv[0]);
        return 64;
    }
    const std::string phase = argv[1];
    const Case ctx = MakeCase(argv[2]);
    std::string error;

    if (phase == "prep") {
        // 只创建 FORMAT + catalog（不提交任何检查点）→ control.log 仍不存在。
        // 这样下一进程里的第一次提交才会"新建 control.log"，从而触发父目录 fsync。
        auto store = DiskPrefixV4Store::Open(ctx.cache.string(), 1ull << 30, error);
        std::fprintf(stdout, "[p1] prep open_ok=%d error=%s log_exists=%d\n", int(store != nullptr),
                     error.c_str(), int(fs::exists(ctx.cache / "v4" / "control.log")));
        // 这里故意不 CHECK：本阶段也被注入场景复用，"打不开"是期望结果之一，由脚本判定。
        return 0;
    }

    if (phase == "setup") {
        auto store = DiskPrefixV4Store::Open(ctx.cache.string(), 1ull << 30, error);
        CHECK(store != nullptr);
        if (!store) { std::fprintf(stdout, "[p1] setup open_failed error=%s\n", error.c_str()); return 3; }
        uint64_t sequence = 0;
        const bool first = store->CommitCheckpoint(ctx.keyEarly1, ctx.identity,
                                                   {Obj(std::string(4096, 'E'), 1)},
                                                   Desc("p1-earlier1"), &sequence, error);
        std::fprintf(stdout, "[p1] setup commit_early1=%d seq=%llu error=%s\n", int(first),
                     (unsigned long long)sequence, error.c_str());
        CHECK(first);
        error.clear();
        const bool second = store->CommitCheckpoint(ctx.keyEarly2, ctx.identity,
                                                    {Obj(std::string(1024, 'F'), 1)},
                                                    Desc("p1-earlier2"), &sequence, error);
        std::fprintf(stdout, "[p1] setup commit_early2=%d seq=%llu error=%s\n", int(second),
                     (unsigned long long)sequence, error.c_str());
        CHECK(second);
        ReportStats("after-setup", *store);
        return g_fail ? 1 : 0;
    }

    if (phase == "attack" || phase == "attack-follow") {
        auto store = DiskPrefixV4Store::Open(ctx.cache.string(), 1ull << 30, error);
        CHECK(store != nullptr);
        if (!store) { std::fprintf(stdout, "[p1] attack open_failed error=%s\n", error.c_str()); return 3; }
        uint64_t sequence = 0;
        const bool ok = store->CommitCheckpoint(ctx.keyTarget, ctx.identity,
                                                {Obj(std::string(2048, 'T'), 1),
                                                 Obj(std::string(512, 'U'), 3)},
                                                Desc("p1-target"), &sequence, error);
        std::fprintf(stdout, "[p1] attack commit_target_ok=%d seq=%llu error=%s\n", int(ok),
                     (unsigned long long)sequence, error.c_str());
        if (phase == "attack-follow") {
            error.clear();
            const bool after = store->CommitCheckpoint(ctx.keyAfter, ctx.identity,
                                                       {Obj(std::string(3072, 'G'), 1)},
                                                       Desc("p1-after"), &sequence, error);
            std::fprintf(stdout,
                         "[p1] attack commit_after_ok=%d seq=%llu error=%s (同进程、注入已用尽)\n",
                         int(after), (unsigned long long)sequence, error.c_str());
        }
        ReportStats("after-attack", *store);
        std::fflush(stdout);
        // 这里故意**不**用 CHECK 判 ok：ok 的期望由注入点决定，脚本负责判定。
        return 0;
    }

    if (phase == "commit-after") {
        // 注入进程已退出后，用**新进程**再提交一笔：验证失败提交遗留的日志尾巴
        // 会不会让后续提交复用同一个 sequence（后续重建判为 v4_control_sequence）。
        auto store = DiskPrefixV4Store::Open(ctx.cache.string(), 1ull << 30, error);
        CHECK(store != nullptr);
        if (!store) return 3;
        uint64_t sequence = 0;
        const bool ok = store->CommitCheckpoint(ctx.keyAfter, ctx.identity,
                                                {Obj(std::string(3072, 'G'), 1)},
                                                Desc("p1-after"), &sequence, error);
        std::fprintf(stdout, "[p1] commit_after ok=%d seq=%llu error=%s\n", int(ok),
                     (unsigned long long)sequence, error.c_str());
        std::fflush(stdout);
        return ok ? 0 : 4;
    }

    if (phase == "compact") {
        auto store = DiskPrefixV4Store::Open(ctx.cache.string(), 1ull << 30, error);
        CHECK(store != nullptr);
        if (!store) { std::fprintf(stdout, "[p1] compact open_failed error=%s\n", error.c_str()); return 3; }
        std::string compactError;
        const bool ok = store->Compact(compactError);
        std::fprintf(stdout, "[p1] compact ok=%d error=%s\n", int(ok), compactError.c_str());
        std::fflush(stdout);
        // 同进程立刻读（若 Compact 在 rename 之后失败，索引可能还指向旧日志偏移）。
        ReportLoad("same_process_e1", *store, ctx.keyEarly1,
                   SetKey({std::string(4096, 'E')}));
        ReportLoad("same_process_e2", *store, ctx.keyEarly2,
                   SetKey({std::string(1024, 'F')}));
        ReportStats("after-compact", *store);
        std::fflush(stdout);
        return 0;
    }

    if (phase == "reopen-load") {
        auto store = DiskPrefixV4Store::Open(ctx.cache.string(), 1ull << 30, error);
        std::fprintf(stdout, "[p1] reopen open_ok=%d error=%s\n", int(store != nullptr), error.c_str());
        if (!store) return 3;
        ReportLoad("reopen_e1", *store, ctx.keyEarly1, SetKey({std::string(4096, 'E')}));
        ReportLoad("reopen_e2", *store, ctx.keyEarly2, SetKey({std::string(1024, 'F')}));
        ReportStats("reopen", *store);
        std::fflush(stdout);
        return 0;
    }

    if (phase == "rebuild") {
        auto store = DiskPrefixV4Store::Open(ctx.cache.string(), 1ull << 30, error);
        CHECK(store != nullptr);
        if (!store) return 3;
        std::string rebuildError;
        const bool ok = store->RebuildIndex(rebuildError);
        std::fprintf(stdout, "[p1] rebuild ok=%d error=%s\n", int(ok), rebuildError.c_str());
        ReportLoad("rebuild_e1", *store, ctx.keyEarly1, SetKey({std::string(4096, 'E')}));
        ReportLoad("rebuild_e2", *store, ctx.keyEarly2, SetKey({std::string(1024, 'F')}));
        std::fflush(stdout);
        return 0;
    }

    if (phase == "verify") {
        // 纯报告阶段：只打印事实，不用 CHECK 断言（期望由脚本按场景判定，
        // 否则产品缺陷会被夹具的硬断言掩盖成"夹具失败"）。argv[3]=是否再提交一笔。
        const bool commitAfter = argc > 3 && std::atoi(argv[3]) != 0;
        auto store = DiskPrefixV4Store::Open(ctx.cache.string(), 1ull << 30, error);
        std::fprintf(stdout, "[p1] verify open_ok=%d error=%s\n", int(store != nullptr), error.c_str());
        if (!store) return 3;
        const std::string early1Set = SetKey({std::string(4096, 'E')});
        const std::string early2Set = SetKey({std::string(1024, 'F')});
        ReportStats("verify_open", *store);
        ReportLoad("e1", *store, ctx.keyEarly1, early1Set);
        ReportLoad("e2", *store, ctx.keyEarly2, early2Set);
        ReportLoad("target", *store, ctx.keyTarget, TargetSet(ctx));
        // 显式重建（恢复入口之一）：必须幂等，不得把未发布的检查点"复活"，也不得丢掉已发布的。
        std::string rebuildError;
        const bool rebuilt = store->RebuildIndex(rebuildError);
        std::fprintf(stdout, "[p1] rebuild_after_inject ok=%d error=%s\n", int(rebuilt),
                     rebuildError.c_str());
        ReportStats("verify_rebuild", *store);
        ReportLoad("e1_rebuild", *store, ctx.keyEarly1, early1Set);
        ReportLoad("e2_rebuild", *store, ctx.keyEarly2, early2Set);
        ReportLoad("target_rebuild", *store, ctx.keyTarget, TargetSet(ctx));
        if (commitAfter) {
            error.clear();
            uint64_t sequence = 0;
            const bool after = store->CommitCheckpoint(ctx.keyAfter, ctx.identity,
                                                       {Obj(std::string(3072, 'G'), 1)},
                                                       Desc("p1-after"), &sequence, error);
            std::fprintf(stdout, "[p1] verify commit_after_ok=%d seq=%llu error=%s\n", int(after),
                         (unsigned long long)sequence, error.c_str());
            ReportLoad("after", *store, ctx.keyAfter, SetKey({std::string(3072, 'G')}));
        }
        std::fprintf(stdout, "[p1] verify done failures=%d\n", g_fail);
        std::fflush(stdout);
        return g_fail ? 1 : 0;
    }

    std::fprintf(stderr, "unknown phase: %s\n", phase.c_str());
    return 64;
}
