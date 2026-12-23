#define _GNU_SOURCE
#include <dlfcn.h>
#include <errno.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>

static int refuse(const char *call, pid_t target, int sig) {
    const char *log = getenv("FAKE_LOG");
    char path[4096];
    if (log) {
        snprintf(path, sizeof(path), "%s.proc", log);
        FILE *out = fopen(path, "a");
        if (out) {
            fprintf(out, "%s %d %d\n", call, (int)target, sig);
            fclose(out);
        }
    }
    errno = EPERM;
    return -1;
}

int kill(pid_t pid, int sig) {
    if (pid != getpid()) return refuse("kill", pid, sig);
    int (*native)(pid_t, int) = dlsym(RTLD_NEXT, "kill");
    if (!native) { errno = EIO; return -1; }
    return native(pid, sig);
}

int killpg(pid_t group, int sig) {
    return refuse("killpg", group, sig);
}
