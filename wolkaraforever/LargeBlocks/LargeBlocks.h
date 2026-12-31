// The game's large blocks, kept in memory backed by a file.
//
// iOS ends an app whose private memory passes a limit far below the memory of the device. Pages of
// a shared file mapping are not private: the system can write them to the file and take them back,
// so they are not counted. Blocks of 256 KiB and more come from one such mapping; everything else,
// and everything when the mapping is missing or full, comes from the system as before.
//
// The mapping is registered as a malloc zone, so a block may be freed or measured by anyone.
// The file has no name from the moment it exists, and its space is returned when the process ends.
#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdio.h>
// Make the mapping in the first of `folders` (NULL ends the list) that can hold it.
bool tk_large_blocks_start(const char *const *folders, size_t size, FILE *log);
void *tk_large_malloc(size_t size);
void *tk_large_calloc(size_t count, size_t size);
void *tk_large_realloc(void *block, size_t size);
void tk_large_free(void *block);
int tk_large_posix_memalign(void **block, size_t alignment, size_t size);
