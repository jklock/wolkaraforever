#include "LargeBlocks.h"
#include <errno.h>
#include <fcntl.h>
#include <malloc/malloc.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/mount.h>
#include <TargetConditionals.h>
#include <unistd.h>
#define PAGE ((size_t)16384)
#define NONE UINT32_MAX
enum { smallest = 256 << 10, bins = 32 };
// One entry a page. The first and the last page of a run hold its length; the first page of a
// free run also links it into the bin of its size.
typedef struct { uint32_t length, next, previous; bool used, first; } Page;
static char *base; static size_t pages;
static Page *map; static uint32_t bin[bins], fresh;    // pages from `fresh` on were never handed out
static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static atomic_bool ready; static atomic_size_t in_blocks, most_in_blocks;
static malloc_zone_t zone;

static inline bool ours(const void *p) {
    return atomic_load_explicit(&ready, memory_order_acquire) && (uintptr_t)p - (uintptr_t)base < pages * PAGE;
}
static unsigned bin_of(uint32_t length) { return 31 - (unsigned)__builtin_clz(length); }
static void mark(uint32_t at, uint32_t length, bool used) {
    map[at].length = map[at + length - 1].length = length;
    map[at].used = map[at + length - 1].used = used; map[at].first = used;
}
static void put(uint32_t at, uint32_t length) {
    mark(at, length, false); unsigned b = bin_of(length);
    map[at].previous = NONE; map[at].next = bin[b];
    if (bin[b] != NONE) map[bin[b]].previous = at;
    bin[b] = at;
}
static void take(uint32_t at) {
    Page *p = &map[at];
    if (p->previous != NONE) map[p->previous].next = p->next; else bin[bin_of(p->length)] = p->next;
    if (p->next != NONE) map[p->next].previous = p->previous;
}
// The best fit in the first bin that has one: keeps the file short and its pages in use.
static uint32_t reserve(uint32_t need, bool *clean) {
    for (unsigned b = bin_of(need); b < bins; b++) {
        uint32_t best = NONE; unsigned looked = 0;
        for (uint32_t i = bin[b]; i != NONE && looked < 64; i = map[i].next, looked++)
            if (map[i].length >= need && (best == NONE || map[i].length < map[best].length)) best = i;
        if (best == NONE) continue;
        uint32_t length = map[best].length; take(best);
        if (length > need) put(best + need, length - need);
        mark(best, need, true); *clean = false; return best;
    }
    if (pages - fresh < need) return NONE;
    uint32_t at = fresh; fresh += need; mark(at, need, true); *clean = true; return at;
}
static void *get(size_t size, bool zero) {
    if (!size || size > pages * PAGE) return NULL;
    uint32_t need = (uint32_t)((size + PAGE - 1) / PAGE); bool clean = false;
    pthread_mutex_lock(&lock); uint32_t at = reserve(need, &clean); pthread_mutex_unlock(&lock);
    if (at == NONE) return NULL;
    size_t now = atomic_fetch_add(&in_blocks, need * PAGE) + need * PAGE, most = atomic_load(&most_in_blocks);
    while (now > most && !atomic_compare_exchange_weak(&most_in_blocks, &most, now)) { }
    void *p = base + at * PAGE;
    if (zero && !clean) memset(p, 0, need * PAGE);
    return p;
}
static size_t size_of(const void *p) {
    size_t offset = (size_t)((uintptr_t)p - (uintptr_t)base);
    if (offset % PAGE) return 0;
    const Page *first = &map[offset / PAGE];
    return first->first ? first->length * PAGE : 0;
}
static void give(void *p) {
    uint32_t at = (uint32_t)(((uintptr_t)p - (uintptr_t)base) / PAGE);
    pthread_mutex_lock(&lock);
    if (!size_of(p)) { pthread_mutex_unlock(&lock); abort(); }    // as free() does for a bad pointer
    uint32_t length = map[at].length; atomic_fetch_sub(&in_blocks, length * PAGE); map[at].first = false;
    if (at + length < fresh && !map[at + length].used) { uint32_t next = at + length; take(next); length += map[next].length; }
    if (at && !map[at - 1].used) { uint32_t before = map[at - 1].length; at -= before; length += before; take(at); }
    put(at, length);
    pthread_mutex_unlock(&lock);
}
void *tk_large_malloc(size_t size) {
    if (size < smallest || !atomic_load_explicit(&ready, memory_order_acquire)) return malloc(size);
    void *p = get(size, false); return p ? p : malloc(size);
}
void *tk_large_calloc(size_t count, size_t size) {
    size_t all;
    if (__builtin_mul_overflow(count, size, &all) || all < smallest || !atomic_load_explicit(&ready, memory_order_acquire)) return calloc(count, size);
    void *p = get(all, true); return p ? p : calloc(count, size);
}
void tk_large_free(void *p) { if (p && ours(p)) give(p); else free(p); }
void *tk_large_realloc(void *p, size_t size) {
    if (!p) return tk_large_malloc(size);
    bool mine = ours(p);
    if (!mine && (size < smallest || !atomic_load(&ready))) return realloc(p, size);
    size_t had = mine ? size_of(p) : malloc_size(p);
    if (mine && size && size <= had && size > had / 2) return p;
    if (!mine && size <= had) return realloc(p, size);
    void *q = tk_large_malloc(size ? size : 1); if (!q) return NULL;
    memcpy(q, p, had < size ? had : size); tk_large_free(p); return q;
}
int tk_large_posix_memalign(void **block, size_t alignment, size_t size) {
    if (size >= smallest && alignment <= PAGE && alignment >= sizeof(void *) && !(alignment & (alignment - 1)) &&
        atomic_load_explicit(&ready, memory_order_acquire)) {
        void *p = get(size, false); if (p) { *block = p; return 0; }
    }
    return posix_memalign(block, alignment, size);
}

