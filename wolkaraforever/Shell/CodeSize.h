// How much memory an application's code takes once it is placed, read from its header only.
#pragma once
#include <libkern/OSByteOrder.h>
#include <mach-o/fat.h>
#include <mach-o/loader.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

// The span of the arm64 image's segments without __PAGEZERO; 0 when it cannot be read.
static inline uint64_t tk_code_size(const char *path) {
    FILE *file = path ? fopen(path, "rb") : NULL;
    if (!file) return 0;
    uint64_t slice = 0, low = UINT64_MAX, high = 0;
    uint8_t *commands = NULL;
    struct fat_header fat;
    struct mach_header_64 header;
    if (fread(&fat, sizeof fat, 1, file) != 1) goto unreadable;
    if (OSSwapBigToHostInt32(fat.magic) == FAT_MAGIC) {
        uint32_t count = OSSwapBigToHostInt32(fat.nfat_arch);
        bool found = false;
        for (uint32_t i = 0; i < count && i < 16 && !found; i++) {
            struct fat_arch arch;
            if (fread(&arch, sizeof arch, 1, file) != 1) goto unreadable;
            found = OSSwapBigToHostInt32((uint32_t)arch.cputype) == CPU_TYPE_ARM64;
            slice = OSSwapBigToHostInt32(arch.offset);
        }
        if (!found) goto unreadable;
    }
    if (fseeko(file, (off_t)slice, SEEK_SET) || fread(&header, sizeof header, 1, file) != 1 ||
        header.magic != MH_MAGIC_64 || header.cputype != CPU_TYPE_ARM64 ||
        !header.sizeofcmds || header.sizeofcmds > 4u * 1024 * 1024) goto unreadable;
    commands = malloc(header.sizeofcmds);
    if (!commands || fread(commands, header.sizeofcmds, 1, file) != 1) goto unreadable;
    for (uint32_t i = 0, at = 0; i < header.ncmds; i++) {
        struct load_command command;
        if (header.sizeofcmds - at < sizeof command) goto unreadable;
        memcpy(&command, commands + at, sizeof command);
        if (command.cmdsize < sizeof command || command.cmdsize > header.sizeofcmds - at) goto unreadable;
        if (command.cmd == LC_SEGMENT_64) {
            struct segment_command_64 segment;
            if (command.cmdsize < sizeof segment) goto unreadable;
            memcpy(&segment, commands + at, sizeof segment);
            if (segment.vmsize > UINT64_MAX - segment.vmaddr) goto unreadable;
            if (segment.vmsize && strncmp(segment.segname, SEG_PAGEZERO, sizeof segment.segname)) {
                if (segment.vmaddr < low) low = segment.vmaddr;
                if (segment.vmaddr + segment.vmsize > high) high = segment.vmaddr + segment.vmsize;
            }
        }
        at += command.cmdsize;
    }
    free(commands);
    fclose(file);
    return high > low ? high - low : 0;
unreadable:
    free(commands);
    fclose(file);
    return 0;
}
