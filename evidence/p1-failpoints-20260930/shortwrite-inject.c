// 短写 / 半截记录（torn record）故障注入器（LD_PRELOAD，只读注入，不改产品代码）。
//
// 与现成注入器 evidence/async-commit-20260930/inject-io.c 的区别：
//   现成注入器只能让一次 write() **整体失败（0 字节落盘）**，造不出"只写了一半"。
//   本注入器针对 `<cache>/v4/control.log` 的 write()，可以：
//     · 真实短写：只把前 K 字节写进文件并返回 K（POSIX 允许的合法 short write）；
//     · 短写后报错：把前 K 字节写进文件，然后返回 -1 + errno（torn record，文件里留下 K 字节半截记录）；
//     · 短写后**重试仍失败**：第 1 次真实短写返回 K，第 2 次（调用方重试剩余字节）返回 -1 + errno。
//   这些正是产品修复①（disk_prefix_format_v4.cpp:737-752 的"失败即 ftruncate 截回写前长度"）
//   要覆盖、但一直没被实测的路径。
//
// 环境变量（INJECT_SKIP / INJECT_COUNT / INJECT_PATH 沿用现成注入器命名风格）：
//   INJECT_PATH     默认 control.log；按 readlink(/proc/self/fd/N) 的**子串**匹配
//   INJECT_SKIP     跳过前 N 次匹配到的 write 调用（默认 0）
//   INJECT_COUNT    命中的调用次数（默认 1）
//   SHORT_BYTES     每次命中只写前 K 字节（默认 64；K>=请求长度时自动 K=请求长度-1 保证"短"）
//   SHORT_THEN_ERR  设了就"写完 K 字节后返回 -1"（torn record 模式）
//   SHORT_RETRY_ERR 设了就"第 1 次命中返回 K，其后命中直接返回 -1"（重试失败模式）
//   SHORT_NO_ROLLBACK 设了就让产品回滚用的 ftruncate() 失败（反证用：证明半截字节真的在盘上）
//   INJECT_ERRNO    失败时设置的 errno（默认 5=EIO）
//   INJECT_VERBOSE  设了会打印每一次匹配到的 write（枚举/核对用）
//
// 证据行格式（脚本按 [inject-sw] HIT 判定注入是否命中）：
//   [inject-sw] HIT write fd=8 seen=1 idx=1 req=8192 wrote=64 mode=short_then_err pre=32768 post=32832 ret=-1 errno=5
//   pre/post = 调用前后用 fstat 读到的文件大小 —— post-pre=wrote 证明那 K 字节确实落到了盘上。
#define _GNU_SOURCE
#include <dlfcn.h>
#include <errno.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

static ssize_t (*real_write)(int, const void *, size_t);
static int (*real_ftruncate)(int, off_t);
static char g_path[256] = "control.log";
static int g_errno = 5;
static long g_skip = 0, g_count = 1;
static long g_short = 64;
static int g_then_err = 0, g_retry_err = 0, g_no_rollback = 0, g_verbose = 0;
static long g_seen = 0, g_trunc_seen = 0;
static int g_init = 0;
static __thread int g_in = 0;   // 防递归：本 hook 内的 fprintf(stderr) 会再走 write()

static void init(void) {
    if (g_init) return;
    g_init = 1;
    real_write = (ssize_t (*)(int, const void *, size_t))dlsym(RTLD_NEXT, "write");
    real_ftruncate = (int (*)(int, off_t))dlsym(RTLD_NEXT, "ftruncate");
    const char *s;
    if ((s = getenv("INJECT_PATH"))) snprintf(g_path, sizeof g_path, "%s", s);
    if ((s = getenv("INJECT_ERRNO"))) g_errno = atoi(s);
    if ((s = getenv("INJECT_SKIP"))) g_skip = atol(s);
    if ((s = getenv("INJECT_COUNT"))) g_count = atol(s);
    if ((s = getenv("SHORT_BYTES"))) g_short = atol(s);
    g_then_err = getenv("SHORT_THEN_ERR") != NULL;
    g_retry_err = getenv("SHORT_RETRY_ERR") != NULL;
    g_no_rollback = getenv("SHORT_NO_ROLLBACK") != NULL;
    g_verbose = getenv("INJECT_VERBOSE") != NULL;
    fprintf(stderr,
            "[inject-sw] armed path~%s skip=%ld count=%ld short=%ld then_err=%d retry_err=%d "
            "no_rollback=%d errno=%d\n",
            g_path, g_skip, g_count, g_short, g_then_err, g_retry_err, g_no_rollback, g_errno);
}