// What the system asks of a zone. Only blocks from this mapping ever reach these.
static size_t zone_size(malloc_zone_t *z, const void *p) { (void)z; return ours(p) ? size_of(p) : 0; }
static void *zone_malloc(malloc_zone_t *z, size_t n) { (void)z; return get(n ? n : 1, false); }
static void *zone_calloc(malloc_zone_t *z, size_t c, size_t n) { (void)z; size_t all; return __builtin_mul_overflow(c, n, &all) ? NULL : get(all ? all : 1, true); }
static void zone_free(malloc_zone_t *z, void *p) { (void)z; if (p) give(p); }
static void zone_free_sized(malloc_zone_t *z, void *p, size_t n) { (void)n; zone_free(z, p); }
static void *zone_realloc(malloc_zone_t *z, void *p, size_t n) { (void)z; return tk_large_realloc(p, n); }
static void zone_destroy(malloc_zone_t *z) { (void)z; }
static void *zone_memalign(malloc_zone_t *z, size_t a, size_t n) { return a <= PAGE ? zone_malloc(z, n) : NULL; }
static kern_return_t zone_enumerate(task_t t, void *c, unsigned k, vm_address_t z, memory_reader_t r, vm_range_recorder_t w) { (void)t; (void)c; (void)k; (void)z; (void)r; (void)w; return KERN_SUCCESS; }
static size_t zone_good_size(malloc_zone_t *z, size_t n) { (void)z; return (n + PAGE - 1) / PAGE * PAGE; }
static boolean_t zone_check(malloc_zone_t *z) { (void)z; return 1; }
static void zone_print(malloc_zone_t *z, boolean_t v) { (void)z; (void)v; }
static void zone_log(malloc_zone_t *z, void *p) { (void)z; (void)p; }
static void zone_lock(malloc_zone_t *z) { (void)z; pthread_mutex_lock(&lock); }
static void zone_unlock(malloc_zone_t *z) { (void)z; pthread_mutex_unlock(&lock); }
static void zone_reinit(malloc_zone_t *z) { (void)z; pthread_mutex_init(&lock, NULL); }
static boolean_t zone_locked(malloc_zone_t *z) { (void)z; if (pthread_mutex_trylock(&lock)) return 1; pthread_mutex_unlock(&lock); return 0; }
static void zone_statistics(malloc_zone_t *z, malloc_statistics_t *s) {
    (void)z; memset(s, 0, sizeof *s); s->size_in_use = s->size_allocated = atomic_load(&in_blocks); s->max_size_in_use = atomic_load(&most_in_blocks);
}
static malloc_introspection_t introspection = {
    .enumerator = zone_enumerate, .good_size = zone_good_size, .check = zone_check, .print = zone_print, .log = zone_log,
    .force_lock = zone_lock, .force_unlock = zone_unlock, .statistics = zone_statistics, .zone_locked = zone_locked, .reinit_lock = zone_reinit,
};
static char *map_file(const char *folder, size_t size) {
    struct statfs disk; char name[1024];
    // Never the last of the storage: a page that cannot be written would end the app.
    if (statfs(folder, &disk) || (uint64_t)disk.f_bavail * disk.f_bsize < size + (UINT64_C(4) << 30)) return NULL;
    if (snprintf(name, sizeof name, "%s/large-blocks.XXXXXX", folder) >= (int)sizeof name) return NULL;
    int file = mkstemp(name); if (file < 0) return NULL;
    unlink(name);                                    // gone with the process, however it ends
#if TARGET_OS_IPHONE
    // Encrypted until the first unlock after a restart: readable while the device is locked,
    // when the game may still be running. It is also what an app's files get by default, so a
    // refusal changes nothing.
    fcntl(file, F_SETPROTECTIONCLASS, 3);
#endif
    char *p = ftruncate(file, (off_t)size) ? MAP_FAILED : mmap(NULL, size, PROT_READ | PROT_WRITE, MAP_SHARED, file, 0);
    close(file);
    return p == MAP_FAILED ? NULL : p;
}
bool tk_large_blocks_start(const char *const *folders, size_t size, FILE *log) {
    if (atomic_load(&ready) || (size_t)getpagesize() != PAGE) return false;
    size = size / PAGE * PAGE;
    for (size_t want = size; want >= size / 4 && want >= smallest && !base; want = want / 2 / PAGE * PAGE)
        for (const char *const *f = folders; *f && !base; f++) if ((base = map_file(*f, want))) pages = want / PAGE;
    if (base) map = mmap(NULL, pages * sizeof *map, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
    if (!base || map == MAP_FAILED) { if (log) { fprintf(log, "[large] no file for large blocks (errno %d); the system supplies them\n", errno); fflush(log); } base = NULL; return false; }
    for (unsigned b = 0; b < bins; b++) bin[b] = NONE;
    zone = (malloc_zone_t){ .size = zone_size, .malloc = zone_malloc, .calloc = zone_calloc, .valloc = zone_malloc, .free = zone_free,
        .realloc = zone_realloc, .destroy = zone_destroy, .zone_name = "TolkaraLargeBlocks", .introspect = &introspection,
        .version = 6, .memalign = zone_memalign, .free_definite_size = zone_free_sized };
    malloc_zone_register(&zone);
    atomic_store_explicit(&ready, true, memory_order_release);
    if (log) { fprintf(log, "[large] blocks of 256 KiB and more are kept in a file of %zu MiB\n", pages * PAGE >> 20); fflush(log); }
    return true;
}
