// 故障注入（只读注入，不改产品代码）：让 <cache>/v4/control.log 的第 N 次 write/fdatasync
// 假装失败，用来验证"写错/写满"时缓存是否 fail-closed。
// 环境变量：INJECT_FN=write|fdatasync|fsync  INJECT_ERRNO=5(EIO)|28(ENOSPC)
//           INJECT_SKIP=前 N 次放行            INJECT_COUNT=连续失败次数
//           INJECT_PATH=只对路径含该子串的 fd 生效（默认 control.log）
#define _GNU_SOURCE
#include <dlfcn.h>
#include <errno.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static ssize_t (*real_write)(int, const void *, size_t);
static int (*real_fdatasync)(int);
static int (*real_fsync)(int);
static char g_fn[32] = "write", g_path[256] = "control.log";
static int g_errno = 5, g_skip = 0, g_count = 1, g_seen = 0, g_failed = 0, g_init = 0;

struct FdCache { int fd; int hit; };
static struct FdCache g_cache[64];
static int g_cache_n = 0;

static void init(void) {
    if (g_init) return;
    g_init = 1;
    real_write = (ssize_t (*)(int, const void *, size_t))dlsym(RTLD_NEXT, "write");
    real_fdatasync = (int (*)(int))dlsym(RTLD_NEXT, "fdatasync");
    real_fsync = (int (*)(int))dlsym(RTLD_NEXT, "fsync");
    const char *s;
    if ((s = getenv("INJECT_FN"))) snprintf(g_fn, sizeof g_fn, "%s", s);
    if ((s = getenv("INJECT_ERRNO"))) g_errno = atoi(s);
    if ((s = getenv("INJECT_SKIP"))) g_skip = atoi(s);
    if ((s = getenv("INJECT_COUNT"))) g_count = atoi(s);
    if ((s = getenv("INJECT_PATH"))) snprintf(g_path, sizeof g_path, "%s", s);
    fprintf(stderr, "[inject] armed fn=%s errno=%d skip=%d count=%d path~%s\n",
            g_fn, g_errno, g_skip, g_count, g_path);
}
static int matches(int fd) {                       // 只看目标文件，避免误伤 SQLite/模型 IO
    for (int i = 0; i < g_cache_n; ++i) if (g_cache[i].fd == fd) return g_cache[i].hit;
    char link[64], target[PATH_MAX];
    snprintf(link, sizeof link, "/proc/self/fd/%d", fd);
    const ssize_t n = readlink(link, target, sizeof target - 1);
    int hit = 0;
    if (n > 0) { target[n] = 0; hit = strstr(target, g_path) != NULL; }
    if (g_cache_n < 64) { g_cache[g_cache_n].fd = fd; g_cache[g_cache_n].hit = hit; ++g_cache_n; }
    return hit;
}
static int should_fail(int fd, const char *fn) {
    init();
    if (strcmp(fn, g_fn) != 0 || !matches(fd)) return 0;
    if (g_seen++ < g_skip) return 0;
    if (g_failed >= g_count) return 0;
    ++g_failed;
    fprintf(stderr, "[inject] FAIL %s fd=%d seen=%d errno=%d\n", fn, fd, g_seen, g_errno);
    errno = g_errno;
    return 1;
}
ssize_t write(int fd, const void *buf, size_t n) {
    if (should_fail(fd, "write")) return -1;
    if (!real_write) init();
    return real_write(fd, buf, n);
}
int fdatasync(int fd) {
    if (should_fail(fd, "fdatasync")) return -1;
    if (!real_fdatasync) init();
    return real_fdatasync(fd);
}
int fsync(int fd) {
    if (should_fail(fd, "fsync")) return -1;
    if (!real_fsync) init();
    return real_fsync(fd);
}