// 只看目标文件，避免误伤 SQLite / 模型 / stdout 的 IO。不缓存 fd：fd 会被复用给别的文件。
static int matches(int fd, char *out, size_t outlen) {
    if (g_path[0] == '\0') return 0;
    char link[64], target[PATH_MAX];
    snprintf(link, sizeof link, "/proc/self/fd/%d", fd);
    const ssize_t n = readlink(link, target, sizeof target - 1);
    if (n <= 0) return 0;
    target[n] = 0;
    if (out && outlen) snprintf(out, outlen, "%s", target);
    return strstr(target, g_path) != NULL;
}

ssize_t write(int fd, const void *buf, size_t n) {
    if (g_in) { if (!real_write) init(); return real_write(fd, buf, n); }
    init();
    char path[PATH_MAX];
    if (!matches(fd, path, sizeof path)) return real_write(fd, buf, n);

    g_in = 1;
    const long seen = ++g_seen;
    if (seen <= g_skip || seen > g_skip + g_count) {
        if (g_verbose)
            fprintf(stderr, "[inject-sw] pass write fd=%d seen=%ld req=%zu path=%s\n", fd, seen, n,
                    path);
        g_in = 0;
        return real_write(fd, buf, n);
    }
    const long idx = seen - g_skip;

    size_t k = (g_short > 0) ? (size_t)g_short : 0;
    int clamped = 0;
    if (k >= n && n > 0) { k = n - 1; clamped = 1; }   // 保证真的是"短"写
    const int skip_write = (g_retry_err && idx > 1);    // 重试失败模式：第 2 次起不再写
    struct stat st;
    memset(&st, 0, sizeof st);
    fstat(fd, &st);
    const long long pre = (long long)st.st_size;
    ssize_t wrote = 0;
    if (!skip_write && k > 0) wrote = real_write(fd, buf, k);
    struct stat st2;
    memset(&st2, 0, sizeof st2);
    fstat(fd, &st2);
    const long long post = (long long)st2.st_size;

    const int fail = g_then_err || skip_write;
    const char *mode = skip_write ? "retry_err" : (g_then_err ? "short_then_err" : "short");
    fprintf(stderr,
            "[inject-sw] HIT write fd=%d seen=%ld idx=%ld req=%zu wrote=%zd mode=%s pre=%lld "
            "post=%lld ret=%d errno=%d clamped=%d path=%s\n",
            fd, seen, idx, n, wrote, mode, pre, post, fail ? -1 : (int)wrote, fail ? g_errno : 0,
            clamped, path);
    g_in = 0;
    if (wrote < 0) return -1;                 // 真实 write 自己失败了，原样上报
    if (fail) { errno = g_errno; return -1; }
    return wrote;                             // 真实短写：把 K 字节交给调用方
}

// 反证用：让产品回滚用的 ftruncate() 失败，从而把"半截字节确实在盘上、且回滚是唯一防线"钉死。
int ftruncate(int fd, off_t length) {
    if (g_in) { if (!real_ftruncate) init(); return real_ftruncate(fd, length); }
    init();
    if (!g_no_rollback) return real_ftruncate(fd, length);
    char path[PATH_MAX];
    if (!matches(fd, path, sizeof path)) return real_ftruncate(fd, length);
    g_in = 1;
    const long seen = ++g_trunc_seen;
    if (seen == 1) {
        fprintf(stderr,
                "[inject-sw] HIT ftruncate fd=%d len=%lld -> -1 errno=%d (SHORT_NO_ROLLBACK) path=%s\n",
                fd, (long long)length, g_errno, path);
        g_in = 0;
        errno = g_errno;
        return -1;
    }
    g_in = 0;
    return real_ftruncate(fd, length);
}
