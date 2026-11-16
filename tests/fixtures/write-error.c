#define _GNU_SOURCE
#include <dlfcn.h>
#include <errno.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

ssize_t write(int fd, const void *buffer, size_t count) {
    ssize_t (*native)(int, const void *, size_t) = dlsym(RTLD_NEXT, "write");
    const char *root = getenv("FAKE_WRITE_ROOT");
    char descriptor[64], path[PATH_MAX];
    struct stat st;
    if (!native) { errno = EIO; return -1; }
    if (root && count && !fstat(fd, &st) && S_ISREG(st.st_mode)) {
        snprintf(descriptor, sizeof(descriptor), "/proc/self/fd/%d", fd);
        ssize_t length = readlink(descriptor, path, sizeof(path) - 1);
        if (length >= 0) {
            path[length] = 0;
            const char *base = strrchr(path, '/');
            if (!strncmp(path, root, strlen(root)) && path[strlen(root)] == '/' &&
                base && !strncmp(base + 1, ".fm-", 4)) {
                off_t position = lseek(fd, 0, SEEK_CUR);
                if (position >= 3) {
                    const char *kind = getenv("FAKE_WRITE_ERROR");
                    errno = kind && !strcmp(kind, "quota") ? EDQUOT : ENOSPC;
                    return -1;
                }
                if (position >= 0 && count > (size_t)(3 - position))
                    count = (size_t)(3 - position);
            }
        }
    }
    return native(fd, buffer, count);
}
