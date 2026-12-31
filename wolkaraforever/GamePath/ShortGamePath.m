#import "ShortGamePath.h"
#include <errno.h>
#include <limits.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

// An ordinary install's path is 114 long and is left exactly as it was.
static const NSUInteger LongestPlainPath = 120;

static BOOL SameFolder(NSString *one, NSString *other) {
    struct stat a, b;
    return !stat(one.fileSystemRepresentation, &a) && !stat(other.fileSystemRepresentation, &b) &&
        a.st_ino == b.st_ino && a.st_dev == b.st_dev;
}

NSString *TKShortGameDirectoryIn(NSString *directory, NSArray<NSString *> *temporaries, NSString **note) {
    if (directory.length <= LongestPlainPath) { if (note) *note = @"short enough"; return directory; }
    NSMutableArray<NSString *> *problems = [NSMutableArray array];
    // The game also reads `Data` beside its own folder, so the link stands for the parent.
    NSString *game = directory.stringByDeletingLastPathComponent;
    for (NSString *temporary in temporaries) {
        NSString *link = [temporary stringByAppendingPathComponent:@"wow"];
        NSString *shorter = [link stringByAppendingPathComponent:directory.lastPathComponent];
        if (shorter.length >= directory.length) { [problems addObject:@"not shorter"]; continue; }
        struct stat state;
        if (!lstat(link.fileSystemRepresentation, &state)) {
            // Only a link is replaced; anything else standing there is left alone.
            if (!S_ISLNK(state.st_mode)) { [problems addObject:@"name in use"]; continue; }
            if (SameFolder(directory, shorter)) { if (note) *note = @"existing link"; return shorter; }
            if (unlink(link.fileSystemRepresentation)) { [problems addObject:[NSString stringWithFormat:@"unlink errno=%d", errno]]; continue; }
        }
        if (symlink(game.fileSystemRepresentation, link.fileSystemRepresentation)) {
            [problems addObject:[NSString stringWithFormat:@"symlink errno=%d", errno]]; continue;
        }
        if (SameFolder(directory, shorter)) { if (note) *note = @"new link"; return shorter; }
        unlink(link.fileSystemRepresentation);
        [problems addObject:@"link does not reach the game"];
    }
    if (note) *note = [@"no link: " stringByAppendingString:[problems componentsJoinedByString:@", "]];
    return directory;
}

NSString *TKShortGameDirectory(NSString *directory, NSString **note) {
    NSMutableArray<NSString *> *temporaries = [NSMutableArray array];
    // This process's own temporary folder, as the system names it. A host such as LiveContainer
    // changes HOME and TMPDIR for the app inside it, to folders as deep as the game's.
    char own[PATH_MAX];
    size_t length = confstr(_CS_DARWIN_USER_TEMP_DIR, own, sizeof own);
    if (length > 1 && length <= sizeof own) [temporaries addObject:@(own)];
    // LiveContainer's Multitask process keeps its own home here.
    const char *home = getenv("LP_HOME_PATH");
    if (home) [temporaries addObject:[@(home) stringByAppendingPathComponent:@"tmp"]];
    // Otherwise the outermost data container named in the path itself.
    NSRange found = [directory rangeOfString:@"/Containers/Data/Application/[^/]+/"
                                     options:NSRegularExpressionSearch];
    if (found.location != NSNotFound)
        [temporaries addObject:[[directory substringToIndex:NSMaxRange(found)] stringByAppendingString:@"tmp"]];
    // `/var` is itself a link to `/private/var`; the shorter spelling is the one worth having.
    for (NSUInteger i = 0; i < temporaries.count; i++)
        if ([temporaries[i] hasPrefix:@"/private/var/"]) temporaries[i] = [temporaries[i] substringFromIndex:8];
    return TKShortGameDirectoryIn(directory, temporaries, note);
}

static char presentedFolder[PATH_MAX], realFolder[PATH_MAX];

void TKPresentGameDirectory(NSString *shorter) {
    presentedFolder[0] = 0;
    if (!realpath(shorter.fileSystemRepresentation, realFolder)) return;
    strlcpy(presentedFolder, shorter.fileSystemRepresentation, sizeof presentedFolder);
}

bool tk_game_folder_presented(void) { return presentedFolder[0] != 0; }

char *tk_presented_getcwd(char *buffer, size_t size) {
    char real[PATH_MAX], joined[PATH_MAX];
    size_t length = strlen(realFolder);
    if (!presentedFolder[0] || !getcwd(real, sizeof real) || strncmp(real, realFolder, length) ||
        (real[length] && real[length] != '/') ||
        snprintf(joined, sizeof joined, "%s%s", presentedFolder, real + length) >= (int)sizeof joined)
        return getcwd(buffer, size);
    size_t needed = strlen(joined) + 1;
    if (buffer && !size) { errno = EINVAL; return NULL; }
    if (!buffer && !size) size = needed;
    if (size < needed) { errno = ERANGE; return NULL; }
    if (!buffer && !(buffer = malloc(size))) return NULL;
    return memcpy(buffer, joined, needed);
}
