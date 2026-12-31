#include "LargeBlocks.h"
#include <assert.h>
#include <mach/mach.h>
#include <malloc/malloc.h>
#include <pthread.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#define MIB ((size_t)1 << 20)
#if __has_feature(thread_sanitizer)      // its free() and malloc_size() know no other zones
#define free tk_large_free
#define malloc_size(p) ((void)(p), SIZE_MAX)
#endif
static size_t footprint(void) { task_vm_info_data_t i; mach_msg_type_number_t c = TASK_VM_INFO_COUNT; assert(!task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&i, &c)); return i.phys_footprint / MIB; }
// What the blocks hold, as the system sees the zone; 0 before there is one.
static size_t now(void) {
    vm_address_t *zones; unsigned count; malloc_statistics_t s = {0};
    assert(!malloc_get_all_zones(mach_task_self(), NULL, &zones, &count));
    for (unsigned i = 0; i < count; i++) {
        malloc_zone_t *z = (malloc_zone_t *)zones[i]; const char *name = malloc_get_zone_name(z);
        if (name && !strcmp(name, "TolkaraLargeBlocks")) malloc_zone_statistics(z, &s);
    }
    return s.size_in_use;
}
typedef struct { unsigned char *p; size_t n; unsigned char tag; } Block;
static void fill(Block *b) { for (size_t i = 0; i < b->n; i += 4093) b->p[i] = b->tag; b->p[b->n - 1] = b->tag; }
static void check(const Block *b, size_t n) { for (size_t i = 0; i < n; i += 4093) assert(b->p[i] == b->tag); }
static void *churn(void *seed) {
    unsigned s = (unsigned)(uintptr_t)seed; Block b[24] = {0};
    for (int i = 0; i < 12000; i++) {
        Block *k = &b[rand_r(&s) % 24]; size_t n = rand_r(&s) % 5 ? 1 + rand_r(&s) % (2 * MIB) : 1 + rand_r(&s) % 4000;
        if (k->p) check(k, k->n), assert(k->p[k->n - 1] == k->tag);
        if (k->p && rand_r(&s) % 3 == 0) { size_t old = k->n; k->p = tk_large_realloc(k->p, n); assert(k->p); k->n = n; check(k, old < n ? old : n); }
        else {
            if (rand_r(&s) & 1) tk_large_free(k->p); else free(k->p);       // the system may free it too
            k->n = n; unsigned how = rand_r(&s) % 3;
            if (how == 0) { k->p = tk_large_calloc(1, n); for (size_t j = 0; j < n; j += 511) assert(!k->p[j]); assert(!k->p[n - 1]); }
            else if (how == 1) k->p = tk_large_malloc(n); else assert(!tk_large_posix_memalign((void **)&k->p, 4096, n) && !((uintptr_t)k->p & 4095));
            assert(k->p && malloc_size(k->p) >= n);
        }
        k->tag = (unsigned char)rand_r(&s); fill(k);
    }
    for (int i = 0; i < 24; i++) tk_large_free(b[i].p);
    return NULL;
}
int main(int argc, char **argv) {
    assert(argc == 2); void *early = tk_large_malloc(MIB); assert(early && !now());
    const char *none[] = {"/no/such/folder", NULL}, *folders[] = {"/no/such/folder", argv[1], NULL};
    assert(!tk_large_blocks_start(none, 512 * MIB, stdout) && tk_large_blocks_start(folders, 512 * MIB, stdout));
    early = tk_large_realloc(early, 3 * MIB); assert(early && now() == 3 * MIB); free(early); assert(!now());
    void *small = tk_large_malloc(1000); assert(!now()); small = tk_large_realloc(small, MIB); assert(now() == MIB);
    small = tk_large_realloc(small, 100); assert(!now()); tk_large_free(small); tk_large_free(NULL);
    static unsigned char *p[600]; size_t before = footprint();
    for (int i = 0; i < 500; i++) { p[i] = tk_large_malloc(MIB); memset(p[i], 7, MIB); }
    size_t after = footprint(); printf("500 MiB held: footprint %zu -> %zu MiB\n", before, after); assert(after < before + 60);
    for (int i = 500; i < 600; i++) assert((p[i] = tk_large_malloc(MIB)));   // past the end of the file
    assert(now() == 512 * MIB);
    for (int i = 0; i < 600; i += 2) tk_large_free(p[i]);
    for (int i = 1; i < 600; i += 2) tk_large_free(p[i]);
    assert(!now()); void *whole = tk_large_malloc(512 * MIB); assert(whole && now() == 512 * MIB); tk_large_free(whole);   // all joined again
    unsigned char *z = tk_large_calloc(2, MIB); for (size_t i = 0; i < 2 * MIB; i++) assert(!z[i]); tk_large_free(z);
    pthread_t t[6]; for (uintptr_t i = 0; i < 6; i++) pthread_create(&t[i], NULL, churn, (void *)(i + 1));
    for (int i = 0; i < 6; i++) pthread_join(t[i], NULL);
    assert(!now()); assert((whole = tk_large_malloc(512 * MIB)) && now() == 512 * MIB); tk_large_free(whole);
    puts("large blocks: ok"); return 0;
}
