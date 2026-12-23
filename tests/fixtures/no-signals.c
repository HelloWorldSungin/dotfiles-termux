#define _GNU_SOURCE
#include <dlfcn.h>
#include <errno.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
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

static int is_self_or_child(pid_t pid) {
    char path[64], stat[1024];
    if (pid == getpid()) return 1;
    if (pid <= 1) return 0;
    snprintf(path, sizeof(path), "/proc/%d/stat", (int)pid);
    FILE *in = fopen(path, "r");
    if (!in) return 0;
    size_t length = fread(stat, 1, sizeof(stat) - 1, in);
    fclose(in);
    stat[length] = 0;
    char *after_name = strrchr(stat, ')');
    int parent;
    return after_name && sscanf(after_name + 1, " %*c %d", &parent) == 1 && parent == getpid();
}

static int exists(pid_t pid) {
    char path[64];
    snprintf(path, sizeof(path), "/proc/%d", (int)pid);
    return pid <= 1 || access(path, F_OK) == 0;
}

static int guarded(const char *call, pid_t leader, pid_t target, int sig) {
    int can_stop_a_process = sig != 0 && sig != SIGCONT;
    if (sig != 0 && !is_self_or_child(leader) && (can_stop_a_process || exists(leader)))
        return refuse(call, target, sig);
    int (*native)(pid_t, int) = dlsym(RTLD_NEXT, "kill");
    if (!native) { errno = EIO; return -1; }
    return native(target, sig);
}

int kill(pid_t pid, int sig) {
    return guarded("kill", pid < -1 ? -pid : pid, pid, sig);
}

int killpg(pid_t group, int sig) {
    return guarded("killpg", group, -group, sig);
}
