#include "BackgroundLocks.h"
#include <errno.h>
#include <fcntl.h>
#include <pthread.h>
#include <stdarg.h>
#include <stdbool.h>
#include <sys/file.h>
#include <sys/stat.h>

enum { MOST = 256 };
typedef struct { int file; dev_t device; ino_t inode; bool whole; int operation; struct flock range; } held;
static held locks[MOST];
static int count;
static bool away;
static pthread_mutex_t guard = PTHREAD_MUTEX_INITIALIZER;

static bool identify(int file, held *lock) {
    struct stat s;
    if (fstat(file, &s)) return false;
    lock->file = file; lock->device = s.st_dev; lock->inode = s.st_ino;
    return true;
}
static bool same(const held *a, const held *b) {
    if (a->device != b->device || a->inode != b->inode || a->whole != b->whole) return false;
    // flock belongs to the open file, a record lock to the process.
    if (a->whole) return a->file == b->file;
    return a->range.l_whence == b->range.l_whence && a->range.l_start == b->range.l_start && a->range.l_len == b->range.l_len;
}
static void forget(const held *lock, bool all) {
    for (int i = count - 1; i >= 0; i--)
        if (same(&locks[i], lock) || (all && !locks[i].whole && locks[i].device == lock->device && locks[i].inode == lock->inode))
            locks[i] = locks[--count];
}
static void remember(const held *lock) {
    forget(lock, false);
    if (count < MOST) locks[count++] = *lock;
}
// The descriptor may have been closed, and its number used again, since the lock was taken.
static bool current(const held *lock) {
    held now;
    return identify(lock->file, &now) && now.device == lock->device && now.inode == lock->inode;
}

int tk_held_flock(int file, int operation) {
    held lock = { .whole = true, .operation = operation & ~LOCK_NB };
    pthread_mutex_lock(&guard);
    if (away && identify(file, &lock)) {
        int result = 0;
        for (int i = 0; i < count && lock.operation != LOCK_UN; i++)
            if (locks[i].whole && locks[i].file != file && locks[i].device == lock.device && locks[i].inode == lock.inode &&
                (locks[i].operation == LOCK_EX || lock.operation == LOCK_EX) && current(&locks[i])) result = -1;
        if (!result) { if (lock.operation == LOCK_UN) forget(&lock, false); else remember(&lock); }
        pthread_mutex_unlock(&guard);
        if (result) errno = EWOULDBLOCK;
        return result;
    }
    pthread_mutex_unlock(&guard);
    int result = flock(file, operation);          // may wait, so not under the guard
    int code = errno;
    if (!result && identify(file, &lock)) {
        pthread_mutex_lock(&guard);
        if (lock.operation == LOCK_UN) forget(&lock, false);
        else { remember(&lock); if (away) flock(file, LOCK_UN); }
        pthread_mutex_unlock(&guard);
    }
    errno = code;
    return result;
}

int tk_held_fcntl(int file, int command, ...) {
    va_list arguments; va_start(arguments, command);
    void *argument = va_arg(arguments, void *);   // one eight-byte slot, whatever its type
    va_end(arguments);
    if ((command != F_SETLK && command != F_SETLKW) || !argument) return fcntl(file, command, argument);
    held lock = { .whole = false, .range = *(struct flock *)argument };
    bool release = lock.range.l_type == F_UNLCK, all = release && !lock.range.l_start && !lock.range.l_len;
    pthread_mutex_lock(&guard);
    if (away && identify(file, &lock)) {
        if (release) forget(&lock, all); else remember(&lock);
        pthread_mutex_unlock(&guard);
        return 0;
    }
    pthread_mutex_unlock(&guard);
    int result = fcntl(file, command, argument), code = errno;
    if (result != -1 && identify(file, &lock)) {
        pthread_mutex_lock(&guard);
        if (release) forget(&lock, all);
        else {
            remember(&lock);
            if (away) { struct flock open = lock.range; open.l_type = F_UNLCK; fcntl(file, F_SETLK, &open); }
        }
        pthread_mutex_unlock(&guard);
    }
    errno = code;
    return result;
}

static int change(bool leaving) {
    int changed = 0;
    pthread_mutex_lock(&guard);
    if (away != leaving) {
        away = leaving;
        for (int i = count - 1; i >= 0; i--) {
            if (!current(&locks[i])) { locks[i] = locks[--count]; continue; }
            struct flock range = locks[i].range;
            if (leaving) range.l_type = F_UNLCK;
            int result = locks[i].whole ? flock(locks[i].file, leaving ? LOCK_UN : locks[i].operation | LOCK_NB)
                                        : fcntl(locks[i].file, F_SETLK, &range);
            changed += result != -1;
        }
    }
    pthread_mutex_unlock(&guard);
    return changed;
}
int tk_locks_let_go(void) { return change(true); }
int tk_locks_take_back(void) { return change(false); }
