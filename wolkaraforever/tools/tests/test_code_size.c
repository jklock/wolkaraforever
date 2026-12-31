#include "CodeSize.h"
#include <assert.h>

typedef struct {
    struct mach_header_64 header;
    struct segment_command_64 zero, text, data;
} Image;

static Image image(void) {
    Image i = {.header = {MH_MAGIC_64, CPU_TYPE_ARM64, 0, MH_EXECUTE, 3, 3 * sizeof(struct segment_command_64), 0, 0}};
    struct segment_command_64 s = {.cmd = LC_SEGMENT_64, .cmdsize = sizeof s};
    i.zero = i.text = i.data = s;
    strcpy(i.zero.segname, SEG_PAGEZERO); i.zero.vmsize = 0x100000000;
    strcpy(i.text.segname, SEG_TEXT); i.text.vmaddr = 0x100000000; i.text.vmsize = 0x4000000;
    strcpy(i.data.segname, SEG_DATA); i.data.vmaddr = 0x104000000; i.data.vmsize = 0x1000000;
    return i;
}
static uint64_t size_of(const char *path, const void *head, size_t head_size, const void *body, size_t body_size) {
    FILE *f = fopen(path, "wb");
    assert(f);
    if (head_size) assert(fwrite(head, head_size, 1, f) == 1);
    if (body_size) assert(fwrite(body, body_size, 1, f) == 1);
    assert(!fclose(f));
    return tk_code_size(path);
}
int main(int argc, char **argv) {
    assert(argc == 2);
    const char *path = argv[1];
    Image i = image();
    assert(size_of(path, NULL, 0, &i, sizeof i) == 0x5000000);   // without __PAGEZERO

    struct { struct fat_header h; struct fat_arch a[2]; } fat = {
        {OSSwapHostToBigInt32(FAT_MAGIC), OSSwapHostToBigInt32(2)},
        {{.cputype = (cpu_type_t)OSSwapHostToBigInt32(CPU_TYPE_X86_64), .offset = 0},
         {.cputype = (cpu_type_t)OSSwapHostToBigInt32(CPU_TYPE_ARM64), .offset = OSSwapHostToBigInt32(sizeof fat)}}};
    assert(size_of(path, &fat, sizeof fat, &i, sizeof i) == 0x5000000);
    fat.a[1].cputype = fat.a[0].cputype;
    assert(size_of(path, &fat, sizeof fat, &i, sizeof i) == 0);   // no arm64 in it

    // Anything unreadable is 0, which leaves the usual reservation in place.
    assert(tk_code_size(NULL) == 0 && tk_code_size("/nonexistent") == 0);
    assert(size_of(path, NULL, 0, NULL, 0) == 0);
    for (size_t cut = 1; cut < sizeof i; cut += 7) assert(size_of(path, NULL, 0, &i, cut) == 0);
    i = image(); i.header.cputype = CPU_TYPE_X86_64; assert(size_of(path, NULL, 0, &i, sizeof i) == 0);
    i = image(); i.header.sizeofcmds = UINT32_MAX; assert(size_of(path, NULL, 0, &i, sizeof i) == 0);
    i = image(); i.header.ncmds = 4; assert(size_of(path, NULL, 0, &i, sizeof i) == 0);
    i = image(); i.text.cmdsize = 0; assert(size_of(path, NULL, 0, &i, sizeof i) == 0);
    i = image(); i.data.cmdsize = UINT32_MAX; assert(size_of(path, NULL, 0, &i, sizeof i) == 0);
    i = image(); i.data.vmsize = UINT64_MAX; assert(size_of(path, NULL, 0, &i, sizeof i) == 0);
    i = image(); i.header.ncmds = 1; assert(size_of(path, NULL, 0, &i, sizeof i) == 0);   // only __PAGEZERO
    remove(path);
    puts("PASS: code size of thin and universal files; damaged ones keep the usual reservation");
    return 0;
}
