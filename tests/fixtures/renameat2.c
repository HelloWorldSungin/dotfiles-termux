#define _GNU_SOURCE
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <linux/fs.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

int renameat2(int fromfd, const char *from, int tofd, const char *to, unsigned flags) {
    const char *mode = getenv("FAKE_RENAME_MODE");
    const char *target = getenv("FAKE_RENAME_TARGET");
    if (flags != RENAME_NOREPLACE || fromfd != AT_FDCWD || tofd != AT_FDCWD) {
        errno = EINVAL;
        return -1;
    }
    if (mode) {
        if (!strcmp(mode, "unsupported")) { errno = EOPNOTSUPP; return -1; }
        if (!strcmp(mode, "no-syscall")) { errno = ENOSYS; return -1; }
        if (!strcmp(mode, "invalid-flags")) { errno = EINVAL; return -1; }
        if (!strcmp(mode, "permission") && (!target || !strcmp(target, to))) { errno = EACCES; return -1; }
        if (target && !strcmp(target, to)) {
            if (!strcmp(mode, "directory")) {
                if (mkdir(to, 0700)) return -1;
            } else if (!strcmp(mode, "file")) {
                int fd = open(to, O_WRONLY | O_CREAT | O_EXCL, 0600);
                if (fd < 0) return -1;
                ssize_t count = write(fd, "rival", 5);
                close(fd);
                if (count != 5) { errno = EIO; return -1; }
            } else if (!strcmp(mode, "symlink")) {
                const char *link_target = getenv("FAKE_RENAME_LINK");
                if (!link_target || symlink(link_target, to)) return -1;
            }
        }
    }
    int (*native)(int, const char *, int, const char *, unsigned) = dlsym(RTLD_NEXT, "renameat2");
    if (!native) { errno = ENOSYS; return -1; }
    return native(fromfd, from, tofd, to, flags);
}
