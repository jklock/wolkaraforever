// The add-on folder, read once.
//
// While it starts, the game walks every file of every add-on twice, one call per file. Voice
// packs bring that to 200,000 files, and iOS spends most of the start answering. This reads the
// same folder in bulk on a few threads and answers from memory until the walks are over.
//
// Only what was read is answered. A name that was not seen, a symbolic link, a folder that could
// not be read in full and every path outside the folder go to the system as they always did.
#pragma once
#include <dirent.h>
#include <stdbool.h>
#include <stdio.h>
#include <sys/stat.h>
#ifdef __cplusplus
extern "C" {
#endif
// Start reading `folder` in the background. Paths are answered under exactly this spelling.
// `log` receives two lines: what was read, and what was answered. Once per process.
void tk_addon_index_start(const char *folder, FILE *log);
// Forget everything; later calls go to the system. Also happens by itself, see the .c file.
void tk_addon_index_stop(void);

// The calls themselves, for the guest's imports. Each behaves as the one it is named after.
int tk_addon_stat(const char *path, struct stat *buffer);
DIR *tk_addon_opendir(const char *path);
struct dirent *tk_addon_readdir(DIR *directory);
int tk_addon_closedir(DIR *directory);
void tk_addon_rewinddir(DIR *directory);
long tk_addon_telldir(DIR *directory);
void tk_addon_seekdir(DIR *directory, long place);
int tk_addon_dirfd(DIR *directory);
#ifdef __cplusplus
}
#endif
