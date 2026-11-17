#define _GNU_SOURCE
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

/* Fail writes to an fm staging file (".fm-*" under FAKE_WRITE_ROOT) once three
 * bytes are in, with ENOSPC or, for FAKE_WRITE_ERROR=quota, EDQUOT. Returns -1
 * with errno set to refuse, otherwise the byte count the caller may write. */
static ssize_t staging_limit(int fd, size_t count) {
    const char *root = getenv("FAKE_WRITE_ROOT");
    char descriptor[64], path[PATH_MAX];
    struct stat st;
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
    return (ssize_t)count;
}

ssize_t write(int fd, const void *buffer, size_t count) {
    ssize_t (*native)(int, const void *, size_t) = dlsym(RTLD_NEXT, "write");
    if (!native) { errno = EIO; return -1; }
    ssize_t allowed = staging_limit(fd, count);
    if (allowed < 0) return -1;
    return native(fd, buffer, (size_t)allowed);
}

/* Termux's GNU cat moves pipe input with splice(2) instead of write(2). */
ssize_t splice(int fd_in, off_t *off_in, int fd_out, off_t *off_out, size_t len,
               unsigned int flags) {
    ssize_t (*native)(int, off_t *, int, off_t *, size_t, unsigned int) =
        dlsym(RTLD_NEXT, "splice");
    if (!native) { errno = EIO; return -1; }
    ssize_t allowed = staging_limit(fd_out, len);
    if (allowed < 0) return -1;
    return native(fd_in, off_in, fd_out, off_out, (size_t)allowed, flags);
}
