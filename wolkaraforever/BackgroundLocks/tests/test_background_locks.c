#include "BackgroundLocks.h"
#include <errno.h>
#include <fcntl.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/file.h>
#include <sys/wait.h>
#include <unistd.h>
#define CHECK(x) do { if (!(x)) { fprintf(stderr, "FAIL %d: %s (errno %d)\n", __LINE__, #x, errno); exit(1); } } while (0)
static char path[1024], other[1024];
// Another process's view, as iOS has it.
static int taken(const char *name) {
    pid_t child = fork();
    if (!child) {
        int f = open(name, O_RDWR); struct flock r = { .l_type = F_WRLCK, .l_whence = SEEK_SET };
        _exit(f < 0 ? 9 : flock(f, LOCK_EX | LOCK_NB) || flock(f, LOCK_UN) ? 1 : fcntl(f, F_SETLK, &r) == -1 ? 1 : 0);
    }
    int s; waitpid(child, &s, 0); return WEXITSTATUS(s);
}
static void *busy(void *unused) {
    (void)unused; int f = open(other, O_RDWR); CHECK(f >= 0);
    for (int i = 0; i < 3000; i++) { CHECK(!tk_held_flock(f, LOCK_SH)); CHECK(!tk_held_flock(f, LOCK_UN)); }
    close(f); return NULL;
}
int main(int argc, char **argv) {
    CHECK(argc == 2);
    snprintf(path, sizeof path, "%s/a.lock", argv[1]); snprintf(other, sizeof other, "%s/b.lock", argv[1]);
    int a = open(path, O_CREAT | O_RDWR, 0600), b = open(other, O_CREAT | O_RDWR, 0600); CHECK(a >= 0 && b >= 0);
    struct flock r = { .l_type = F_WRLCK, .l_whence = SEEK_SET, .l_start = 0, .l_len = 10 };
    CHECK(!tk_held_flock(a, LOCK_EX | LOCK_NB)); CHECK(tk_held_fcntl(b, F_SETLK, &r) != -1);
    CHECK(taken(path) == 1 && taken(other) == 1);
    CHECK(tk_locks_let_go() == 2); CHECK(tk_locks_let_go() == 0);
    CHECK(!taken(path) && !taken(other));
    // Taken while away: a second opener is refused, and nothing is really locked.
    int again = open(path, O_RDWR); CHECK(tk_held_flock(again, LOCK_EX | LOCK_NB) == -1 && errno == EWOULDBLOCK);
    CHECK(!taken(path));
    CHECK(tk_locks_take_back() == 2); CHECK(taken(path) == 1 && taken(other) == 1);
    // Released, or closed and the number used again: not taken back.
    r.l_type = F_UNLCK; CHECK(tk_held_fcntl(b, F_SETLK, &r) != -1); CHECK(!taken(other));
    CHECK(tk_locks_let_go() == 1); close(a); int reused = open("/dev/null", O_RDONLY); CHECK(reused == a);
    CHECK(tk_locks_take_back() == 0); CHECK(!taken(path));
    // Everything else passes through.
    CHECK(tk_held_fcntl(b, F_SETFD, FD_CLOEXEC) != -1 && (tk_held_fcntl(b, F_GETFD) & FD_CLOEXEC));
    char name[1024]; CHECK(tk_held_fcntl(b, F_GETPATH, name) != -1 && strstr(name, "b.lock"));
    CHECK(tk_held_flock(-1, LOCK_EX) == -1 && errno == EBADF);
    pthread_t t[4]; for (int i = 0; i < 4; i++) CHECK(!pthread_create(&t[i], NULL, busy, NULL));
    for (int i = 0; i < 200; i++) { tk_locks_let_go(); usleep(100); tk_locks_take_back(); }
    for (int i = 0; i < 4; i++) pthread_join(t[i], NULL);
    CHECK(!taken(other)); puts("background locks: ok"); return 0;
}
